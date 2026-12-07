--- Format-on-save switch for the picker window's `f` key. Conform's format-on-save is one
--- BufWritePre autocmd in its "Conform" group; switching it off takes that autocmd out and
--- keeps it, switching it on puts it back. Nothing is saved: a restart brings back the config.
local M = {}

local saved

local function find()
  local ok, cmds = pcall(vim.api.nvim_get_autocmds, { group = "Conform", event = "BufWritePre" })
  return ok and cmds or {}
end

--- Is conform going to format on save right now?
--- @return boolean
function M.get()
  return #find() > 0
end

--- @return boolean on the new state (false too when there was nothing to switch on)
function M.toggle()
  local cmds = find()
  if #cmds > 0 then
    saved = cmds
    for _, c in ipairs(cmds) do
      pcall(vim.api.nvim_del_autocmd, c.id)
    end
    return false
  end
  if not saved then
    return false
  end
  for _, c in ipairs(saved) do
    vim.api.nvim_create_autocmd("BufWritePre", {
      group = "Conform",
      pattern = c.pattern,
      desc = c.desc,
      callback = c.callback,
    })
  end
  saved = nil
  return true
end

return M
