-- Drives the one-window picker with a fake opentui core (features on, Tab refused), a fake Mason
-- registry and conform.format stubbed: nothing is drawn, nothing real is written.
for _, dir in ipairs { vim.fn.stdpath "data", vim.fn.stdpath "state" } do
  assert(not vim.startswith(dir, vim.fn.expand "~/.local/"), "refusing to run against real data: " .. dir)
end

local config = require "formatter-picker.config"
local state = require "formatter-picker.state"
local ui = require "formatter-picker.ui"
local picker = require "formatter-picker.picker"
local scope = require "formatter-picker.scope"
local conform = require "conform"

local function pkg(name, langs, installed)
  return {
    name = name,
    spec = { categories = { "Formatter" }, bin = { [name] = "x" }, languages = langs },
    is_installed = function()
      return installed
    end,
  }
end
local all = { pkg("stylua", { "Lua" }, true), pkg("shfmt", { "Shell" }, true), pkg("selene", { "Lua" }, false) }
local installs = {}
local fake_registry = {
  get_installed_packages = function()
    return vim.tbl_filter(function(p)
      return p.is_installed()
    end, all)
  end,
  get_all_packages = function()
    return all
  end,
  get_package = function(name)
    return {
      install = function()
        installs[#installs + 1] = name
        return {
          once = function(_, _, fn)
            fn()
          end,
        }
      end,
    }
  end,
}
conform.setup {
  formatters_by_ft = { lua = { "stylua", "selene" }, sh = { "shfmt" } },
  formatters = { selene = { command = "selene" } },
}

local windows, confirms, formatted, saw

local function fake_core()
  windows, confirms, formatted, saw = {}, {}, {}, {}
  local function handle()
    local h = { closed = {}, rows = {}, updates = {} }
    function h:close(r)
      self.closed[#self.closed + 1] = r
    end
    function h:set_rows(id, rows)
      self.rows[id] = rows
    end
    function h:update(p)
      self.updates[#self.updates + 1] = p
    end
    return h
  end
  package.loaded["opentui.ui"] = {
    features = { preview_pane = true, confirm = true, search = true },
    list = function(spec)
      local h = handle()
      if spec.id == "formatter-picker.window" then
        windows[#windows + 1] = { spec = spec, handle = h }
      else
        -- the highlight question: keep the current filetype
        saw[#saw + 1] = spec.title
        for _, s in ipairs(spec.sections) do
          for _, r in ipairs(s.rows) do
            if r.label:find "^Keep" then
              spec.on_select(r)
            end
          end
        end
      end
      return h
    end,
    confirm = function(spec)
      confirms[#confirms + 1] = spec
      return handle()
    end,
  }
  package.loaded["opentui.spec"] = {
    normalize = function(spec)
      for _, k in ipairs(spec.keys or {}) do
        if k.key == "<Tab>" then
          error "reserved"
        end
      end
      return spec
    end,
  }
  package.loaded["mason-registry"] = fake_registry
  ui.reset_probe()
  conform.format = function(o)
    formatted[#formatted + 1] = o
  end
end

local real_format, real_toast, real_say = conform.format, ui.toast, ui.say
local function restore()
  package.loaded["opentui.ui"], package.loaded["opentui.spec"] = nil, nil
  conform.format, ui.toast, ui.say = real_format, real_toast, real_say
  ui.reset_probe()
end

local function fixture(name, ft)
  local root = tmpdir()
  vim.fn.mkdir(root .. "/repo/.git", "p")
  config.resolve { choices_file = root .. "/choices.lua", notify = false }
  local path = root .. "/repo/" .. name
  vim.fn.writefile({ "" }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].filetype = ft
  return buf, root
end

local function key(w, action)
  for _, k in ipairs(w.spec.keys) do
    if k.action == action then
      return k
    end
  end
end
local function row_id(w, section, label)
  for _, s in ipairs(w.spec.sections) do
    if s.id == section then
      for _, r in ipairs(s.rows) do
        if r.label == label then
          return r
        end
      end
    end
  end
end
local function act(w, action, row)
  w.spec.on_action(action, { row = row })
end

describe("one-window picker", function()
  it("opens one window: scope row, Available / Installable / Not applicable, preview pane, s for scope", function()
    fake_core()
    ui.toast = function() end
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    local w = windows[1]
    restore()
    eq(1, #windows)
    eq(
      { "scope", "available", "installable", "other" },
      vim.tbl_map(function(s)
        return s.id
      end, w.spec.sections)
    )
    ok(row_id(w, "available", "stylua").marked, "the formatter in use is marked")
    ok(row_id(w, "installable", "selene"))
    ok(row_id(w, "other", "shfmt"))
    eq("s", key(w, "scope").key)
    eq("right", w.spec.preview.position)
  end)

  it("s cycles the scope row through file, name, extension, filetype", function()
    fake_core()
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    local w = windows[1]
    local seen = {}
    for _ = 1, 4 do
      act(w, "scope")
      seen[#seen + 1] = w.handle.rows.scope[1].label
    end
    restore()
    ok(seen[1]:find "named", seen[1])
    ok(seen[2]:find "%*%.lua", seen[2])
    ok(seen[3]:find "`lua`", seen[3])
    ok(seen[4]:find "This file only", seen[4])
  end)

  it("Enter on a formatter saves at the scope picked in the window, then formats", function()
    fake_core()
    ui.toast = function() end
    local buf, root = fixture("a.lua", "lua")
    picker.pick(buf)
    local w = windows[1]
    act(w, "scope") -- name
    w.spec.on_select(row_id(w, "other", "shfmt"))
    -- stylua is detected for lua files: changing it asks first, in the core's confirm
    eq(1, #confirms)
    confirms[1].on_choice "y"
    restore()
    eq({ "close" }, { w.handle.closed[1] == "select" and "close" })
    eq("shfmt", state.globals().names["a.lua"].formatter)
    eq(nil, state.folder(root .. "/repo") and state.folder(root .. "/repo").files)
    eq({ "shfmt" }, formatted[1].formatters)
    eq({ "Highlight as..." }, saw)
  end)

  it("answering no in the confirm saves nothing", function()
    fake_core()
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    local w = windows[1]
    w.spec.on_select(row_id(w, "other", "shfmt"))
    confirms[1].on_choice "n"
    restore()
    eq(nil, scope.first(state.saved_by_scope(buf, "formatter")))
    eq(0, #formatted)
  end)

  it("x clears the choice at the scope shown, after a danger confirm, and reopens", function()
    fake_core()
    ui.toast = function() end
    local buf = fixture("a.lua", "lua")
    state.set(buf, scope.FILE, { formatter = "shfmt" })
    state.set(buf, scope.NAME, { formatter = "stylua" })
    picker.pick(buf)
    local w = windows[1]
    act(w, "clear")
    eq("danger", confirms[1].level)
    confirms[1].on_choice "y"
    restore()
    eq(nil, state.saved_by_scope(buf, "formatter")[scope.FILE])
    eq("stylua", state.saved_by_scope(buf, "formatter")[scope.NAME])
    eq(2, #windows)
  end)

  it("x with nothing saved at the scope changes nothing and reopens", function()
    fake_core()
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    act(windows[1], "clear")
    restore()
    eq(0, #confirms)
    eq(2, #windows)
  end)

  it("i installs the formatter under the cursor through Mason and reopens; nothing on an installed row", function()
    fake_core()
    installs = {}
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    local w = windows[1]
    act(w, "install", row_id(w, "available", "stylua"))
    eq({}, installs)
    act(w, "install", row_id(w, "installable", "selene"))
    vim.wait(200, function()
      return #windows == 2
    end)
    restore()
    eq({ "selene" }, installs)
    eq(2, #windows)
  end)

  it("the preview pane shows the dry-run diff, 'No changes', and an error line", function()
    fake_core()
    local buf = fixture("a.lua", "lua")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x=1" })
    picker.pick(buf)
    local w = windows[1]
    local real = conform.format_lines
    local function ask(fn, id)
      conform.format_lines = fn
      require("formatter-picker.dryrun").clear() -- same text and formatter: each stub must run, not the cache
      local out
      w.spec.preview.on_preview({ id = id }, function(a, b)
        out = { a, b }
      end)
      vim.wait(500, function()
        return out ~= nil
      end)
      return out
    end
    local diff = ask(function(_, _, _, cb)
      cb(nil, { "x = 1" })
    end, "f:stylua")
    local same = ask(function(_, lines, _, cb)
      cb(nil, lines)
    end, "f:stylua")
    local bad = ask(function(_, _, _, cb)
      cb({ message = "stylua: parse error" }, nil)
    end, "f:stylua")
    local note = ask(real, "none")
    conform.format_lines = real
    restore()
    ok(diff[1].diff:find("+x = 1", 1, true))
    eq({ { "Already formatted: no changes" } }, { same[1] })
    eq({ nil, "stylua: parse error" }, bad)
    ok(note[1][1]:find "No formatter")
  end)

  it("f switches format-on-save off and shows it in the title", function()
    fake_core()
    local group = vim.api.nvim_create_augroup("Conform", { clear = true })
    vim.api.nvim_create_autocmd("BufWritePre", { group = group, pattern = "*", callback = function() end })
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    local w = windows[1]
    act(w, "fos")
    restore()
    ok(w.handle.updates[1].title:find "format%-on%-save off")
    eq(false, require("formatter-picker.fos").get())
    require("formatter-picker.fos").toggle()
    vim.api.nvim_create_augroup("Conform", { clear = true })
  end)

  it("an unnamed buffer: no scope row, picking formats at once and saves nothing", function()
    fake_core()
    vim.cmd.enew()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = "lua"
    picker.pick(buf)
    local w = windows[1]
    eq("available", w.spec.sections[1].id)
    w.spec.on_select(row_id(w, "available", "stylua"))
    restore()
    eq({ "stylua" }, formatted[1].formatters)
  end)

  it("the format-on-save prompt is a core confirm; a never-asks again, y opens the window", function()
    fake_core()
    local buf = fixture("a.lua", "lua")
    picker.prompt(buf)
    vim.wait(200, function()
      return #confirms == 1
    end)
    eq("No formatter", confirms[1].title)
    eq("warn", confirms[1].level)
    local keys = vim.tbl_map(function(c)
      return c.key
    end, confirms[1].choices)
    eq({ "y", "n", "a" }, keys)
    confirms[1].on_choice "y"
    eq(1, #windows)
    local buf2 = fixture("b.lua", "lua")
    picker.prompt(buf2)
    vim.wait(200, function()
      return #confirms == 2
    end)
    confirms[2].on_choice "a"
    restore()
    eq(true, state.never_ask())
  end)

  it("without the core's preview pane the chained menus open instead", function()
    fake_core()
    package.loaded["opentui.ui"].features = {}
    local buf = fixture("a.lua", "lua")
    picker.pick(buf)
    restore()
    eq(0, #windows)
    eq({ "Pick a formatter" }, saw)
  end)
end)
