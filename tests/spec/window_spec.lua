local window = require "formatter-picker.window"
local dryrun = require "formatter-picker.dryrun"
local fos = require "formatter-picker.fos"

local items = {
  { id = "stylua", label = "stylua", languages = { "lua" } },
  { id = "shfmt", label = "shfmt", languages = { "shell" } },
}
local installable = {
  { id = "selene", label = "selene", languages = { "lua" } },
  { id = "shellharden", label = "shellharden", languages = { "sh" } },
}

describe("window.rows", function()
  it("puts the filetype's formatters and 'No formatter' under Available, the rest under Not applicable", function()
    local rows, lookup = window.rows(items, installable, "lua", {}, "none")
    eq(
      { "none", "f:stylua" },
      vim.tbl_map(function(r)
        return r.id
      end, rows.available)
    )
    eq(
      { "f:shfmt" },
      vim.tbl_map(function(r)
        return r.id
      end, rows.other)
    )
    eq("shfmt", lookup["f:shfmt"].id)
  end)

  it("lists only installable formatters for the filetype, marked as not installed", function()
    local rows = window.rows(items, installable, "lua", {}, "none")
    eq(
      { "i:selene" },
      vim.tbl_map(function(r)
        return r.id
      end, rows.installable)
    )
    eq("info", rows.installable[1].level)
  end)

  it("marks the formatter in use in ok", function()
    local rows = window.rows(items, installable, "lua", { "stylua" }, "none")
    eq(true, rows.available[2].marked)
    eq("ok", rows.available[2].level)
    eq(nil, rows.available[1].marked)
  end)

  it("a buffer without a filetype has every installed formatter available and nothing installable", function()
    local rows = window.rows(items, installable, "", {}, "none")
    eq(3, #rows.available)
    eq(0, #rows.installable)
    eq(0, #rows.other)
  end)
end)

describe("window.spec", function()
  local function build(scope_row)
    local rows = window.rows(items, installable, "lua", {}, "none")
    return window.spec { id = "w", title = "Pick", rows = rows, scope_row = scope_row, scope_key = "s", fos_on = true }
  end

  it("has the scope row first, then the three sections, the last one folded", function()
    local spec = build { id = "scope", label = "This file only" }
    eq(
      { "scope", "available", "installable", "other" },
      vim.tbl_map(function(s)
        return s.id
      end, spec.sections)
    )
    eq(true, spec.sections[4].collapsed)
    eq("Not applicable", spec.sections[4].title)
  end)

  it("binds scope, install, clear and format-on-save, each in the legend", function()
    local spec = build { id = "scope", label = "x" }
    eq(
      { "scope", "install", "clear", "fos" },
      vim.tbl_map(function(k)
        return k.action
      end, spec.keys)
    )
    for _, k in ipairs(spec.keys) do
      ok(k.desc and k.desc ~= "", "key without a legend text: " .. k.key)
    end
    eq("use", spec.select_desc)
  end)

  it("an unnamed buffer has no scope row and no scope key", function()
    local spec = build(nil)
    eq("available", spec.sections[1].id)
    eq(
      { "install", "clear", "fos" },
      vim.tbl_map(function(k)
        return k.action
      end, spec.keys)
    )
  end)

  it("shows format-on-save off in the title", function()
    local rows = window.rows(items, installable, "lua", {}, "none")
    ok(window.spec({ id = "w", title = "Pick", rows = rows, fos_on = false }).title:find "format%-on%-save off")
  end)
end)

describe("window.spec free_keys", function()
  local rows = window.rows(items, installable, "lua", {}, "none")
  it("asks the core for Tab only when the scope key is Tab", function()
    local row = { id = "scope", label = "x" }
    eq({ "<Tab>" }, window.spec({ id = "w", title = "P", rows = rows, scope_row = row, scope_key = "<Tab>" }).free_keys)
    eq(nil, window.spec({ id = "w", title = "P", rows = rows, scope_row = row, scope_key = "s" }).free_keys)
  end)
end)

describe("window.scope_key", function()
  it("is Tab when the core accepts it, else s", function()
    eq(
      "<Tab>",
      window.scope_key(function()
        return true
      end)
    )
    eq(
      "s",
      window.scope_key(function(k)
        return k ~= "<Tab>"
      end)
    )
  end)
end)

describe("window.note_lines", function()
  it("explains the scope row and an installable row", function()
    ok(table.concat(window.note_lines("scope", { scope_hint = "/x" }), "\n"):find "/x")
    ok(table.concat(window.note_lines("i:selene", { installable = "selene" }), "\n"):find "Press i")
  end)
end)

describe("dryrun", function()
  it("diff is empty for equal lines and unified otherwise", function()
    eq("", dryrun.diff({ "a" }, { "a" }, "x"))
    local d = dryrun.diff({ "a", "b" }, { "a", "c" }, "x.lua")
    ok(d:find("-b", 1, true) and d:find("+c", 1, true))
    ok(d:find("+++ x.lua (formatted)", 1, true))
  end)

  it("result: error, already formatted, or a diff", function()
    eq({ error = "boom" }, dryrun.result({ message = "boom" }, { "a" }, nil))
    eq({ message = "Already formatted: no changes" }, dryrun.result(nil, { "a" }, { "a" }))
    ok(dryrun.result(nil, { "a" }, { "b" }).diff)
  end)

  it("run asks conform to format a copy of the lines and leaves the buffer alone", function()
    local conform = require "conform"
    local real = conform.format_lines
    local seen
    conform.format_lines = function(names, lines, opts, cb)
      seen = { names = names, lines = lines, async = opts.async }
      cb(nil, { "formatted" })
    end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "ugly" })
    local got
    dryrun.run(buf, "stylua", function(r)
      got = r
    end)
    vim.wait(500, function()
      return got ~= nil
    end)
    conform.format_lines = real
    eq({ "stylua" }, seen.names)
    eq({ "ugly" }, seen.lines)
    eq(true, seen.async)
    ok(got.diff and got.diff:find("+formatted", 1, true))
    eq({ "ugly" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("run reports a conform error as an error line", function()
    local conform = require "conform"
    local real = conform.format_lines
    conform.format_lines = function(_, _, _, cb)
      cb({ message = "exit 1" }, nil)
    end
    local buf = vim.api.nvim_create_buf(false, true)
    local got
    dryrun.run(buf, "stylua", function(r)
      got = r
    end)
    vim.wait(500, function()
      return got ~= nil
    end)
    conform.format_lines = real
    eq({ error = "exit 1" }, got)
  end)
end)

describe("fos", function()
  it("switches conform's BufWritePre autocmd off and back on", function()
    local group = vim.api.nvim_create_augroup("Conform", { clear = true })
    vim.api.nvim_create_autocmd("BufWritePre", { group = group, pattern = "*", callback = function() end })
    eq(true, fos.get())
    eq(false, fos.toggle())
    eq(false, fos.get())
    eq(true, fos.toggle())
    eq(true, fos.get())
    vim.api.nvim_create_augroup("Conform", { clear = true })
  end)

  it("has nothing to switch on when conform never registered format-on-save", function()
    vim.api.nvim_create_augroup("Conform", { clear = true })
    eq(false, fos.get())
    eq(false, fos.toggle())
  end)
end)
