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

local ALL = { start = true, search = true, esc = true }
local NONE = { start = false, search = false, esc = false }

describe("ui.to_opentui capabilities (start, search, esc)", function()
  local function with(extra)
    local s = spec()
    s.search = true
    s.start = "stylua"
    return vim.tbl_extend("force", s, extra or {})
  end

  it("passes search, the start row id and esc = close when the core accepts them", function()
    local out = ui.to_opentui(with(), "x", ALL)
    eq(true, out.search)
    eq("r2", out.start)
    eq("close", out.esc)
  end)

  it("leaves them out for a core that does not know them", function()
    local out = ui.to_opentui(with(), "x", NONE)
    eq(nil, out.search)
    eq(nil, out.start)
    eq(nil, out.esc)
  end)

  it("search only where the menu asked for it; start only for a row that exists", function()
    local s = with { search = false, start = "nope" }
    local out = ui.to_opentui(s, "x", ALL)
    eq(nil, out.search)
    eq(nil, out.start)
  end)

  it("esc closes only a menu whose own dismiss keys include Esc", function()
    eq("close", ui.to_opentui(with { dismiss_keys = { "<Esc>", "q" } }, "x", ALL).esc)
    eq(nil, ui.to_opentui(with { dismiss_keys = { "q" } }, "x", ALL).esc)
  end)
end)

describe("ui.core_accepts (feature detection through the core's own validator)", function()
  local function core(fields)
    package.loaded["opentui.spec"] = {
      normalize = function(s)
        for k in pairs(s) do
          if k ~= "id" and k ~= "sections" and not fields[k] then
            error(k .. ": unknown field", 0)
          end
        end
      end,
    }
    ui.reset_probe()
  end
  local function done()
    package.loaded["opentui.spec"] = nil
    ui.reset_probe()
  end

  it("is true for a field the core validates and false for one it rejects", function()
    core { search = true, start = true }
    eq(true, ui.core_accepts("search", true))
    eq(true, ui.core_accepts("start", "r"))
    eq(false, ui.core_accepts("esc", "close"))
    done()
  end)

  it("is false when opentui is not installed", function()
    done()
    eq(false, ui.core_accepts("search", true))
  end)
end)

describe("ui.say", function()
  local function capture(fn)
    local got = {}
    local notify = vim.notify
    vim.notify = function(msg)
      got[#got + 1] = msg
    end
    local ok_, err = pcall(fn, got)
    vim.notify = notify
    if not ok_ then
      error(err, 0)
    end
  end

  it("goes straight to the command line with the popup renderer", function()
    config.resolve { ui = "popup" }
    capture(function(got)
      ui.say "saved"
      eq({ "saved" }, got)
    end)
    config.resolve {}
  end)

  it("with opentui waits for the window to close, then a beat longer", function()
    with_fake_opentui(function(lists)
      config.resolve {}
      capture(function(got)
        ui.list(spec())
        ui.say "saved in x"
        vim.wait(120, function()
          return false
        end)
        eq({}, got, "printed while the window was still open")
        lists[1].spec.on_close "select"
        eq({}, got, "printed in the same tick as the close")
        vim.wait(300, function()
          return #got > 0
        end)
        eq({ "saved in x" }, got)
      end)
    end)
    config.resolve {}
  end)

  it("keeps waiting while the host's floating terminal is still on screen", function()
    with_fake_opentui(function()
      config.resolve {}
      capture(function(got)
        local buf = vim.api.nvim_create_buf(false, true)
        local win = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 1, col = 1, width = 20, height = 3 })
        vim.api.nvim_buf_call(buf, function()
          vim.fn.jobstart({ "sleep", "5" }, { term = true })
        end)
        ui.say "saved in x"
        vim.wait(250, function()
          return false
        end)
        eq({}, got, "printed over the host's window")
        vim.api.nvim_win_close(win, true)
        vim.wait(400, function()
          return #got > 0
        end)
        eq({ "saved in x" }, got)
        vim.api.nvim_buf_delete(buf, { force = true })
      end)
    end)
    config.resolve {}
  end)

  it("with opentui and no window open it still waits a beat (the host may be tearing down)", function()
    with_fake_opentui(function()
      config.resolve {}
      capture(function(got)
        ui.say "aborted"
        eq({}, got)
        vim.wait(300, function()
          return #got > 0
        end)
        eq({ "aborted" }, got)
      end)
    end)
    config.resolve {}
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

describe("ui.toast", function()
  it("asks popup.float for a toast that outlives cursor moves, with the configured timeout", function()
    local float = require "popup.float"
    local real_toast, real_uis = float.toast, vim.api.nvim_list_uis
    local got
    float.toast = function(lines, opts)
      got = { lines = lines, opts = opts }
      return 1
    end
    vim.api.nvim_list_uis = function()
      return { {} }
    end
    ui.toast({ "Formatter saved" }, { timeout_ms = 8000 })
    float.toast, vim.api.nvim_list_uis = real_toast, real_uis
    eq({ "Formatter saved" }, got.lines)
    eq(false, got.opts.close_on_activity)
    eq(8000, got.opts.timeout_ms)
  end)
end)
