local config = require "formatter-picker.config"
local ui = require "formatter-picker.ui"

local function spec()
  return {
    title = "Pick a formatter",
    header = { { text = "careful", level = "warn" }, "plain" },
    groups = {
      { title = "Don't format", hide_count = true, items = { { id = "none", label = "No formatter", hint = "skip" } } },
      {
        title = "Installed",
        items = { { id = "stylua", label = "stylua", mark = true, level = "ok" }, { id = false, label = "Keep" } },
      },
    },
    keys = { { key = "c", desc = "clear", fn = function() end } },
    footer = { "saved in x" },
    on_select = function() end,
  }
end

local function with_fake_opentui(fn)
  local lists = {}
  package.loaded["opentui.ui"] = {
    list = function(s)
      local h = { closed = {} }
      function h:close(reason)
        table.insert(self.closed, reason)
      end
      lists[#lists + 1] = { spec = s, handle = h }
      return h
    end,
  }
  local ok_, err = pcall(fn, lists)
  package.loaded["opentui.ui"] = nil
  if not ok_ then
    error(err, 0)
  end
end

describe("ui.to_opentui", function()
  it("gives every row a unique string id and maps it back to the caller's item", function()
    local out, lookup = ui.to_opentui(spec(), "formatter-picker.formatters")
    eq({ "r1", "r2", "r3" }, { out.sections[1].rows[1].id, out.sections[2].rows[1].id, out.sections[2].rows[2].id })
    eq("stylua", lookup.r2.id)
    eq(false, lookup.r3.id)
  end)

  it("keeps marks, levels, hints and the hidden count", function()
    local out = ui.to_opentui(spec(), "x")
    eq(true, out.sections[2].rows[1].marked)
    eq("ok", out.sections[2].rows[1].level)
    eq("skip", out.sections[1].rows[1].hint)
    eq(true, out.sections[1].hide_count)
  end)

  it("turns the header and the footer into the intro, as plain lines", function()
    local out = ui.to_opentui(spec(), "x")
    eq({ "careful", "plain", "", "saved in x" }, out.intro)
  end)

  it("names each key's action instead of passing its function", function()
    local out, _, actions = ui.to_opentui(spec(), "x")
    eq({ { key = "c", desc = "clear", action = "key1" } }, out.keys)
    eq("function", type(actions.key1.fn))
  end)

  it("only uses fields opentui's ui.list accepts", function()
    local out = ui.to_opentui(spec(), "x")
    for k in pairs(out) do
      ok(vim.tbl_contains({ "id", "title", "intro", "sections", "keys" }, k), "unexpected spec field " .. k)
    end
  end)
end)

describe("ui.renderer / ui.list", function()
  it("uses popup.nvim when opentui.nvim is not installed", function()
    config.resolve {}
    eq("popup", ui.renderer())
  end)

  it("uses opentui's ui.list when it is installed, unless ui = popup", function()
    with_fake_opentui(function()
      config.resolve {}
      eq("opentui", ui.renderer())
      config.resolve { ui = "popup" }
      eq("popup", ui.renderer())
    end)
    config.resolve {}
  end)

  it("on_select hands the item and a close() that closes the handle", function()
    with_fake_opentui(function(lists)
      config.resolve {}
      local picked, closer
      local s = spec()
      s.on_select = function(item, close)
        picked, closer = item, close
      end
      local h = ui.list(s)
      lists[1].spec.on_select { id = "r2" }
      eq("stylua", picked.id)
      closer()
      eq({ "select" }, h.closed)
    end)
  end)

  it("a key's action runs its fn with the row under the cursor", function()
    with_fake_opentui(function(lists)
      config.resolve {}
      local s = spec()
      local seen
      s.keys[1].fn = function(item)
        seen = item
      end
      ui.list(s)
      lists[1].spec.on_action("key1", { row = { id = "r1" } })
      eq("none", seen.id)
    end)
  end)

  it("q (reason quit) runs on_dismiss; a selection does not", function()
    with_fake_opentui(function(lists)
      config.resolve {}
      local dismissed = 0
      local s = spec()
      s.on_dismiss = function()
        dismissed = dismissed + 1
      end
      ui.list(s)
      lists[1].spec.on_close "select"
      eq(0, dismissed)
      lists[1].spec.on_close "quit"
      eq(1, dismissed)
    end)
  end)

  it("each menu gets its own window id", function()
    with_fake_opentui(function(lists)
      config.resolve {}
      local a = spec()
      a.id = "scope"
      ui.list(a)
      eq("formatter-picker.scope", lists[1].spec.id)
    end)
  end)
end)

describe("ui.message_lines", function()
  local hl = { warn = "PopupWarn", hint = "PopupHint" }
  it("wraps, colours by level, and keeps blank lines", function()
    local lines = ui.message_lines({ { text = "careful", level = "warn" }, "", "plain" }, hl)
    eq({
      { { "  careful", "PopupWarn" } },
      { { "" } },
      { { "  plain", "PopupHint" } },
    }, lines)
  end)
end)
