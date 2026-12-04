-- Defines :FormatterPicker at startup without loading the plugin's Lua modules.
-- Everything heavy is required inside the callbacks, so a lazy.nvim
-- `cmd = { "FormatterPicker" }` stub and this file agree on the same entry point.
if vim.g.loaded_formatter_picker then
  return
end
vim.g.loaded_formatter_picker = true

vim.api.nvim_create_user_command("FormatterPicker", function(args)
  require("formatter-picker.commands").dispatch(args.fargs, args.bang)
end, {
  nargs = "*",
  bang = true,
  desc = "Pick a conform formatter for this file (forget: clear saved choice, ask: re-enable the prompt)",
  complete = function(arglead, cmdline, pos)
    return require("formatter-picker.commands").complete(arglead, cmdline, pos)
  end,
})
