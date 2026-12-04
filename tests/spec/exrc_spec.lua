local exrc = require "formatter-picker.exrc"

local rules = {
  files = { ["a.lua"] = { formatter = "stylua" } },
  exts = { scene = { filetype = "jsonc", formatter = "prettierd" } },
}

describe("exrc block", function()
  it("renders a block that parses back to the rules", function()
    eq(rules, exrc.parse(exrc.render(rules)))
  end)

  it("calls add_folder on formatter-picker's state module, inside a pcall", function()
    local text = exrc.render(rules)
    ok(text:find('require("formatter-picker.state").add_folder', 1, true))
    ok(text:find("pcall(function()", 1, true))
  end)

  it("parses only the table: the rest of the file is never run", function()
    local content = "vim.g.boom = 1\n" .. exrc.render(rules) .. "vim.g.boom2 = 1\n"
    eq(rules, exrc.parse(content))
    eq(nil, vim.g.boom)
  end)

  it("refuses a block that is not just a table (loaded with an empty environment)", function()
    local evil = exrc.BEGIN
      .. ": x\nlocal formatter_picker = vim.fn.system('true')\npcall(function() end)\n"
      .. exrc.END
      .. "\n"
    eq(nil, exrc.parse(evil))
  end)

  it("is nil without a block", function()
    eq(nil, exrc.parse "vim.o.number = true\n")
  end)
end)

describe("exrc.replace", function()
  it("makes a new file out of nothing", function()
    eq(exrc.render(rules), exrc.replace(nil, rules))
  end)

  it("appends after the user's own text and keeps it", function()
    local out = exrc.replace("vim.o.tabstop = 2\n", rules)
    ok(vim.startswith(out, "vim.o.tabstop = 2\n\n" .. exrc.BEGIN))
    eq(rules, exrc.parse(out))
  end)

  it("rewrites the block in place, keeping text before and after it", function()
    local first = "-- mine\n" .. exrc.render(rules) .. "-- also mine\n"
    local out = exrc.replace(first, { files = {} })
    ok(vim.startswith(out, "-- mine\n"))
    ok(vim.endswith(out, "-- also mine\n"))
    out = exrc.replace(first, { names = { x = 1 } })
    eq({ names = { x = 1 } }, exrc.parse(out))
    ok(vim.startswith(out, "-- mine\n") and vim.endswith(out, "-- also mine\n"))
  end)

  it("removes the block for empty rules and leaves nothing when the file was only the block", function()
    eq("", exrc.replace(exrc.render(rules), {}))
    eq("-- mine\n", exrc.replace("-- mine\n" .. exrc.render(rules), {}))
  end)
end)
