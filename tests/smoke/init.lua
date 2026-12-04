-- Minimal init for the tmux smoke tests: this checkout, its dependencies, a fake Mason registry
-- (the smoke script puts fake stylua/shfmt/prettierd on PATH that just `cat`), so no formatter
-- has to be installed and the picker has something to list. Choices go to $FP_SMOKE_CHOICES.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")
vim.opt.runtimepath:prepend(root)
package.path = root .. "/tests/?.lua;" .. package.path
require "deps"
vim.o.termguicolors = true
vim.o.winborder = "rounded"
vim.g.mapleader = " "

package.loaded["mason-registry"] = {
  get_installed_packages = function()
    local function pkg(name, languages)
      return { name = name, spec = { categories = { "Formatter" }, bin = { [name] = "x" }, languages = languages } }
    end
    return { pkg("stylua", { "Lua" }), pkg("shfmt", { "Shell", "Bash" }), pkg("prettierd", { "JavaScript" }) }
  end,
}
require("conform").setup { formatters_by_ft = { lua = { "stylua" }, sh = { "shfmt" }, css = { "prettierd" } } }
require("formatter-picker").setup { choices_file = assert(os.getenv "FP_SMOKE_CHOICES") }
