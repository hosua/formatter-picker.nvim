local config = require "formatter-picker.config"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")

describe("README", function()
  it("shows the default configuration table exactly as config.defaults", function()
    local f = assert(io.open(root .. "/README.md", "rb"))
    local text = f:read "*a"
    f:close()
    local block = text:match "## Configuration\n\n```lua\n(.-)\n```"
    ok(block, "no lua block under ## Configuration")
    local shown = assert(load("return " .. block, "=README", "t", { vim = vim }))()
    eq(config.defaults, shown)
  end)

  it("documents every subcommand", function()
    local f = assert(io.open(root .. "/README.md", "rb"))
    local text = f:read "*a"
    f:close()
    for name in pairs(require("formatter-picker.commands").subcommands) do
      if name ~= "pick" then
        ok(text:find(":FormatterPicker " .. name, 1, true), "README lacks :FormatterPicker " .. name)
      end
    end
  end)
end)
