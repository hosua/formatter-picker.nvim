--- The managed block the picker keeps in a folder's `.nvim.lua` (Neovim's
--- 'exrc' project config, `:h exrc`), and the trust checks around it.
---
--- The block is a Lua table plus a pcall that hands it to `add_folder` when
--- 'exrc' runs the file. Everything outside the block belongs to the user.
--- Text handling is pure; only `trusted` and `write` touch the disk.
local serialize = require "formatter-picker.serialize"

local M = {}

M.FILE = ".nvim.lua"
M.BEGIN = "-- >>> formatter-picker"
M.END = "-- <<< formatter-picker"

--- The table inside a block, or nil. The text between `local
--- formatter_picker =` and the `pcall(` line is loaded with no environment,
--- so it can only build a table.
--- @param content string whole file
--- @return table|nil
function M.parse(content)
  local s = content:find(M.BEGIN, 1, true)
  local e = s and content:find(M.END, s, true)
  if not e then
    return nil
  end
  local body = content:sub(s, e):match "local formatter_picker = (.-)\npcall%("
  local chunk = body and load("return " .. body, "=formatter-picker block", "t", {})
  local ok, rules = pcall(chunk or error)
  return ok and type(rules) == "table" and rules or nil
end

--- @param rules table
--- @return string
function M.render(rules)
  return table.concat({
    M.BEGIN .. ": choices saved by <leader>pf / :FormatterPicker. The picker rewrites this block;",
    "-- everything outside it is yours. Needs 'exrc' and :trust (`:h exrc`).",
    "local formatter_picker = " .. serialize.serialize(rules),
    "pcall(function()",
    '  require("formatter-picker.state").add_folder(debug.getinfo(1, "S").source:sub(2), formatter_picker)',
    "end)",
    M.END,
    "",
  }, "\n")
end

--- `old` (the file as it is, nil when missing) with its block replaced by the
--- block for `rules`, or appended after the user's own text. Empty rules
--- remove the block. Whatever is left empty comes back as "".
--- @param old string|nil
--- @param rules table already pruned
--- @return string
function M.replace(old, rules)
  local block = vim.tbl_isempty(rules) and "" or M.render(rules)
  local s = old and old:find(M.BEGIN, 1, true)
  local e = s and old:find(M.END, s, true)
  if e then
    local after = old:find("\n", e, true)
    return old:sub(1, s - 1) .. block .. (after and old:sub(after + 1) or "")
  elseif old and old:match "%S" then
    -- LuaJIT's gsub matches an empty string again after "\n+$", hence the explicit strip.
    return (old:gsub("\n+$", "")) .. "\n\n" .. block
  end
  return block
end

--- @param file string
--- @return string|nil
function M.read(file)
  local f = io.open(file, "rb")
  if not f then
    return nil
  end
  local content = f:read "*a"
  f:close()
  return content
end

--- Temp file + rename, so a crash never leaves half a file.
--- @param file string
--- @param content string
--- @return boolean ok
function M.write_atomic(file, content)
  local tmp = ("%s.%d.tmp"):format(file, vim.uv.os_getpid())
  local f, err = io.open(tmp, "wb")
  if not f then
    vim.notify("formatter-picker: cannot write " .. file .. ": " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  f:write(content)
  f:close()
  local ok, rename_err = os.rename(tmp, file)
  if not ok then
    os.remove(tmp)
    vim.notify("formatter-picker: cannot write " .. file .. ": " .. tostring(rename_err), vim.log.levels.ERROR)
  end
  return ok == true
end

--- Is this exact content of `file` on Neovim's :trust list? Read-only twin of
--- vim.secure.read, which would prompt.
--- @param file string
--- @param content string
--- @return boolean
function M.trusted(file, content)
  local real = vim.uv.fs_realpath(file)
  local db = real and M.read(vim.fn.stdpath "state" .. "/trust")
  if not db then
    return false
  end
  local hash = vim.fn.sha256(content)
  for line in vim.gsplit(db, "\n") do
    local h, p = line:match "^(%S+) (.+)$"
    if p == real then
      return h == hash
    end
  end
  return false
end

return M
