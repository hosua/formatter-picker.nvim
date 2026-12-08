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
    eq("prettierd", daemons.daemon_name "/opt/mason/bin/prettierd\0")
    eq(nil, daemons.daemon_name "prettierd\0/tmp/a.md\0")
    eq(nil, daemons.daemon_name "node\0prettierd\0")
    eq(nil, daemons.daemon_name "")
  end)

  it("reap stops only new daemons in a noted directory", function()
    local dir_a, dir_b = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.mkdir(dir_a, "p")
    vim.fn.mkdir(dir_b, "p")
    local here, there = daemons.realpath(dir_a), daemons.realpath(dir_b)
    local function spawn(cwd)
      local sys = vim.system({ "bash", "-c", "exec -a prettierd cat" }, { stdin = true, cwd = cwd })
      wait_for(function()
        return daemons.snapshot()[sys.pid] ~= nil
      end)
      return sys
    end
    local old = spawn(dir_a)
    local before = daemons.snapshot()
    local new_here, new_there = spawn(dir_a), spawn(dir_b)
    ok(before[old.pid] and not before[new_here.pid])
    eq(here, daemons.cwd_of(new_here.pid))
    local stopped = daemons.reap(before, { [here] = true })
    local gone = wait_for(function()
      return daemons.snapshot()[new_here.pid] == nil
    end)
    local snap = daemons.snapshot()
    local old_alive, there_alive = snap[old.pid] ~= nil, snap[new_there.pid] ~= nil
    for _, p in ipairs { old, new_here, new_there } do
      p:kill "sigkill"
      p:wait()
    end
    vim.fn.delete(dir_a, "rf")
    vim.fn.delete(dir_b, "rf")
    eq({ new_here.pid }, stopped)
    ok(gone, "SIGTERM did not end the new daemon")
    ok(old_alive, "a daemon alive before begin was stopped")
    ok(there_alive, "a daemon started in another directory was stopped (" .. there .. ")")
  end)
end)

describe("session", function()
  it("nests: the cache is dropped and daemons are reaped at the outermost finish only", function()
    local sys
    session.begin()
    session.note_cwd(daemons.realpath(vim.fn.getcwd()))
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
