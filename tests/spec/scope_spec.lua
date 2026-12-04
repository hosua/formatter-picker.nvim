local scope = require "formatter-picker.scope"

local no_folders = function()
  return nil
end
local globals = function(extra)
  return vim.tbl_extend("force", { names = {}, exts = {}, fts = {}, noext = nil }, extra or {})
end

describe("scope.ORDER", function()
  it("is narrowest first: file, name, ext, noext_dir, noext, ft", function()
    eq({ "file", "name", "ext", "noext_dir", "noext", "ft" }, scope.ORDER)
  end)
end)

describe("scope.first (file beats name beats extension beats filetype)", function()
  it("takes the narrowest saved scope", function()
    eq("a", scope.first { file = "a", name = "b", ext = "c", ft = "d" })
    eq("b", scope.first { name = "b", ext = "c", ft = "d" })
    eq("c", scope.first { ext = "c", ft = "d" })
    eq("d", scope.first { ft = "d" })
  end)

  it("returns the scope it came from", function()
    local value, from = scope.first { name = "b", ft = "d" }
    eq("b", value)
    eq("name", from)
  end)

  it("is nil when nothing is saved", function()
    eq(nil, scope.first {})
  end)

  it("prefers the folder's no-extension choice over the global one", function()
    eq("dir", scope.first { noext_dir = "dir", noext = "global" })
  end)
end)

describe("scope.covering", function()
  it("ignores narrower scopes: this-file does not cover the whole extension", function()
    local value = scope.covering({ file = "only-this" }, "ext")
    eq(nil, value)
  end)

  it("uses a saved choice at the scope or a wider one", function()
    local value, from = scope.covering({ file = "x", ft = "wide" }, "name")
    eq("wide", value)
    eq("ft", from)
    value, from = scope.covering({ ext = "e", ft = "wide" }, "ext")
    eq("e", value)
    eq("ext", from)
  end)
end)

describe("scope.collect", function()
  it("reads this file from its folder, the name and filetype from the globals", function()
    local folder = function(dir)
      if dir == "/p" then
        return { files = { ["a.lua"] = { formatter = "f" } } }
      end
    end
    local out = scope.collect(
      { path = "/p/a.lua", filetype = "lua" },
      folder,
      globals { names = { ["a.lua"] = { formatter = "n" } }, fts = { lua = { formatter = "t" } } }
    )
    eq({ formatter = "f" }, out.file)
    eq({ formatter = "n" }, out.name)
    eq({ formatter = "t" }, out.ft)
  end)

  it("finds an extension choice in the nearest folder up the tree, then the old global one", function()
    local folder = function(dir)
      if dir == "/repo" then
        return { exts = { scene = { formatter = "repo" } } }
      end
    end
    local out = scope.collect({ path = "/repo/deep/er/x.scene", filetype = "" }, folder, globals())
    eq({ formatter = "repo" }, out.ext)
    out = scope.collect(
      { path = "/other/x.scene", filetype = "" },
      folder,
      globals { exts = { scene = { formatter = "old" } } }
    )
    eq({ formatter = "old" }, out.ext)
  end)

  it("gives a file without an extension the noext scopes, never the ext one", function()
    local folder = function(dir)
      if dir == "/p" then
        return { noext = { formatter = "dir" } }
      end
    end
    local out =
      scope.collect({ path = "/p/Makefile", filetype = "make" }, folder, globals { noext = { formatter = "g" } })
    eq({ formatter = "dir" }, out.noext_dir)
    eq({ formatter = "g" }, out.noext)
    eq(nil, out.ext)
  end)

  it("gives no filetype scope to a buffer without a filetype, and nothing to an unnamed one", function()
    local out =
      scope.collect({ path = nil, filetype = "" }, no_folders, globals { fts = { [""] = { formatter = "x" } } })
    eq({}, out)
  end)
end)

describe("scope.by_field (the global no-extension rule is only a fallback)", function()
  local choices = { noext = { formatter = "shfmt", filetype = "sh" }, ft = { formatter = "ft" } }

  it("applies to a file with no filetype", function()
    eq("shfmt", scope.by_field(choices, "formatter", "").noext)
  end)

  it("applies to a file the rule itself gave its filetype", function()
    eq("shfmt", scope.by_field(choices, "formatter", "sh").noext)
  end)

  it("leaves a Makefile (a filetype Neovim identified) alone", function()
    eq(nil, scope.by_field(choices, "formatter", "make").noext)
  end)

  it("still reports the saved filetype for the highlight lines", function()
    eq("sh", scope.by_field(choices, "filetype", "make").noext)
  end)
end)

describe("scope paths", function()
  it("path_ext", function()
    eq("gz", scope.path_ext "/x/foo.tar.gz")
    eq(nil, scope.path_ext "/x/Makefile")
    eq(nil, scope.path_ext "/x/.bashrc")
  end)

  it("dir_and_parents is nearest first", function()
    eq({ "/a/b", "/a", "/" }, scope.dir_and_parents "/a/b")
  end)
end)
