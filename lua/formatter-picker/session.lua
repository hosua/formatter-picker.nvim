--- What one picker run owns: the dry-run cache and the formatter daemons it started.
---
--- `begin()` ... `finish()` bracket a stretch of work that may start a formatter daemon (the
--- window with its previews, the save flow, the filetype guess). They nest: the daemons that
--- were not alive when the outermost `begin()` ran and run in a directory a formatter was noted for
--- (`note_formatter`) are stopped and the cache is dropped when
--- the matching outermost `finish()` runs, and again at VimLeavePre when a `finish()` never came.
local M = {}

local depth = 0
local before = {}
local cwds = {}
local group

local function cleanup()
  depth = 0
  require("formatter-picker.dryrun").clear()
  local stopped = require("formatter-picker.daemons").reap(before, cwds)
  cwds = {}
  return stopped
end

--- Say that a formatter ran in `dir` (a real path), so a daemon started there may be stopped.
--- @param dir string|nil
function M.note_cwd(dir)
  if dir then
    cwds[dir] = true
  end
end

--- Say that `formatter` is about to run for `bufnr`: note the directory conform runs it in.
--- @param bufnr integer
--- @param formatter string
function M.note_formatter(bufnr, formatter)
  M.note_cwd(require("formatter-picker.daemons").formatter_cwd(bufnr, formatter))
end

function M.begin()
  if depth == 0 then
    before = require("formatter-picker.daemons").snapshot()
    cwds = {}
    group = group or vim.api.nvim_create_augroup("FormatterPickerSession", { clear = true })
    vim.api.nvim_create_autocmd("VimLeavePre", { group = group, once = true, callback = cleanup })
  end
  depth = depth + 1
end

--- @return integer[] pids of the daemons stopped (empty unless this closed the outermost bracket)
function M.finish()
  if depth == 0 then
    return {}
  end
  depth = depth - 1
  if depth > 0 then
    return {}
  end
  if group then
    pcall(vim.api.nvim_clear_autocmds, { group = group })
  end
  return cleanup()
end

--- @return boolean true between the outermost begin() and finish()
function M.active()
  return depth > 0
end

return M
