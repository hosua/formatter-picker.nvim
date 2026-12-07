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
--- With a core that has the inline preview pane (`window.supported()`), the picker is one
--- window (window.lua) and ui.confirm is the core's `ui.confirm`; otherwise the chained
--- popup menus below stay as the fallback.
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

-- ── what the opentui core accepts ───────────────────────────────────────────

local probed = {}

--- Does the installed opentui core accept `field = value` in a list spec? Asked of its own spec
--- validator, so a core without the field (it rejects unknown fields) keeps working, and the
--- picker never claims a key the core does not bind.
--- @param field string
--- @param value any
--- @return boolean
function M.core_accepts(field, value)
  if probed[field] == nil then
    local loaded, specs = pcall(require, "opentui.spec")
    local probe = { id = "probe", sections = { { id = "s", title = "s", rows = { { id = "r", label = "r" } } } } }
    probe[field] = value
    probed[field] = loaded and type(specs.normalize) == "function" and (pcall(specs.normalize, probe)) or false
  end
  return probed[field]
end

--- Forget what was probed (tests swap the core).
function M.reset_probe()
  probed = {}
end

-- ── messages after the window ───────────────────────────────────────────────

local open_lists = 0
local queued = {}

--- Is a floating terminal (opentui's host window) still on screen, or Neovim still leaving
--- terminal mode? Closing the window redraws the mode message over the command line a moment
--- after the window itself is gone.
local function host_open()
  if vim.fn.mode():sub(1, 1) == "t" then
    return true
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if
      vim.api.nvim_win_get_config(win).relative ~= "" and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == "terminal"
    then
      return true
    end
  end
  return false
end

--- Print the queued messages once the host's terminal window is gone (on_close fires before the
--- process has exited and the window has been torn down), at most about a second later.
local function flush(tries)
  tries = tries or 0
  vim.defer_fn(function()
    if host_open() and tries < 33 then
      return flush(tries + 1)
    end
    -- One more beat: the redraw that clears the mode message runs after the mode change.
    vim.defer_fn(function()
      local msgs = queued
      queued = {}
      for _, m in ipairs(msgs) do
        vim.notify(m[1], m[2])
      end
    end, 80)
  end, 30)
end

--- A message for the command line. opentui's window is a terminal job whose teardown redraws
--- the screen and wipes what was printed while it was closing, so with that renderer the
--- message waits for the window to be gone (and a beat longer); with popup it goes at once.
--- @param msg string
--- @param level integer|nil
function M.say(msg, level)
  level = level or vim.log.levels.INFO
  if M.renderer() == "popup" then
    return vim.notify(msg, level)
  end
  queued[#queued + 1] = { msg, level }
  if open_lists == 0 then
    flush()
  end
end

-- ── list ────────────────────────────────────────────────────────────────────

--- A popup.list_menu spec as an opentui `ui.list` spec. Pure. Row ids must be
--- unique strings there, so rows get `r<n>` ids and `lookup` maps them back to
--- the caller's items. Keys carry an action name instead of a function.
--- opentui binds `q` to close and keeps Esc for transient dialogs, so the
--- dismiss keys are not forwarded; `on_close("quit")` runs `on_dismiss`.
--- @param spec table
--- @param id string window id
--- @param caps { start: boolean, search: boolean, esc: boolean }|nil what the core accepts (default: probed)
--- @return table opentui spec
--- @return table<string, table> lookup row id -> item
--- @return table<string, table> actions action name -> key table
function M.to_opentui(spec, id, caps)
  caps = caps
    or {
      start = M.core_accepts("start", "r"),
      search = M.core_accepts("search", true),
      esc = M.core_accepts("esc", "close"),
    }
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
  local out = {
    id = id,
    title = spec.title,
    intro = #intro > 0 and intro or nil,
    sections = sections,
    keys = keys,
  }
  if caps.search and spec.search then
    out.search = true
  end
  if caps.start and spec.start ~= nil then
    for rid, item in pairs(lookup) do
      if item.id == spec.start then
        out.start = rid
      end
    end
  end
  -- Esc closes where the menu's own dismiss keys include it (popup's default is q and Esc).
  if caps.esc and (spec.dismiss_keys == nil or vim.tbl_contains(spec.dismiss_keys, "<Esc>")) then
    out.esc = "close"
  end
  return out, lookup, actions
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
    open_lists = math.max(open_lists - 1, 0)
    if reason == "quit" and spec.on_dismiss then
      spec.on_dismiss()
    end
    if open_lists == 0 and #queued > 0 then
      flush()
    end
  end
  open_lists = open_lists + 1
  local ok_, h = pcall(require("opentui.ui").list, os_spec)
  if not ok_ then
    open_lists = math.max(open_lists - 1, 0)
    error(h, 0)
  end
  handle = h
  return handle
end

-- ── confirm ─────────────────────────────────────────────────────────────────

--- Does ui.confirm draw with the opentui core?
--- @return boolean
function M.core_confirm()
  return M.renderer() == "opentui" and require("formatter-picker.window").supported()
end

--- The question as the core's ui.confirm: plain lines, the warn/info/danger lines folded into
--- the dialog's level. No is the default; Esc, q and n answer no.
local function core_confirm(opts)
  local lines = {}
  for _, line in ipairs(opts.message or {}) do
    local text = type(line) == "table" and line.text or line
    for _, wrapped in ipairs(text == "" and { "" } or model.wrap(text)) do
      lines[#lines + 1] = wrapped
    end
  end
  if #lines > 0 then
    lines[#lines + 1] = ""
  end
  lines[#lines + 1] = opts.question or "Are you sure?"
  return require("opentui.ui").confirm {
    id = "formatter-picker.confirm",
    title = opts.title,
    lines = lines,
    level = opts.danger and "danger" or "warn",
    choices = {
      { key = "n", label = opts.no or "No", default = true },
      { key = "y", label = opts.yes or "Yes" },
    },
    on_choice = function(key)
      local fn = key == "y" and opts.on_yes or opts.on_no
      if fn then
        fn()
      end
    end,
  }
end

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
  if M.core_confirm() then
    return core_confirm(opts)
  end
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

--- A question with your own choices on the core's ui.confirm: `choices` is `{ key, label, default }`
--- and `on_choice(key)` gets nil when cancelled. Only call it when `core_confirm()` is true.
--- @param opts table title, lines, level, choices, on_choice
function M.choose(opts)
  return require("opentui.ui").confirm(vim.tbl_extend("force", { id = "formatter-picker.choose" }, opts))
end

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
  -- close_on_activity = false: the format run that follows a save moves the cursor, which would
  -- close the toast at once. popup.nvim without the option ignores it (and closes early).
  return require("popup.float").toast(
    lines,
    { timeout_ms = opts.timeout_ms, position = "bottom_right", close_on_activity = false }
  )
end

return M
