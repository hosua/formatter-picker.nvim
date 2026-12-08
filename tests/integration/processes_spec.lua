-- No process the picker started may outlive it, and what it cached is dropped when it closes.
--
-- A fake `prettierd` stands in for the real one: as a client it starts (once) a daemon process whose
-- command line is exactly `prettierd`, like the real one, and "formats" stdin to upper case. A fake
-- prettier script stands in for the one the preview runs once. The processes are found by pid in
-- /proc, with nothing from the plugin, so the same spec runs against any version of it.
for _, dir in ipairs { vim.fn.stdpath "data", vim.fn.stdpath "state" } do
  assert(not vim.startswith(dir, vim.fn.expand "~/.local/"), "refusing to run against real data: " .. dir)
end

local config = require "formatter-picker.config"
local ui = require "formatter-picker.ui"
local picker = require "formatter-picker.picker"
local conform = require "conform"

local uv = vim.uv or vim.loop

--- pid -> true for every process of this user whose command line is exactly `prettierd`.
local function daemons()
  local out = {}
  for _, name in ipairs(vim.fn.readdir "/proc") do
    if tonumber(name) then
      local f = io.open("/proc/" .. name .. "/cmdline", "rb")
      if f then
        local raw = f:read "*a"
        f:close()
        if raw == "prettierd\0" then
          out[tonumber(name)] = true
        end
      end
    end
  end
  return out
end

local function new_pids(before)
  local out = {}
  for pid in pairs(daemons()) do
    if not before[pid] then
      out[#out + 1] = pid
    end
  end
  table.sort(out)
  return out
end

local function wait_for(fn, ms)
  return vim.wait(ms or 3000, fn, 20)
end

local function is_daemon(pid)
  local f = io.open("/proc/" .. pid .. "/cmdline", "rb")
  if not f then
    return false
  end
  local raw = f:read "*a"
  f:close()
  return raw == "prettierd\0"
end

local function exited(pids)
  return wait_for(function()
    for _, pid in ipairs(pids) do
      if is_daemon(pid) then
        return false
      end
    end
    return true
  end)
end

local FAKE_PRETTIERD = [[#!/usr/bin/env bash
d="$FAKE_DIR"
if [ ! -s "$d/pid" ] || ! kill -0 "$(cat "$d/pid")" 2>/dev/null; then
  rm -f "$d/pid"
  mkfifo "$d/fifo.$$"
  setsid bash -c 'exec 3<>"$1"; echo $$ > "$2.tmp"; mv "$2.tmp" "$2"; exec -a prettierd cat <&3 >/dev/null' _ "$d/fifo.$$" "$d/pid" >/dev/null 2>&1 &
  for _ in $(seq 100); do
    [ -s "$d/pid" ] && [ "$(tr -d '\0' < /proc/$(cat "$d/pid")/cmdline 2>/dev/null)" = prettierd ] && break
    sleep 0.02
  done
fi
echo x >> "$d/daemon-calls"
tr a-z A-Z
]]

local FAKE_PRETTIER = [[#!/usr/bin/env node
require("fs").appendFileSync(process.env.FAKE_DIR + "/prettier-runs", process.argv.slice(2).join(" ") + "\n")
let s = ""
process.stdin.on("data", (d) => (s += d))
process.stdin.on("end", () => process.stdout.write(s.toUpperCase()))
]]

local function write_exec(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(vim.split(text, "\n", { plain = true }), path)
  uv.fs_chmod(path, tonumber("755", 8))
end

local function count(path)
  return vim.fn.filereadable(path) == 1 and #vim.fn.readfile(path) or 0
end

local all = {
  {
    name = "prettierd",
    spec = { categories = { "Formatter" }, bin = { prettierd = "x" }, languages = { "Markdown" } },
    is_installed = function()
      return true
    end,
  },
}
package.loaded["mason-registry"] = {
  get_installed_packages = function()
    return all
  end,
  get_all_packages = function()
    return all
  end,
}

local windows, confirms
local function fake_core()
  windows, confirms = {}, {}
  local function handle(spec)
    local h = { closed = {}, rows = {} }
    function h:close(r)
      self.closed[#self.closed + 1] = r
      if spec.on_close then
        spec.on_close(r or "quit")
      end
    end
    function h:set_rows() end
    function h:update() end
    return h
  end
  package.loaded["opentui.ui"] = {
    features = { preview_pane = true, confirm = true, search = true },
    list = function(spec)
      local h = handle(spec)
      if spec.id == "formatter-picker.window" then
        windows[#windows + 1] = { spec = spec, handle = h }
      else
        for _, s in ipairs(spec.sections) do
          for _, r in ipairs(s.rows) do
            if r.label:find "^Keep" then
              spec.on_select(r)
            end
          end
        end
      end
      return h
    end,
    confirm = function(spec)
      confirms[#confirms + 1] = spec
      return handle(spec)
    end,
  }
  package.loaded["opentui.spec"] = {
    normalize = function(spec)
      for _, k in ipairs(spec.keys or {}) do
        if k.key == "<Tab>" then
          error "reserved"
        end
      end
      return spec
    end,
  }
  ui.reset_probe()
end

local real_toast, real_path = ui.toast, vim.env.PATH
local function restore()
  package.loaded["opentui.ui"], package.loaded["opentui.spec"] = nil, nil
  ui.toast = real_toast
  vim.env.PATH = real_path
  ui.reset_probe()
end

--- A repo with a markdown file, the fake prettierd first on PATH, conform on its real prettierd.
local function setup(with_prettier)
  local root = tmpdir()
  local fake = root .. "/fake"
  vim.fn.mkdir(fake, "p")
  vim.env.FAKE_DIR = fake
  write_exec(fake .. "/bin/prettierd", FAKE_PRETTIERD)
  vim.env.PATH = fake .. "/bin:" .. real_path
  if with_prettier then
    write_exec(root .. "/repo/node_modules/prettier/bin/prettier.cjs", FAKE_PRETTIER)
  end
  vim.fn.mkdir(root .. "/repo/.git", "p")
  conform.setup { formatters_by_ft = {}, formatters = {} }
  config.resolve { choices_file = root .. "/choices.lua", notify = false }
  local path = root .. "/repo/a.md"
  vim.fn.writefile({ "hello", "world" }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].filetype = "markdown"
  ui.toast = function() end
  return buf, fake
end

local function preview(w, id)
  local got
  w.spec.preview.on_preview({ id = id }, function(a, b)
    got = { a, b }
  end)
  wait_for(function()
    return got ~= nil
  end)
  return got
end

local has_node = vim.fn.executable "node" == 1
local function no_children()
  return wait_for(function()
    return #vim.api.nvim_get_proc_children(vim.fn.getpid()) == 0
  end)
end

describe("processes the picker starts", function()
  it("a prettierd daemon started by the preview is stopped when the window closes", function()
    fake_core()
    local before = daemons()
    local buf, fake = setup(false)
    picker.pick(buf)
    local w = windows[1]
    local r = preview(w, "f:prettierd")
    ok(r[1] and r[1].diff, "the preview shows the diff: " .. vim.inspect(r))
    ok(r[1].diff:find("+HELLO", 1, true))
    local started = new_pids(before)
    ok(#started == 1, "the preview without a prettier to run started one daemon: " .. vim.inspect(started))
    eq(1, count(fake .. "/daemon-calls"))
    w.handle:close "quit"
    local gone = exited(started)
    local left = new_pids(before)
    restore()
    ok(gone and #left == 0, "daemon(s) still alive after the picker closed: " .. vim.inspect(left))
    ok(no_children(), "child processes of nvim remain")
  end)

  it("a daemon that was already running is left alone", function()
    fake_core()
    local buf, fake = setup(false)
    vim.system({ fake .. "/bin/prettierd" }, { stdin = "x" }):wait() -- not the picker's: it was there first
    local running = vim.tbl_keys(daemons())
    local mine = tonumber(vim.fn.readfile(fake .. "/pid")[1])
    ok(is_daemon(mine), "test setup: the fake daemon is not running")
    picker.pick(buf)
    local w = windows[1]
    preview(w, "f:prettierd")
    w.handle:close "quit"
    vim.wait(300)
    local alive = is_daemon(mine)
    uv.kill(mine, "sigterm")
    restore()
    ok(alive, "a daemon that was running before the picker opened was stopped (" .. #running .. " running)")
  end)

  it("a daemon another editor starts in another directory meanwhile survives; one in the picker's cwd goes", function()
    fake_core()
    local buf, fake = setup(false)
    local other = tmpdir()
    picker.pick(buf)
    local w = windows[1]
    preview(w, "f:prettierd") -- no prettier at hand: the daemon starts in the picker's cwd
    local mine = tonumber(vim.fn.readfile(fake .. "/pid")[1])
    local foreign = vim.system({ "bash", "-c", "exec -a prettierd cat" }, { stdin = true, cwd = other })
    wait_for(function()
      return is_daemon(foreign.pid)
    end)
    w.handle:close "quit"
    local mine_gone = exited { mine }
    local foreign_alive = is_daemon(foreign.pid)
    foreign:kill "sigkill"
    foreign:wait()
    restore()
    ok(mine_gone, "the daemon in the picker's directory is still alive")
    ok(foreign_alive, "a daemon started in another directory was stopped")
  end)

  it("the preview runs prettier once and starts no daemon when a prettier is at hand", function()
    if not has_node then
      return
    end
    fake_core()
    local before = daemons()
    local buf, fake = setup(true)
    picker.pick(buf)
    local w = windows[1]
    local r = preview(w, "f:prettierd")
    ok(r[1] and r[1].diff and r[1].diff:find("+HELLO", 1, true), vim.inspect(r))
    local started = new_pids(before)
    eq(0, count(fake .. "/daemon-calls"))
    eq(1, count(fake .. "/prettier-runs"))
    w.handle:close "quit"
    local left = new_pids(before)
    restore()
    eq({}, started, "the preview started a daemon")
    eq({}, left)
    ok(no_children(), "child processes of nvim remain")
  end)

  it("the same text and formatter is previewed once, and the cache is empty after close", function()
    if not has_node then
      return
    end
    fake_core()
    local buf, fake = setup(true)
    picker.pick(buf)
    local w = windows[1]
    preview(w, "f:prettierd")
    preview(w, "f:prettierd")
    eq(1, count(fake .. "/prettier-runs"), "asked twice, ran twice")
    ok(require("formatter-picker.dryrun").size() == 1, "one result cached")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "changed" })
    preview(w, "f:prettierd")
    eq(2, count(fake .. "/prettier-runs"), "an edited buffer must be formatted again")
    w.handle:close "quit"
    local size = require("formatter-picker.dryrun").size()
    restore()
    eq(0, size, "cache not dropped on close")
  end)

  it("a formatter daemon started by the save flow is stopped too", function()
    fake_core()
    local before = daemons()
    local buf, fake = setup(false)
    picker.pick(buf)
    local w = windows[1]
    w.spec.on_select { id = "f:prettierd" }
    for _, c in ipairs(confirms) do
      c.on_choice "y"
    end
    local called = count(fake .. "/daemon-calls")
    local left_ok = exited(new_pids(before))
    local left = new_pids(before)
    restore()
    ok(called >= 1, "the save flow never formatted through prettierd (test setup)")
    ok(left_ok and #left == 0, "daemon(s) still alive after the save flow: " .. vim.inspect(left))
  end)
end)
