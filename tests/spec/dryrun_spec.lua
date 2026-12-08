local dryrun = require "formatter-picker.dryrun"
local daemons = require "formatter-picker.daemons"
local session = require "formatter-picker.session"
local config = require "formatter-picker.config"
local conform = require "conform"

local function buffer(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

--- Stub conform.format_lines: records each call and answers when `release()` is called.
local function stub()
  local real = conform.format_lines
  local s = { calls = {}, held = {} }
  conform.format_lines = function(names, lines, _, cb)
    s.calls[#s.calls + 1] = names[1]
    s.held[#s.held + 1] = function()
      cb(nil, vim.tbl_map(string.upper, lines))
    end
  end
  function s.release()
    local f = table.remove(s.held, 1)
    if f then
      f()
    end
  end
  function s.restore()
    conform.format_lines = real
  end
  return s
end

local function wait_for(fn)
  return vim.wait(1000, fn, 10)
end

describe("daemons", function()
  it("daemon_name: a bare prettierd process, not a client or another program", function()
    eq("prettierd", daemons.daemon_name "prettierd\0")
    eq("prettierd", daemons.daemon_name "/home/u/.local/share/nvim/mason/bin/prettierd\0")
    eq(nil, daemons.daemon_name "prettierd\0/tmp/a.md\0")
    eq(nil, daemons.daemon_name "node\0prettierd\0")
    eq(nil, daemons.daemon_name "")
  end)

  it("reap stops only what was not alive before, and snapshot sees a live daemon", function()
    local function spawn()
      local sys = vim.system({ "bash", "-c", "exec -a prettierd cat" }, { stdin = true })
      wait_for(function()
        return daemons.snapshot()[sys.pid] ~= nil
      end)
      return sys
    end
    local old = spawn()
    local before = daemons.snapshot()
    local new = spawn()
    ok(before[old.pid] and not before[new.pid])
    local stopped = daemons.reap(before)
    ok(vim.tbl_contains(stopped, new.pid), "the new daemon was not stopped")
    ok(not vim.tbl_contains(stopped, old.pid), "the old daemon was stopped")
    local gone = wait_for(function()
      return daemons.snapshot()[new.pid] == nil
    end)
    local old_alive = daemons.snapshot()[old.pid] ~= nil
    old:kill "sigkill"
    new:kill "sigkill"
    old:wait()
    new:wait()
    ok(gone, "SIGTERM did not end the new daemon")
    ok(old_alive, "the old daemon is gone")
  end)
end)

describe("session", function()
  it("nests: the cache is dropped and daemons are reaped at the outermost finish only", function()
    local sys
    session.begin()
    sys = vim.system({ "bash", "-c", "exec -a prettierd cat" }, { stdin = true })
    wait_for(function()
      return daemons.snapshot()[sys.pid] ~= nil
    end)
    session.begin()
    eq({}, session.finish())
    ok(session.active())
    ok(daemons.snapshot()[sys.pid], "reaped by the inner finish")
    local stopped = session.finish()
    ok(not session.active())
    ok(vim.tbl_contains(stopped, sys.pid))
    sys:kill "sigkill"
    sys:wait()
    eq({}, session.finish(), "an extra finish is a no-op")
  end)
end)

describe("dryrun cache and queue", function()
  it("answers a repeat from the cache, formats again after an edit, and clear drops it", function()
    dryrun.clear()
    local s = stub()
    local buf = buffer { "a" }
    local got = {}
    local function ask()
      dryrun.run(buf, "stylua", function(r)
        got[#got + 1] = r
      end)
    end
    ask()
    s.release()
    wait_for(function()
      return #got == 1
    end)
    ask()
    wait_for(function()
      return #got == 2
    end)
    eq(1, #s.calls)
    eq(1, dryrun.size())
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "b" })
    ask()
    s.release()
    wait_for(function()
      return #got == 3
    end)
    eq(2, #s.calls)
    dryrun.clear()
    s.restore()
    eq(0, dryrun.size())
  end)

  it("two requests for the same text share one run", function()
    dryrun.clear()
    local s = stub()
    local buf = buffer { "a" }
    local n = 0
    for _ = 1, 2 do
      dryrun.run(buf, "stylua", function()
        n = n + 1
      end)
    end
    s.release()
    wait_for(function()
      return n == 2
    end)
    s.restore()
    dryrun.clear()
    eq(1, #s.calls)
    eq(2, n)
  end)

  it("runs one formatter at a time; the newest waiting request wins, an older one is skipped", function()
    dryrun.clear()
    local s = stub()
    local bufs = { buffer { "a" }, buffer { "b" }, buffer { "c" } }
    local got = {}
    for i, b in ipairs(bufs) do
      dryrun.run(b, "stylua", function(r)
        got[i] = r
      end)
    end
    eq(1, #s.calls, "a second run started while one was going")
    wait_for(function()
      return got[2] ~= nil
    end)
    ok(got[2].error and got[2].error:find "skipped", vim.inspect(got[2]))
    s.release()
    wait_for(function()
      return #s.calls == 2
    end)
    s.release()
    wait_for(function()
      return got[3] ~= nil
    end)
    s.restore()
    dryrun.clear()
    ok(got[1].diff, "the first run answers")
    ok(got[3].diff, "the newest waiting request runs")
    eq(2, #s.calls)
  end)

  it("a buffer over preview_max_bytes gets a note and no run", function()
    dryrun.clear()
    config.resolve { preview_max_bytes = 10, choices_file = vim.fn.tempname() }
    local s = stub()
    local got
    dryrun.run(buffer { "this is more than ten bytes" }, "stylua", function(r)
      got = r
    end)
    s.restore()
    config.resolve { choices_file = vim.fn.tempname() }
    ok(got and got.message and got.message:find "Preview skipped", vim.inspect(got))
    eq(0, #s.calls)
  end)

  it("bound cuts a long diff and says how much is missing", function()
    local lines = {}
    for i = 1, dryrun.MAX_DIFF_LINES + 5 do
      lines[i] = "l" .. i
    end
    local r = dryrun.bound { diff = table.concat(lines, "\n") }
    local out = vim.split(r.diff, "\n")
    eq(dryrun.MAX_DIFF_LINES + 1, #out)
    ok(out[#out]:find "5 more diff lines")
    eq({ message = "x" }, dryrun.bound { message = "x" })
  end)

  it("keeps at most MAX_ENTRIES results", function()
    dryrun.clear()
    local s = stub()
    for i = 1, dryrun.MAX_ENTRIES + 3 do
      local done = false
      dryrun.run(buffer { "x" .. i }, "stylua", function()
        done = true
      end)
      s.release()
      wait_for(function()
        return done
      end)
    end
    s.restore()
    local n = dryrun.size()
    dryrun.clear()
    eq(dryrun.MAX_ENTRIES, n)
  end)
end)
