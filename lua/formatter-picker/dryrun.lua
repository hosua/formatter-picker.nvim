--- Dry run of a formatter on a copy of the buffer's lines, for the preview pane. Nothing is
--- written to the buffer or to the file: conform runs the formatter on the lines it is given
--- (its own temp copy when the formatter wants a file) and the result is shown as a diff.
local M = {}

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

--- Run `formatter` on the buffer's lines. `cb(result)` gets what `result` returns, later and at
--- most once; a formatter that is not installed answers with an error line.
--- @param bufnr integer
--- @param formatter string
--- @param cb fun(r: table)
function M.run(bufnr, formatter, cb)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return cb { error = "the buffer is gone" }
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local path = vim.api.nvim_buf_get_name(bufnr)
  local name = path ~= "" and vim.fs.basename(path) or nil
  local ok, conform = pcall(require, "conform")
  if not ok then
    return cb { error = "conform.nvim is not installed" }
  end
  local done = false
  local function finish(r)
    if not done then
      done = true
      vim.schedule(function()
        cb(r)
      end)
    end
  end
  local started, err = pcall(conform.format_lines, { formatter }, lines, {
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
