--- formatter-picker: public API.
---
--- Picks the conform formatter (and the filetype to highlight as) for a file,
--- every file with its name, its extension or its filetype, and keeps the choice
--- for conform's format-on-save to read:
---
---   format_on_save = function(bufnr)
---     local chosen = require("formatter-picker").override(bufnr)
---     if chosen == require("formatter-picker").NONE then return nil end
---     if chosen then return { formatters = { chosen }, timeout_ms = 500 } end
---     ... nothing picked: your own fallback, then require("formatter-picker").prompt(bufnr)
---   end
---
--- setup() is optional for the command, but it installs the default keys and feeds the saved
--- filetypes to vim.filetype.add, so call it at startup (a lazy.nvim spec with `opts = {}` and
--- `lazy = false`). Windows and Mason are only loaded when a menu opens.
local M = {}

M.NONE = require("formatter-picker.scope").NONE

--- @param opts table|nil user overrides, merged over config.defaults
function M.setup(opts)
  local cfg = require("formatter-picker.config").resolve(opts)
  local keys = cfg.keys and cfg.keys.pick
  for _, lhs in ipairs(keys or {}) do
    vim.keymap.set("n", lhs, "<cmd>FormatterPicker<cr>", {
      desc = "pick formatter for this file, name, extension or filetype",
      silent = true,
    })
  end
  if cfg.register_filetypes then
    require("formatter-picker.picker").register_filetypes()
  end
end

--- Open the formatter menu for a buffer (default: the current one).
--- @param bufnr integer|nil
function M.pick(bufnr)
  require("formatter-picker.picker").pick(bufnr)
end

--- Format-on-save found nothing to run: ask once per buffer whether to pick one.
--- @param bufnr integer
function M.prompt(bufnr)
  require("formatter-picker.picker").prompt(bufnr)
end

--- The formatter chosen for a buffer and the scope it was saved under.
--- @param bufnr integer
--- @return string|nil formatter `NONE` means "do not format"
--- @return string|nil scope "file"|"name"|"ext"|"noext_dir"|"noext"|"ft"
function M.override(bufnr)
  return require("formatter-picker.picker").override(bufnr)
end

--- conform `append_args` for prettier/prettierd: a --parser for files whose extension prettier
--- does not know.
--- @param bufnr integer
--- @return string[]
function M.prettier_args(bufnr)
  return require("formatter-picker.picker").prettier_args(bufnr)
end

--- @return boolean true when the user turned the format-on-save prompt off
function M.never_ask()
  return require("formatter-picker.state").never_ask()
end

--- Feed the saved filetypes to vim.filetype.add (setup() does this).
function M.register_filetypes()
  require("formatter-picker.picker").register_filetypes()
end

--- Normal-mode keys that open the picker, as typed (`<leader>pf`).
--- @return string[]
function M.picker_keys()
  return require("formatter-picker.picker").picker_keys()
end

return M
