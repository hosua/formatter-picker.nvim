local config = require "formatter-picker.config"

describe("config", function()
  it("resolves defaults with no opts", function()
    local cfg, unknown = config.resolve()
    eq(config.defaults, cfg)
    eq({}, unknown)
  end)

  it("reports unknown keys instead of ignoring them", function()
    local notify = vim.notify
    vim.notify = function() end
    local _, unknown = config.resolve { notfy = false }
    vim.notify = notify
    eq({ "notfy" }, unknown)
  end)

  it("expands ~ in choices_file and keeps the defaults' keys when only another option is set", function()
    local cfg = config.resolve { choices_file = "~/x/choices.lua" }
    eq(vim.fn.expand "~/x/choices.lua", cfg.choices_file)
    eq({ "<leader>pf", "<leader>fp" }, cfg.keys.pick)
  end)

  it("replaces the key list instead of merging it with the default", function()
    eq({ "<leader>zz" }, config.resolve({ keys = { pick = { "<leader>zz" } } }).keys.pick)
  end)

  it("accepts keys = false and keys.pick = false", function()
    eq(false, config.resolve({ keys = false }).keys)
    eq(false, config.resolve({ keys = { pick = false } }).keys.pick)
  end)

  it("falls back to the defaults and says which option is wrong", function()
    local messages = {}
    local notify = vim.notify
    vim.notify = function(msg)
      messages[#messages + 1] = msg
    end
    local cfg = config.resolve { ui = "gtk" }
    vim.notify = notify
    eq("auto", cfg.ui)
    ok(messages[1]:find("ui: expected", 1, true), messages[1])
  end)

  it("does not mutate the defaults table", function()
    local before = vim.deepcopy(config.defaults)
    config.resolve { notify = false }
    eq(before, config.defaults)
  end)
end)
