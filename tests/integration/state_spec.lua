-- Writes the choices file, a folder's .nvim.lua and the :trust list. Everything lands in a
-- throwaway tree: XDG_* point into a temp dir (Makefile), `choices_file` into another.
for _, dir in ipairs { vim.fn.stdpath "data", vim.fn.stdpath "state" } do
  assert(not vim.startswith(dir, vim.fn.expand "~/.local/"), "refusing to run against real data: " .. dir)
end

local config = require "formatter-picker.config"
local state = require "formatter-picker.state"
local scope = require "formatter-picker.scope"

local function fixture()
  local root = tmpdir()
  vim.fn.mkdir(root .. "/repo/.git", "p")
  vim.fn.mkdir(root .. "/repo/src", "p")
  local choices = root .. "/choices.lua"
  config.resolve { choices_file = choices }
  return root, choices
end

local function open(path, ft)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].filetype = ft or ""
  return buf
end

local function read(path)
  local f = io.open(path, "rb")
  local s = f and f:read "*a"
  if f then
    f:close()
  end
  return s
end

describe("global choices file", function()
  it("is created on the first save, with its folder, and read back", function()
    local root = tmpdir()
    config.resolve { choices_file = root .. "/deep/er/choices.lua" }
    local buf = open(root .. "/Makefile", "make")
    ok(state.set(buf, scope.NAME, { formatter = "cmake_format" }))
    ok(vim.uv.fs_stat(root .. "/deep/er/choices.lua"))
    eq({ formatter = "cmake_format" }, state.globals().names.Makefile)
    eq("cmake_format", (scope.first(state.saved_by_scope(buf, "formatter"))))
  end)

  it("keeps hand edits to other keys and writes sorted Lua", function()
    local _, choices = fixture()
    local f = io.open(choices, "w")
    f:write 'return { fts = { sh = { formatter = "shfmt" } }, never_ask = true }\n'
    f:close()
    local buf = open(vim.fs.dirname(choices) .. "/x.rml", "")
    ok(state.set(buf, scope.NAME, { formatter = "prettierd", filetype = "html" }))
    local g = state.globals()
    eq("shfmt", g.fts.sh.formatter)
    eq(true, g.never_ask)
    eq("html", g.names["x.rml"].filetype)
    ok(read(choices):find "^%-%- Formatter and filetype choices", "header comment")
  end)

  it("never_ask round-trips and false removes the key", function()
    local _, choices = fixture()
    ok(state.set_never_ask(true))
    eq(true, state.never_ask())
    ok(state.set_never_ask(false))
    eq(false, state.never_ask())
    ok(not read(choices):find("never_ask", 1, true))
  end)

  it("register_filetypes feeds saved names, extensions and the no-extension rule to filetype detection", function()
    local root, _ = fixture()
    local buf = open(root .. "/repo/src/a.rml", "")
    state.set(buf, scope.NAME, { filetype = "html", formatter = "prettierd" })
    local g = vim.deepcopy(state.globals())
    g.exts = { zzq = { filetype = "jsonc" } }
    g.noext = { filetype = "sh", formatter = "shfmt" }
    -- write through the public path: an ext choice at the global level is the old layout
    local f = io.open(config.get().choices_file, "w")
    f:write("return " .. require("formatter-picker.serialize").serialize(g) .. "\n")
    f:close()
    state.register_filetypes()
    eq("html", vim.filetype.match { filename = root .. "/repo/src/a.rml" })
    eq("jsonc", vim.filetype.match { filename = root .. "/repo/x.zzq" })
    eq("sh", vim.filetype.match { filename = root .. "/repo/somerc" })
  end)
end)

describe("folder .nvim.lua", function()
  it("this-file choices go next to the file, in a block, and the file is trusted", function()
    local root = fixture()
    local file = root .. "/repo/src/a.lua"
    local buf = open(file, "lua")
    ok(state.set(buf, scope.FILE, { formatter = "stylua", filetype = "lua" }))
    local text = read(root .. "/repo/src/.nvim.lua")
    ok(text:find(">>> formatter-picker", 1, true))
    ok(text:find('require("formatter-picker.state").add_folder', 1, true))
    eq("stylua", state.folder(root .. "/repo/src").files["a.lua"].formatter)
    local trust = read(vim.fn.stdpath "state" .. "/trust") or ""
    ok(trust:find(vim.uv.fs_realpath(root .. "/repo/src/.nvim.lua"), 1, true), "written file is on the :trust list")
  end)

  it("*.ext choices go to the git root, no-extension ones to the folder", function()
    local root = fixture()
    local buf = open(root .. "/repo/src/b.scene", "")
    ok(state.set(buf, scope.EXT, { formatter = "prettierd", filetype = "jsonc" }))
    eq("prettierd", state.folder(root .. "/repo").exts.scene.formatter)
    eq("jsonc", state.choices(buf).ext.filetype)
    local rc = open(root .. "/repo/src/rc", "")
    ok(state.set(rc, scope.NOEXT_DIR, { formatter = "shfmt" }))
    eq("shfmt", state.folder(root .. "/repo/src").noext.formatter)
    eq("shfmt", state.saved_by_scope(rc, "formatter").noext_dir)
  end)

  it("an ext choice higher up the tree covers a deeper file", function()
    local root = fixture()
    local a = open(root .. "/repo/src/a.scene", "")
    state.set(a, scope.EXT, { formatter = "prettierd" })
    vim.fn.mkdir(root .. "/repo/src/deeper", "p")
    local b = open(root .. "/repo/src/deeper/b.scene", "")
    eq("prettierd", (scope.first(state.saved_by_scope(b, "formatter"))))
  end)

  it("keeps the user's own text in an existing .nvim.lua and asks for :trust when it was not trusted", function()
    local root = fixture()
    local f = io.open(root .. "/repo/src/.nvim.lua", "w")
    f:write "vim.o.tabstop = 8\n"
    f:close()
    local messages = {}
    local notify = vim.notify
    vim.notify = function(msg, level)
      messages[#messages + 1] = { msg, level }
    end
    local buf = open(root .. "/repo/src/c.lua", "lua")
    local saved = state.set(buf, scope.FILE, { formatter = "stylua" })
    vim.notify = notify
    ok(saved)
    local text = read(root .. "/repo/src/.nvim.lua")
    ok(vim.startswith(text, "vim.o.tabstop = 8\n"))
    ok(text:find(">>> formatter-picker", 1, true))
    ok(messages[1][1]:find("not trusted before", 1, true), vim.inspect(messages))
    eq(vim.log.levels.WARN, messages[1][2])
  end)

  it("does not read a block from a file that is not trusted", function()
    local root = fixture()
    local exrc = require "formatter-picker.exrc"
    local f = io.open(root .. "/repo/src/.nvim.lua", "w")
    f:write(exrc.render { files = { ["d.lua"] = { formatter = "evil" } } })
    f:close()
    local notify = vim.notify
    vim.notify = function() end
    eq(nil, state.folder(root .. "/repo/src"))
    vim.notify = notify
  end)

  it("forget removes this file's choices and deletes a .nvim.lua that is left empty", function()
    local root = fixture()
    local buf = open(root .. "/repo/src/e.lua", "lua")
    state.set(buf, scope.FILE, { formatter = "stylua" })
    state.set(buf, scope.FT, { formatter = "x" })
    ok(state.forget(buf))
    eq(nil, vim.uv.fs_stat(root .. "/repo/src/.nvim.lua"))
    eq(nil, state.globals().fts.lua)
    eq(nil, scope.first(state.saved_by_scope(buf, "formatter")))
  end)

  it("forget leaves other files' choices alone", function()
    local root = fixture()
    local a = open(root .. "/repo/src/a.lua", "lua")
    local b = open(root .. "/repo/src/b.lua", "lua")
    state.set(a, scope.FILE, { formatter = "one" })
    state.set(b, scope.FILE, { formatter = "two" })
    state.forget(a)
    eq("two", (scope.first(state.saved_by_scope(b, "formatter"))))
  end)
end)

describe("migrate state.json", function()
  it("moves the old file into the choices file and .nvim.lua blocks, then renames it", function()
    local root = fixture()
    local old = state.OLD_STATE
    vim.fn.mkdir(vim.fs.dirname(old), "p")
    local f = io.open(old, "w")
    f:write(vim.json.encode {
      never_ask = true,
      names = { Makefile = "cmake_format" },
      files = { [root .. "/repo/src/m.lua"] = "stylua" },
      highlight = { exts = { rml = "html" } },
    })
    f:close()
    local written = state.migrate()
    ok(written and #written == 2, vim.inspect(written))
    eq(true, state.never_ask())
    eq("cmake_format", state.globals().names.Makefile.formatter)
    eq("html", state.globals().exts.rml.filetype)
    eq("stylua", state.folder(root .. "/repo/src").files["m.lua"].formatter)
    eq(nil, vim.uv.fs_stat(old))
    ok(vim.uv.fs_stat(old .. ".migrated"))
    eq(nil, state.migrate())
  end)
end)
