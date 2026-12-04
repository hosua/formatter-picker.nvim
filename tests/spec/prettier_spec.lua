local prettier = require "formatter-picker.prettier"

local function args(over)
  return prettier.args(vim.tbl_extend("force", {
    formatter = "prettierd",
    scope = "file",
    ft_scope = "ft",
    path = "/p/demo.scene",
    known_filetype = false,
    filetype = "",
    lines = { '{ "a": 1 }' },
  }, over or {}))
end

describe("prettier.args", function()
  it("passes jsonc for an unknown extension whose text looks like JSON", function()
    eq({ "--parser=jsonc" }, args())
  end)

  it("uses the buffer's filetype parser when there is one", function()
    eq({ "--parser=json5" }, args { filetype = "json5" })
  end)

  it("stays out of the way for a file Neovim already identifies, when prettier was not picked for it", function()
    eq({}, args { formatter = "stylua", known_filetype = true, filetype = "javascript" })
  end)

  it("still passes the parser when prettier was picked for this file/name/extension", function()
    eq({ "--parser=babel" }, args { known_filetype = true, filetype = "javascript" })
  end)

  it("leaves a filetype-wide pick alone: prettier knows those files", function()
    eq({}, args { scope = "ft", known_filetype = true, filetype = "javascript" })
  end)

  it("no JSON fallback during a filetype-guess dry run", function()
    eq({}, args { dry_run = true })
  end)

  it("is empty when the text is not JSON and the filetype has no parser", function()
    eq({}, args { lines = { "hello" } })
  end)

  it("looks_like_json skips comments", function()
    ok(prettier.looks_like_json { "// c", "/* x */", "{ }" })
    ok(not prettier.looks_like_json { "x = {" })
  end)
end)
