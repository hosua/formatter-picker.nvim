local model = require "formatter-picker.model"

describe("model.wrap", function()
  it("wraps at the width without splitting words", function()
    eq({ "aaa bbb", "ccc" }, model.wrap("aaa bbb ccc", 8))
  end)
  it("note keeps the level on every line", function()
    local text = ("word "):rep(20)
    local lines = model.note(text, "warn")
    eq(2, #lines)
    eq("warn", lines[1].level)
    eq("warn", lines[2].level)
  end)
end)

describe("model.quote", function()
  it("names the NONE choice in words", function()
    eq("no formatter", model.quote "none")
    eq("`stylua`", model.quote "stylua")
    eq("`a`, no formatter", model.quote_list { "a", "none" })
  end)
end)

describe("model.describe_source", function()
  it("says where a choice came from, or that it was detected", function()
    eq("picked for this file", model.describe_source("/p/a.lua", "lua", "file"))
    eq("picked for files named `a.lua`", model.describe_source("/p/a.lua", "lua", "name"))
    eq("picked for `*.lua` files", model.describe_source("/p/a.lua", "lua", "ext"))
    eq("picked for filetype `lua`", model.describe_source("/p/a.lua", "lua", "ft"))
    eq("detected from filetype `lua`", model.describe_source("/p/a.lua", "lua", nil))
    eq("detected", model.describe_source("/p/a", "", nil))
  end)
end)

describe("model.mason_items", function()
  local packages = {
    { name = "stylua", spec = { categories = { "Formatter" }, bin = { stylua = "x" }, languages = { "Lua" } } },
    {
      name = "ruff",
      spec = { categories = { "Linter", "Formatter" }, bin = { ruff = "x" }, languages = { "Python" } },
    },
    { name = "lua-language-server", spec = { categories = { "LSP" }, bin = {} } },
    {
      name = "prettierd",
      spec = { categories = { "Formatter" }, bin = { prettierd = "x" }, languages = { "JavaScript", "HTML" } },
    },
  }
  local by_command = { stylua = { "stylua" }, ruff = { "ruff_format", "ruff_fix" }, prettierd = { "prettierd" } }

  it("matches a package to conform formatters by its name or its binaries, formatters only", function()
    local items = model.mason_items(packages, by_command)
    eq(
      { "prettierd", "ruff_fix", "ruff_format", "stylua" },
      vim.tbl_map(function(i)
        return i.id
      end, items)
    )
  end)

  it("labels a conform name that differs from the package, and lists the languages as a hint", function()
    local items = model.mason_items(packages, by_command)
    eq("ruff_format  ruff", items[3].label)
    eq("stylua", items[4].label)
    eq("keywords: lua", items[4].hint)
    eq({ "javascript", "html" }, items[1].languages)
  end)

  it("lists a formatter once even when two packages provide it", function()
    local dup = vim.list_extend(
      vim.deepcopy(packages),
      { { name = "stylua2", spec = { categories = { "Formatter" }, bin = { stylua = "x" } } } }
    )
    eq(4, #model.mason_items(dup, by_command))
  end)
end)

describe("model.group_items", function()
  local function items()
    return {
      { id = "stylua", label = "stylua", languages = { "lua" } },
      { id = "shfmt", label = "shfmt", languages = { "sh" } },
    }
  end

  it("puts the formatters for the filetype first and marks the ones in use", function()
    local groups = model.group_items(items(), "lua", { "stylua" })
    eq("Matches filetype `lua`", groups[1].title)
    eq("Other Mason formatters", groups[2].title)
    eq(true, groups[1].items[1].mark)
    eq("ok", groups[1].items[1].level)
    eq(false, groups[2].items[1].mark)
  end)

  it("has a single 'Installed' group when nothing matches or there is no filetype", function()
    local groups = model.group_items(items(), "", {})
    eq(1, #groups)
    eq("Installed Mason formatters", groups[1].title)
  end)

  it("none_group marks 'No formatter' when it is the current choice", function()
    eq(true, model.none_group(true).items[1].mark)
    eq("none", model.none_group(false).items[1].id)
  end)
end)

describe("model.formatter_filetypes", function()
  it("joins conform's mapping, Mason's languages (known filetypes only) and prettier's parsers", function()
    local out = model.formatter_filetypes(
      "prettierd",
      { "c++", "klingon" },
      { "cpp", "css", "json" },
      { css = { "prettierd" }, lua = { "stylua" } },
      { "json", "yaml" }
    )
    eq({ "cpp", "css", "json", "yaml" }, out)
  end)
end)

describe("model.scope_rows", function()
  local base = { path = "/r/src/a.lua", filetype = "lua", root = "/r", in_repo = true }

  it("a file with an extension gets file, name, ext and filetype rows, in that order", function()
    eq(
      { "file", "name", "ext", "ft" },
      vim.tbl_map(function(r)
        return r.id
      end, model.scope_rows(base))
    )
  end)

  it("says 'this directory' when there is no git repo", function()
    local rows = model.scope_rows(vim.tbl_extend("force", base, { in_repo = false }))
    eq("All `*.lua` files in this directory", rows[3].label)
  end)

  it("a file without an extension gets the two no-extension rows instead", function()
    local rows = model.scope_rows { path = "/r/rc", filetype = "", root = "/r", in_repo = false }
    eq(
      { "file", "name", "noext_dir", "noext" },
      vim.tbl_map(function(r)
        return r.id
      end, rows)
    )
  end)

  it("a buffer without a filetype gets no filetype row", function()
    local rows = model.scope_rows(vim.tbl_extend("force", base, { filetype = "" }))
    eq(3, #rows)
  end)
end)

describe("model.saved_lines", function()
  it("one line per saved scope, formatter first, then highlighting", function()
    local names = model.scope_names("/r/a.lua", "lua")
    eq({
      "formatter `stylua` for `*.lua` files in this repo",
      "formatter `x` for the `lua` filetype",
      "highlighting as `lua` for this file",
    }, model.saved_lines(names, { ext = "stylua", ft = "x" }, { file = "lua" }))
  end)
end)

describe("model.confirm_change", function()
  local function req(over)
    return vim.tbl_extend("force", {
      path = "/r/a.lua",
      ft = "lua",
      scope = "file",
      formatter = "stylua",
      new_ft = nil,
      current = {},
      from = nil,
      how_again = "Use :FormatterPicker",
    }, over or {})
  end

  it("asks nothing for a file nothing is known about", function()
    eq("free", model.confirm_change(req { ft = "", current = {} }).kind)
  end)

  it("refuses a pick that changes neither formatter nor filetype", function()
    local v = model.confirm_change(req { current = { "stylua" } })
    eq("refused", v.kind)
    ok(v.lines[1]:find("Nothing to change", 1, true))
  end)

  it("asks when the formatter changes, and says what the old one was", function()
    local v = model.confirm_change(req { current = { "prettierd" }, from = "ft" })
    eq("ask", v.kind)
    ok(v.message[1].text:find("already using `prettierd`", 1, true))
    eq("No, keep `prettierd`", v.no)
    eq("Yes, use `stylua`", v.yes)
  end)

  it("asks when only the filetype changes, and offers to highlight", function()
    local v = model.confirm_change(req { current = { "stylua" }, new_ft = "json" })
    eq("ask", v.kind)
    eq("Yes, use `stylua` and highlight as `json`", v.yes)
  end)

  it("adds the config advice for extension and filetype scopes only", function()
    eq(2, #model.confirm_change(req { current = { "x" }, scope = "file" }).message)
    eq(4, #model.confirm_change(req { current = { "x" }, scope = "ext" }).message)
    eq(4, #model.confirm_change(req { current = { "x" }, scope = "ft" }).message)
  end)
end)

describe("model.guess_note", function()
  local function ext_for(ft)
    return ft
  end
  it("names who settled the guess", function()
    local t = model.guess_note("shfmt", { guess = "sh", source = "dry-run", likely = {} }, ext_for)
    ok(t:find("A `shfmt` dry run fit this file best as a .sh file", 1, true))
    ok(t:find("Press Enter if this is correct", 1, true))
  end)
  it("lists likely ones first when there is no single answer", function()
    ok(model.guess_note("x", { likely = { "a" } }, ext_for):find("most likely ones are listed first", 1, true))
    ok(model.guess_note("x", { likely = {} }, ext_for):find("Choose the correct one below", 1, true))
  end)
end)
