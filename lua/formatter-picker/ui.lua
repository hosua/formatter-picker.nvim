--- The only module that opens windows. Every menu, question and message of the
--- picker goes through one of the four functions here, so moving a widget to a
--- newer one (opentui's ui.confirm, ui.preview) is a change in this file.
---
---   ui.list(spec)      a grouped list. `spec` has popup.list_menu's shape
---                      (title, header, groups, keys, footer, on_select, on_dismiss).
---                      Drawn by opentui.nvim's ui.list when it is installed, else by
---                      popup.nvim's list_menu.
---   ui.confirm(opts)   a [y/N] question (popup.nvim's confirm in menu mode).
---   ui.notice(...)     a message that waits for a key (an error or "nothing to do").
---   ui.toast(lines)    a message that goes by on its own.
---
--- TODO(opentui phase 3b): one window with the formatter list on the left and a
--- diff preview on the right, a scope row cycled with Tab, and a ui.confirm for the
--- format-on-save prompt. Waits for `ui.preview` (phase 1, wave B); see
--- design/docs/plugins/formatter-picker.md in the nvim config repo.
local config = require "formatter-picker.config"
local model = require "formatter-picker.model"

local M = {}

--- Which renderer a list uses right now.
--- @return "opentui"|"popup"
function M.renderer()
  local want = config.get().ui
  if want == "popup" then
    return "popup"
  end
  if pcall(require, "opentui.ui") then
    return "opentui"
  end
  if want == "opentui" then
    vim.notify(
      'formatter-picker: ui = "opentui" but opentui.nvim is not installed; using popup.nvim',
      vim.log.levels.WARN
    )
  end
  return "popup"
end

-- ── list ────────────────────────────────────────────────────────────────────

--- A popup.list_menu spec as an opentui `ui.list` spec. Pure. Row ids must be
--- unique strings there, so rows get `r<n>` ids and `lookup` maps them back to
--- the caller's items. Keys carry an action name instead of a function.
--- opentui binds `q` to close and keeps Esc for transient dialogs, so the
--- dismiss keys are not forwarded; `on_close("quit")` runs `on_dismiss`.
--- @param spec table
--- @param id string window id
--- @return table opentui spec
--- @return table<string, table> lookup row id -> item
--- @return table<string, table> actions action name -> key table
function M.to_opentui(spec, id)
  local lookup, actions, sections, n = {}, {}, {}, 0
  for gi, group in ipairs(spec.groups) do
    local rows = {}
    for _, item in ipairs(group.items) do
      n = n + 1
      local rid = "r" .. n
      lookup[rid] = item
      rows[#rows + 1] = {
        id = rid,
        label = item.label,
        hint = item.hint,
        marked = item.mark and true or nil,
        level = item.level,
      }
    end
    sections[gi] = { id = "g" .. gi, title = group.title, rows = rows, hide_count = group.hide_count }
  end
  local function plain(line)
    return type(line) == "table" and line.text or line
  end
  local intro = {}
  for _, line in ipairs(spec.header or {}) do
    intro[#intro + 1] = plain(line)
  end
  if spec.footer and #spec.footer > 0 then
    if #intro > 0 then
      intro[#intro + 1] = ""
    end
    for _, line in ipairs(spec.footer) do
      intro[#intro + 1] = plain(line)
    end
  end
  local keys = {}
  for i, k in ipairs(spec.keys or {}) do
    local action = "key" .. i
    actions[action] = k
    keys[#keys + 1] = { key = k.key, desc = k.desc, action = action }
  end
  return {
    id = id,
    title = spec.title,
    intro = #intro > 0 and intro or nil,
    sections = sections,
    keys = keys,
  },
    lookup,
    actions
end

--- @param spec table popup.list_menu shape, plus `id` (a window id, default from the title)
--- @return table|nil handle
function M.list(spec)
  if M.renderer() == "popup" then
    return require("popup.list_menu").open(spec)
  end
  local id = "formatter-picker." .. (spec.id or (spec.title or "list"):lower():gsub("[^%w]+", "-"))
  local os_spec, lookup, actions = M.to_opentui(spec, id)
  local handle
  local function close()
    if handle then
      handle:close "select"
    end
  end
  os_spec.on_select = function(row)
    local item = lookup[row.id]
    if item and spec.on_select then
      spec.on_select(item, close)
    end
  end
  os_spec.on_action = function(action, ctx)
    local key = actions[action]
    local item = ctx and ctx.row and lookup[ctx.row.id]
    if key then
      key.fn(item, close)
    end
  end
  os_spec.on_close = function(reason)
    if reason == "quit" and spec.on_dismiss then
      spec.on_dismiss()
    end
  end
  handle = require("opentui.ui").list(os_spec)
  return handle
end

-- ── confirm ─────────────────────────────────────────────────────────────────

--- The one line to change when opentui's ui.confirm replaces popup.confirm.
--- @param spec table popup.confirm.open's shape
local function open_confirm(spec)
  return require("popup.confirm").open(spec)
end

--- Lines of a confirm: plain strings (grey) or { text, level }, wrapped at 72.
--- An empty string is a blank line. Pure given the popup highlight names.
--- @param message (string|table)[]
--- @param hl table<string, string> role -> group (popup.list_menu.HL)
--- @return table[] chunk lines
function M.message_lines(message, hl)
  local lines = {}
  for _, line in ipairs(message or {}) do
    local text = type(line) == "table" and line.text or line
    local level = type(line) == "table" and line.level or nil
    if text == "" then
      lines[#lines + 1] = { { "" } }
    end
    for _, wrapped in ipairs(model.wrap(text)) do
      lines[#lines + 1] = { { "  " .. wrapped, hl[level] or hl.hint } }
    end
  end
  return lines
end

--- [y/N] question. No is the default: the cursor starts on the No row, and n, q, Esc and C-c
--- answer no too. Only y, or Enter on the Yes row, answers yes. Exactly one of on_yes / on_no
--- runs.
--- @param opts { title: string, message: (string|table)[]|nil, question: string|nil, yes: string|nil, no: string|nil, danger: boolean|nil, on_yes: fun(), on_no: fun()|nil }
function M.confirm(opts)
  local hl = require("popup.list_menu").HL
  local lines = M.message_lines(opts.message, hl)
  if #lines > 0 then
    lines[#lines + 1] = { { "" } }
  end
  lines[#lines + 1] = { { "  " .. (opts.question or "Are you sure?"), hl.group } }
  return open_confirm {
    title = opts.title,
    danger = opts.danger,
    menu = true,
    default = 1,
    lines = lines,
    choices = {
      { key = "n", label = opts.no or "No", value = false },
      { key = "y", label = opts.yes or "Yes", value = true, danger = opts.danger },
    },
    on_choice = function(value)
      local fn = value and opts.on_yes or opts.on_no
      if fn then
        fn()
      end
    end,
  }
end

-- ── messages ────────────────────────────────────────────────────────────────

--- A centred message that waits for Enter (or q / Esc): an error or "nothing to do". The first
--- line is the headline.
--- @param text string newline-separated lines
--- @param title string
--- @param level string|nil error (default) or info
function M.notice(text, title, level)
  local hl = require("popup.list_menu").HL
  local lines = {}
  for i, line in ipairs(vim.split(text, "\n")) do
    lines[#lines + 1] = { { "  " .. line, i == 1 and hl[level or "error"] or hl.warn } }
  end
  return open_confirm {
    title = vim.trim(title),
    menu = true,
    lines = lines,
    choices = { { key = "o", label = "ok", value = true } },
    on_choice = function() end,
  }
end

--- A bottom-right note that closes itself. Nothing when no UI is attached.
--- @param lines string[]
--- @param opts { timeout_ms: integer }
function M.toast(lines, opts)
  if #vim.api.nvim_list_uis() == 0 then
    return
  end
  return require("popup.float").toast(lines, { timeout_ms = opts.timeout_ms, position = "bottom_right" })
end

return M
