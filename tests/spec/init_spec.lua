local fp = require "formatter-picker"

local function map_for(lhs)
  for _, m in ipairs(vim.api.nvim_get_keymap "n") do
    if m.lhs == lhs then
      return m
    end
  end
end

describe("setup", function()
  it("installs <leader>pf and <leader>fp as :FormatterPicker maps by default", function()
    vim.g.mapleader = " "
    fp.setup { register_filetypes = false }
    for _, lhs in ipairs { " pf", " fp" } do
      local m = map_for(lhs)
      ok(m, "no map for '" .. lhs .. "'")
      eq("<Cmd>FormatterPicker<CR>", m.rhs)
    end
  end)

  it("installs no key with keys = false", function()
    pcall(vim.keymap.del, "n", " pf")
    pcall(vim.keymap.del, "n", " fp")
    fp.setup { keys = false, register_filetypes = false }
    eq(nil, map_for " pf")
    eq(nil, map_for " fp")
  end)

  it("installs only the keys it is given", function()
    fp.setup { keys = { pick = { "<leader>zq" } }, register_filetypes = false }
    ok(map_for " zq")
    eq(nil, map_for " pf")
    pcall(vim.keymap.del, "n", " zq")
  end)

  it("exposes NONE for conform's format_on_save", function()
    eq("none", fp.NONE)
  end)
end)

describe(":FormatterPicker", function()
  it("is defined at startup with the forget and ask subcommands", function()
    vim.cmd.runtime "plugin/formatter-picker.lua"
    eq(2, vim.fn.exists ":FormatterPicker")
    local commands = require "formatter-picker.commands"
    eq({ "ask", "forget", "pick" }, commands.complete("", "FormatterPicker ", 0))
    eq({ "forget" }, commands.complete("f", "FormatterPicker f", 0))
  end)

  it("says what it expected for an unknown argument", function()
    local messages = {}
    local notify = vim.notify
    vim.notify = function(msg)
      messages[#messages + 1] = msg
    end
    require("formatter-picker.commands").dispatch({ "bogus" }, false)
    vim.notify = notify
    eq("formatter-picker: unknown argument 'bogus' (expected ask|forget|pick)", messages[1])
  end)
end)
