--- :FormatterPicker [forget|ask] dispatcher and its completion. No argument opens the picker.
local M = {}

--- @type table<string, fun(args: string[], bang: boolean)>
M.subcommands = {
  pick = function()
    require("formatter-picker").pick()
  end,
  forget = function()
    require("formatter-picker.picker").forget()
  end,
  ask = function()
    require("formatter-picker.picker").ask_again()
  end,
}

--- @param fargs string[]
--- @param bang boolean
function M.dispatch(fargs, bang)
  local sub = fargs[1]
  if sub == nil then
    return M.subcommands.pick({}, bang)
  end
  local fn = M.subcommands[sub]
  if not fn then
    local names = vim.tbl_keys(M.subcommands)
    table.sort(names)
    vim.notify(
      ("formatter-picker: unknown argument '%s' (expected %s)"):format(sub, table.concat(names, "|")),
      vim.log.levels.ERROR
    )
    return
  end
  fn(vim.list_slice(fargs, 2), bang)
end

--- @return string[]
function M.complete(arglead, cmdline, _)
  local words = vim.split(cmdline, "%s+")
  if #words > 2 then
    return {}
  end
  local names = vim.tbl_keys(M.subcommands)
  table.sort(names)
  return vim.tbl_filter(function(n)
    return vim.startswith(n, arglead)
  end, names)
end

return M
