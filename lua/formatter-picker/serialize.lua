--- Lua tables as text, for the files the picker writes. Pure.
local M = {}

local KEYWORDS = {}
for kw in
  ([[and break do else elseif end false for function goto if in local nil not or repeat return then
  true until while]]):gmatch "%a+"
do
  KEYWORDS[kw] = true
end

--- Stable, readable Lua for a table of strings/booleans with string keys.
--- @param v any
--- @param indent string|nil
--- @return string
function M.serialize(v, indent)
  indent = indent or ""
  if type(v) ~= "table" then
    return type(v) == "string" and ("%q"):format(v) or tostring(v)
  end
  local keys = vim.tbl_keys(v)
  table.sort(keys)
  if #keys == 0 then
    return "{}"
  end
  local inner = indent .. "  "
  local parts = {}
  for _, k in ipairs(keys) do
    local key = (k:match "^[%a_][%w_]*$" and not KEYWORDS[k]) and k or ("[%q]"):format(k)
    parts[#parts + 1] = ("%s%s = %s,"):format(inner, key, M.serialize(v[k], inner))
  end
  return "{\n" .. table.concat(parts, "\n") .. "\n" .. indent .. "}"
end

--- Drop empty tables and empty choices so the files stay small. Mutates `t`.
--- @param t table
--- @return table
function M.prune(t)
  for k, v in pairs(t) do
    if type(v) == "table" then
      M.prune(v)
      if vim.tbl_isempty(v) then
        t[k] = nil
      end
    end
  end
  return t
end

return M
