--- Config: defaults, validation, and the resolved table the rest of the
--- plugin reads. The defaults table below IS the README's config section;
--- keep the two identical.
local M = {}

--- @class FormatterPickerConfig
--- @field choices_file string Lua file holding the choices that are not tied to a folder (names, filetypes, no-extension, never_ask). A config that wants them in git points this at a tracked file.
--- @field keys { pick: string[]|false } normal-mode keys that open the picker; false installs none
--- @field ui "auto"|"opentui"|"popup" which list renderer to use; auto prefers opentui.nvim when it is installed
--- @field notify boolean show the info messages ("saved in ...", "aborted"); warnings and errors always show
--- @field toast_ms integer how long the "Formatter saved" toast stays
--- @field format_timeout_ms integer timeout of the format run right after a choice is saved
--- @field preview_max_bytes integer buffers over this size get no dry-run preview (0 = no limit); prettier on a big file needs hundreds of MB
--- @field register_filetypes boolean feed the saved filetypes to vim.filetype.add in setup()
M.defaults = {
  choices_file = vim.fn.stdpath "data" .. "/formatter-picker/choices.lua",
  keys = { pick = { "<leader>pf", "<leader>fp" } },
  ui = "auto",
  notify = true,
  toast_ms = 8000,
  format_timeout_ms = 2000,
  preview_max_bytes = 262144,
  register_filetypes = true,
}

local resolved

--- Collect "a.b.c" paths present in `user` but absent from `defaults`, so a
--- typo in the user's opts is reported instead of silently ignored.
local function unknown_keys(user, defaults, prefix, out)
  for k, v in pairs(user) do
    local path = prefix .. tostring(k)
    if defaults[k] == nil then
      out[#out + 1] = path
    elseif type(v) == "table" and type(defaults[k]) == "table" and not vim.islist(defaults[k]) then
      unknown_keys(v, defaults[k], path .. ".", out)
    end
  end
  return out
end

--- The first problem in a resolved config, named by its dotted option path.
--- @param cfg table
--- @return string|nil
function M.validate(cfg)
  local function bad(name, want)
    return ("%s: expected %s"):format(name, want)
  end
  for name, want in pairs {
    choices_file = "string",
    notify = "boolean",
    toast_ms = "number",
    format_timeout_ms = "number",
    preview_max_bytes = "number",
    register_filetypes = "boolean",
  } do
    if type(cfg[name]) ~= want then
      return bad(name, want)
    end
  end
  if not vim.tbl_contains({ "auto", "opentui", "popup" }, cfg.ui) then
    return bad("ui", '"auto", "opentui" or "popup"')
  end
  local keys = cfg.keys
  if keys ~= false and not (type(keys) == "table" and (keys.pick == false or type(keys.pick) == "table")) then
    return bad("keys", "false or { pick = string[]|false }")
  end
end

--- @param opts table|nil
--- @return FormatterPickerConfig cfg, string[] unknown
function M.resolve(opts)
  opts = opts or {}
  local unknown = unknown_keys(opts, M.defaults, "", {})
  table.sort(unknown)
  local cfg = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  local err = M.validate(cfg)
  if err then
    vim.notify("formatter-picker: bad config: " .. err .. "; using the defaults", vim.log.levels.ERROR)
    cfg = vim.deepcopy(M.defaults)
  end
  cfg.choices_file = vim.fn.expand(cfg.choices_file)
  resolved = cfg
  if #unknown > 0 then
    vim.notify("formatter-picker: unknown config key(s): " .. table.concat(unknown, ", "), vim.log.levels.WARN)
  end
  return resolved, unknown
end

--- @return FormatterPickerConfig
function M.get()
  return resolved or M.resolve()
end

return M
