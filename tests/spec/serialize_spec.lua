local S = require "formatter-picker.serialize"

describe("serialize", function()
  it("writes sorted, indented Lua that loads back to the same table", function()
    local t = {
      exts = { rml = { filetype = "html", formatter = "prettierd" } },
      never_ask = true,
      names = { Makefile = { formatter = "cmake_format" } },
    }
    local text = S.serialize(t)
    eq(t, load("return " .. text)())
    ok(text:find("exts = {\n  .-never_ask = true", 1) ~= nil, "keys sorted: exts, names, never_ask")
  end)

  it("quotes keys that are not identifiers or are Lua keywords", function()
    local text = S.serialize { ["my.file"] = 1, ["end"] = 2, plain = 3 }
    ok(text:find('["my.file"] = 1', 1, true))
    ok(text:find('["end"] = 2', 1, true))
    ok(text:find("plain = 3", 1, true))
  end)

  it("escapes strings", function()
    eq('a "b"\n', load("return " .. S.serialize 'a "b"\n')())
  end)

  it("writes an empty table as {}", function()
    eq("{}", S.serialize {})
  end)
end)

describe("prune", function()
  it("drops empty tables at every depth", function()
    eq({ a = { b = { c = 1 } } }, S.prune { a = { b = { c = 1 }, d = {} }, e = { f = {} } })
  end)
end)
