-- Drives the whole pick flow (formatter list -> scope -> highlight -> confirm -> save) with the
-- windows replaced by a recorder, a fake Mason registry and conform.format stubbed, so nothing
-- is drawn and nothing runs a real formatter. Saves land in a throwaway tree.
for _, dir in ipairs { vim.fn.stdpath "data", vim.fn.stdpath "state" } do
  assert(not vim.startswith(dir, vim.fn.expand "~/.local/"), "refusing to run against real data: " .. dir)
end

local config = require "formatter-picker.config"
local state = require "formatter-picker.state"
local ui = require "formatter-picker.ui"
local picker = require "formatter-picker.picker"
local conform = require "conform"

package.loaded["mason-registry"] = {
  get_installed_packages = function()
    return {
      { name = "stylua", spec = { categories = { "Formatter" }, bin = { stylua = "x" }, languages = { "Lua" } } },
      {
        name = "shfmt",
        spec = { categories = { "Formatter" }, bin = { shfmt = "x" }, languages = { "Shell", "Bash" } },
      },
      {
        name = "prettierd",
        spec = { categories = { "Formatter" }, bin = { prettierd = "x" }, languages = { "JavaScript" } },
      },
    }
  end,
}
conform.setup { formatters_by_ft = { lua = { "stylua" }, sh = { "shfmt" }, css = { "prettierd" } } }

local seen -- everything the flow showed, in order
local formatted
local real = { list = ui.list, confirm = ui.confirm, notice = ui.notice, toast = ui.toast, format = conform.format }

local function install(answers)
  seen, formatted = {}, {}
  ui.list = function(spec)
    seen[#seen + 1] = { kind = "list", spec = spec }
    local close = function() end
    local answer = table.remove(answers, 1)
    if answer then
      if type(answer) == "string" then
        for _, g in ipairs(spec.groups) do
          for _, item in ipairs(g.items) do
            if item.id == answer or (answer == "keep" and item.id == false) then
              return spec.on_select(item, close)
            end
          end
        end
        error(("no row %q in %s"):format(answer, spec.title))
      end
      return answer(spec, close)
    end
  end
  ui.confirm = function(opts)
    seen[#seen + 1] = { kind = "confirm", spec = opts }
    local answer = table.remove(answers, 1)
    if answer == "yes" then
      opts.on_yes()
    elseif answer == "no" and opts.on_no then
      opts.on_no()
    end
  end
  ui.notice = function(text, title)
    seen[#seen + 1] = { kind = "notice", text = text, title = title }
  end
  ui.toast = function(lines)
    seen[#seen + 1] = { kind = "toast", lines = lines }
  end
  conform.format = function(opts)
    formatted[#formatted + 1] = opts
    return true
  end
end

local function restore()
  ui.list, ui.confirm, ui.notice, ui.toast, conform.format =
    real.list, real.confirm, real.notice, real.toast, real.format
end

local function fixture(name, ft, text)
  local root = tmpdir()
  vim.fn.mkdir(root .. "/repo/.git", "p")
  config.resolve { choices_file = root .. "/choices.lua", notify = false }
  local path = root .. "/repo/" .. name
  vim.fn.writefile(text or { "" }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].filetype = ft
  return buf, root
end

local function titles()
  return vim.tbl_map(function(s)
    return s.kind == "list" and s.spec.title or s.kind
  end, seen)
end

--- An answer that presses one of the list's extra keys (Backspace, c, <C-q>).
local function press(lhs)
  return function(spec, close)
    for _, k in ipairs(spec.keys or {}) do
      if k.key == lhs then
        return k.fn(nil, close)
      end
    end
    error(("no key %q in %s (have: %s)"):format(
      lhs,
      spec.title,
      vim.inspect(vim.tbl_map(function(k)
        return k.key
      end, spec.keys or {}))
    ))
  end
end

local function stop(spec)
  if spec.on_dismiss then
    spec.on_dismiss()
  end
end

local function saved_formatter(buf)
  return (require("formatter-picker.scope").first(state.saved_by_scope(buf, "formatter")))
end

describe("pick flow", function()
  it("formatter -> scope -> highlight -> confirm -> saved at the chosen scope, then formatted and toasted", function()
    local buf, root = fixture("a.lua", "lua")
    install { "shfmt", "file", "keep", "yes" }
    picker.pick(buf)
    restore()
    eq({ "Pick a formatter", "Use `shfmt` for...", "Highlight as...", "confirm", "toast" }, titles())
    eq("shfmt", state.folder(root .. "/repo").files["a.lua"].formatter)
    eq("shfmt", saved_formatter(buf))
    eq({ "shfmt" }, formatted[1].formatters)
    ok(seen[5].lines[2]:find("Detected filetype incorrect", 1, true))
  end)

  it("the confirm names the old formatter and the new one", function()
    local buf = fixture("a.lua", "lua")
    install { "shfmt", "file", "keep", "no" }
    picker.pick(buf)
    restore()
    local c = seen[4].spec
    eq("Change formatter?", c.title)
    ok(c.message[1].text:find("already using `stylua` for `lua`", 1, true), vim.inspect(c.message))
    eq("No, keep `stylua`", c.no)
    eq("Yes, use `shfmt`", c.yes)
  end)

  it("answering No saves nothing and formats nothing", function()
    local buf = fixture("a.lua", "lua")
    install { "shfmt", "file", "keep", "no" }
    picker.pick(buf)
    restore()
    eq(nil, saved_formatter(buf))
    eq(0, #formatted)
  end)

  it("a pick that changes nothing is refused with a notice and nothing is saved", function()
    local buf = fixture("a.lua", "lua")
    install { "stylua", "file", "keep" }
    picker.pick(buf)
    restore()
    eq("notice", seen[4].kind)
    eq(" Already set ", seen[4].title)
    ok(seen[4].text:find("Nothing to change", 1, true))
    eq(nil, saved_formatter(buf))
  end)

  it("the formatter list marks the one in use and opens with the 'No formatter' group first", function()
    local buf = fixture("a.lua", "lua")
    install { stop }
    picker.pick(buf)
    restore()
    local groups = seen[1].spec.groups
    eq("Don't format", groups[1].title)
    eq("Matches filetype `lua`", groups[2].title)
    eq(
      { "stylua" },
      vim.tbl_map(function(i)
        return i.id
      end, groups[2].items)
    )
    eq(true, groups[2].items[1].mark)
    ok(seen[1].spec.header[1].text:find("already formats with `stylua`", 1, true), vim.inspect(seen[1].spec.header))
  end)

  it("Backspace in the scope menu goes back to the formatter list; q aborts with nothing saved", function()
    local buf = fixture("a.lua", "lua")
    install { "shfmt", press "<BS>", stop }
    picker.pick(buf)
    restore()
    eq({ "Pick a formatter", "Use `shfmt` for...", "Pick a formatter" }, titles())
    eq(nil, saved_formatter(buf))
  end)

  it("a file whose extension Neovim does not know: pick prettierd for the extension and a filetype", function()
    local buf, root = fixture("demo.scene", "", { '{ "a": 1 }' })
    install { "prettierd", "ext", "jsonc" }
    picker.pick(buf)
    restore()
    -- nothing formats it yet and it has no filetype: no confirm, saved straight away
    eq({ "Pick a formatter", "Use `prettierd` for...", "Highlight as...", "toast" }, titles())
    local rules = state.folder(root .. "/repo")
    eq({ formatter = "prettierd", filetype = "jsonc" }, rules.exts.scene)
    eq("jsonc", vim.bo[buf].filetype)
    eq({ "prettierd" }, formatted[1].formatters)
    eq("prettierd", saved_formatter(buf))
    eq({ "--parser=jsonc" }, picker.prettier_args(buf))
  end)

  it("'No formatter' skips the highlight question and is what override() then returns", function()
    local buf = fixture("a.lua", "lua")
    install { "none", "file", "yes" }
    picker.pick(buf)
    restore()
    eq({ "Pick a formatter", "Don't format...", "confirm", "toast" }, titles())
    eq({ "none", "file" }, { picker.override(buf) })
    eq(0, #formatted)
  end)

  it("a saved choice shows 'c: clear saved choice'; clearing asks first and reopens the list", function()
    local buf = fixture("a.lua", "lua")
    install { "shfmt", "file", "keep", "yes" }
    picker.pick(buf)
    install { press "c", "yes", stop }
    picker.pick(buf)
    restore()
    eq({ "Pick a formatter", "confirm", "Pick a formatter" }, titles())
    eq("Clear saved choice?", seen[2].spec.title)
    ok(seen[2].spec.danger)
    eq(nil, saved_formatter(buf))
  end)

  it("no 'c' key before anything is saved", function()
    local buf = fixture("a.lua", "lua")
    install { stop }
    picker.pick(buf)
    restore()
    eq(nil, seen[1].spec.keys)
  end)

  it("an unnamed buffer: the formatter runs, nothing is asked or saved", function()
    fixture("a.lua", "lua")
    vim.cmd.enew()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = "lua"
    install { "stylua" }
    picker.pick(buf)
    restore()
    eq({ "Pick a formatter" }, titles())
    eq({ "stylua" }, formatted[1].formatters)
  end)

  it("warns when Mason has no formatter conform can use", function()
    local buf = fixture("a.lua", "lua")
    local keep = package.loaded["mason-registry"]
    package.loaded["mason-registry"] = {
      get_installed_packages = function()
        return {}
      end,
    }
    install {}
    local messages = {}
    local notify = vim.notify
    vim.notify = function(msg)
      messages[#messages + 1] = msg
    end
    picker.pick(buf)
    vim.notify = notify
    package.loaded["mason-registry"] = keep
    restore()
    eq(0, #seen)
    ok(messages[1]:find("no Mason-installed formatters", 1, true))
  end)
end)

describe("format-on-save prompt", function()
  local function flush()
    vim.wait(50, function()
      return false
    end)
  end

  it("asks once per buffer, and the Yes row opens the formatter list", function()
    local buf = fixture("a.lua", "lua")
    install { "yes", stop }
    picker.prompt(buf)
    picker.prompt(buf)
    flush()
    restore()
    eq({ "No formatter", "Pick a formatter" }, titles())
    eq("warn", seen[1].spec.header[1].level)
    ok(seen[1].spec.header[1].text:find("No formatter for filetype `lua`", 1, true))
  end)

  it("a buffer without a filetype says it could not determine one", function()
    local buf = fixture("rc", "")
    install {}
    picker.prompt(buf)
    flush()
    restore()
    ok(seen[1].spec.header[1].text:find("Could not determine the filetype", 1, true))
  end)

  it("<C-q> never asks again, :FormatterPicker ask turns it back on", function()
    local buf = fixture("a.lua", "lua")
    install { press "<C-q>" }
    picker.prompt(buf)
    flush()
    eq(true, picker.never_ask())
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(other, vim.fs.dirname(vim.api.nvim_buf_get_name(buf)) .. "/b.lua")
    vim.bo[other].filetype = "lua"
    install {}
    picker.prompt(other)
    flush()
    eq(0, #seen)
    picker.ask_again()
    eq(false, picker.never_ask())
    picker.prompt(other)
    flush()
    restore()
    eq(1, #seen)
  end)
end)

describe("picker.picker_keys", function()
  it("finds the keys mapped to :FormatterPicker and to its Lua entry point", function()
    vim.g.mapleader = " "
    vim.keymap.set("n", "<leader>zp", "<cmd>FormatterPicker<cr>")
    vim.keymap.set("n", "<leader>zq", function()
      require("formatter-picker").pick()
    end)
    local keys = picker.picker_keys()
    ok(vim.tbl_contains(keys, "<leader>zp"), vim.inspect(keys))
    ok(vim.tbl_contains(keys, "<leader>zq"), vim.inspect(keys))
    vim.keymap.del("n", "<leader>zp")
    vim.keymap.del("n", "<leader>zq")
  end)
end)
