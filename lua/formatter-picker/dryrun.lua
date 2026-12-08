--- Dry run of a formatter on a copy of the buffer's lines, for the preview pane. Nothing is
--- written to the buffer or to the file: conform runs the formatter on the lines it is given
--- (its own temp copy when the formatter wants a file) and the result is shown as a diff.
---
--- Memory: prettierd would start a node daemon that outlives the picker, so the preview runs
--- prettier once as a plain process instead (the project's own prettier, else the one bundled
--- with prettierd) and the process is gone when the diff is back. Results are cached per
--- (buffer, changedtick, formatter) while the picker is open (at most `MAX_ENTRIES`, each at
--- most `MAX_DIFF_LINES` lines) and dropped by `clear()` when it closes.
local M = {}

M.MAX_ENTRIES = 8
M.MAX_DIFF_LINES = 2000

local ONESHOT = "formatter_picker_prettier"

--- Unified diff of two line lists. Pure. Empty string when they are equal.
--- @param old string[]
--- @param new string[]
--- @param name string|nil file label for the header
--- @return string
function M.diff(old, new, name)
  local a = table.concat(old, "\n") .. "\n"
  local b = table.concat(new, "\n") .. "\n"
  if a == b then
    return ""
  end
  local text = vim.diff(a, b, { result_type = "unified", ctxlen = 3 })
  text = type(text) == "string" and text or ""
  if text == "" then
    return ""
  end
  return ("--- %s\n+++ %s (formatted)\n%s"):format(name or "buffer", name or "buffer", text)
end

--- The text the preview shows for a formatter. Pure given conform's answer.
--- @param err table|string|nil conform's error
--- @param old string[]
--- @param new string[]|nil
--- @param name string|nil
--- @return { diff: string }|{ message: string }|{ error: string }
function M.result(err, old, new, name)
  if err then
    return { error = type(err) == "table" and err.message or tostring(err) }
  end
  local d = M.diff(old, new or old, name)
  if d == "" then
    return { message = "Already formatted: no changes" }
  end
  return { diff = d }
end

--- Prettier's bin script: the project's own (node_modules/prettier in the file's directory or
--- above), else the copy bundled with prettierd. Nil when neither is found.
--- @param dirname string|nil directory of the buffer's file
--- @return string|nil
function M.prettier_cli(dirname)
  local function in_dir(dir)
    for _, rel in ipairs { "bin/prettier.cjs", "bin/prettier.js" } do
      local path = dir .. "/node_modules/prettier/" .. rel
      if vim.uv.fs_stat(path) then
        return path
      end
    end
  end
  local function walk(start)
    for dir in vim.fs.parents(start .. "/x") do
      local found = in_dir(dir)
      if found then
        return found
      end
    end
  end
  if dirname and dirname ~= "" then
    local found = walk(dirname)
    if found then
      return found
    end
  end
  local exe = vim.fn.exepath "prettierd"
  local real = exe ~= "" and vim.uv.fs_realpath(exe) or nil
  return real and walk(vim.fs.dirname(real)) or nil
end

--- dirname of each buffer -> prettier script, read by the oneshot formatter below.
local clis = {}

--- Teach conform a formatter that runs prettier once, with prettierd's own settings (cwd,
--- append_args) but not its daemon. Returns its name, or nil when it cannot be set up (no
--- node, no prettier): the caller then uses prettierd itself.
--- @param conform table
--- @param bufnr integer
--- @param dirname string
--- @return string|nil
function M.oneshot(conform, bufnr, dirname)
  local node = vim.fn.exepath "node"
  local cli = node ~= "" and M.prettier_cli(dirname) or nil
  if not cli then
    return nil
  end
  clis[bufnr] = cli
  conform.formatters[ONESHOT] = function(buf)
    local base = conform.get_formatter_config("prettierd", buf) or {}
    return vim.tbl_extend("force", base, {
      inherit = false,
      command = node,
      args = function(_, ctx)
        return { clis[ctx.buf] or cli, "--stdin-filepath", ctx.filename }
      end,
      range_args = false,
    })
  end
  return ONESHOT
end

--- Cache: key -> result, oldest first in `order`. In flight: key -> callbacks waiting.
local cache, order, inflight = {}, {}, {}

--- Drop every cached result (the picker closed). Answers still in flight are ignored.
function M.clear()
  cache, order, inflight = {}, {}, {}
  clis = {}
end

--- @return integer entries cached right now
function M.size()
  return #order
end

--- Cut a diff to `MAX_DIFF_LINES` lines. Pure.
--- @param r table a result
--- @return table
function M.bound(r)
  if not r.diff then
    return r
  end
  local lines = vim.split(r.diff, "\n", { plain = true })
  if #lines <= M.MAX_DIFF_LINES then
    return r
  end
  local kept = vim.list_slice(lines, 1, M.MAX_DIFF_LINES)
  kept[#kept + 1] = ("... %d more diff lines not shown"):format(#lines - M.MAX_DIFF_LINES)
  return { diff = table.concat(kept, "\n") }
end

local function remember(key, r)
  if cache[key] == nil then
    order[#order + 1] = key
    if #order > M.MAX_ENTRIES then
      cache[table.remove(order, 1)] = nil
    end
  end
  cache[key] = r
end

--- Run `formatter` on the buffer's lines. `cb(result)` gets what `result` returns, later and at
--- most once; a formatter that is not installed answers with an error line. The same
--- (buffer, text, formatter) asked again while the picker is open is answered from the cache,
--- or joins the run already going.
--- @param bufnr integer
--- @param formatter string
--- @param cb fun(r: table)
function M.run(bufnr, formatter, cb)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return cb { error = "the buffer is gone" }
  end
  local key = ("%d:%d:%s"):format(bufnr, vim.api.nvim_buf_get_changedtick(bufnr), formatter)
  if cache[key] then
    local r = cache[key]
    return vim.schedule(function()
      cb(r)
    end)
  end
  if inflight[key] then
    table.insert(inflight[key], cb)
    return
  end
  local waiting = { cb }
  inflight[key] = waiting
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local path = vim.api.nvim_buf_get_name(bufnr)
  local name = path ~= "" and vim.fs.basename(path) or nil
  local ok, conform = pcall(require, "conform")
  local done = false
  local function finish(r)
    if done then
      return
    end
    done = true
    vim.schedule(function()
      if inflight[key] ~= waiting then
        return -- cleared while it ran: the picker is gone
      end
      inflight[key] = nil
      if not r.error then
        r = M.bound(r)
        remember(key, r)
      end
      for _, f in ipairs(waiting) do
        f(r)
      end
    end)
  end
  if not ok then
    return finish { error = "conform.nvim is not installed" }
  end
  local run_as = formatter
  if formatter == "prettierd" then
    run_as = M.oneshot(conform, bufnr, path ~= "" and vim.fs.dirname(path) or vim.fn.getcwd()) or formatter
  end
  local started, err = pcall(conform.format_lines, { run_as }, lines, {
    bufnr = bufnr,
    async = true,
    quiet = true,
    timeout_ms = 2000,
  }, function(e, new)
    finish(M.result(e, lines, new, name))
  end)
  if not started then
    finish { error = tostring(err) }
  end
end

return M
