--- The one-window picker on the opentui core: formatters on the left (Available, Installable,
--- Not applicable), the formatter's diff against the buffer on the right, a scope row at the top
--- that cycles. It only draws and routes keys; what is saved, asked and formatted stays in
--- picker.lua (the callbacks in `ctx`), so the saved files are the same as the chained menus'.
local M = {}

local NONE_ID = "none"

--- Does the installed core draw this window (a list with an inline preview pane)?
--- @return boolean
function M.supported()
  local ok, core = pcall(require, "opentui.ui")
  if not ok or type(core) ~= "table" then
    return false
  end
  local f = core.features
  return f ~= nil and f.preview_pane == true and f.confirm == true and f.search == true
end

--- Does the core accept `key` as a window key of a list? (It binds Tab itself and refuses it.)
--- @param key string
--- @return boolean
function M.key_free(key)
  local loaded, specs = pcall(require, "opentui.spec")
  if not (loaded and type(specs.normalize) == "function") then
    return false
  end
  local probe = {
    id = "probe",
    sections = { { id = "s", title = "s", rows = { { id = "r", label = "r" } } } },
    keys = { { key = key, desc = "x", action = "x" } },
  }
  if key == "<Tab>" then
    -- ⇥ belongs to the core's fold until the window asks for it (ui.features.free_keys_tab).
    local fok, features = pcall(function()
      return require("opentui.ui").features
    end)
    if not (fok and features and features.free_keys_tab) then
      return false
    end
    probe.free_keys = { "<Tab>" }
  end
  return (pcall(specs.normalize, probe))
end

--- The key that cycles the scope: Tab when the core lets a window have it, else `s`.
--- @param free fun(key: string): boolean
--- @return string
function M.scope_key(free)
  return free "<Tab>" and "<Tab>" or "s"
end

--- Rows of the three formatter sections. Pure.
--- @param items table[] installed formatters { id, label, hint, languages }
--- @param installable table[] Mason formatters not installed yet (same shape)
--- @param ft string the buffer's filetype
--- @param current string[] formatters in use at the current scope
--- @param none_id string the id of the "no formatter" choice
--- @return table sections { available, installable, other } each a list of rows
--- @return table<string, table> lookup row id -> item
function M.rows(items, installable, ft, current, none_id)
  local lookup, out = {}, { available = {}, installable = {}, other = {} }
  local function matches(item)
    return ft == "" or vim.tbl_contains(item.languages or {}, ft)
  end
  local function add(list, item, id, extra)
    lookup[id] = item
    local on = vim.tbl_contains(current, item.id)
    local row = { id = id, label = item.label, hint = item.hint, marked = on or nil, level = on and "ok" or nil }
    list[#list + 1] = vim.tbl_extend("force", row, extra or {})
  end
  add(out.available, {
    id = none_id,
    label = "No formatter",
    hint = "format-on-save skips it, e.g. COMMIT_EDITMSG",
    languages = {},
  }, NONE_ID)
  for _, item in ipairs(items) do
    add(matches(item) and out.available or out.other, item, "f:" .. item.id)
  end
  for _, item in ipairs(installable) do
    if ft ~= "" and matches(item) then
      add(
        out.installable,
        item,
        "i:" .. item.id,
        { hint = "not installed, i installs it through Mason", level = "info" }
      )
    end
  end
  return out, lookup
end

--- The core list spec for the window. Pure.
--- @param o table { id, title, intro, rows, scope_row, scope_key, fos_on }
--- @return table
function M.spec(o)
  local sections = {}
  if o.scope_row then
    sections[#sections + 1] = { id = "scope", title = "Apply to", hide_count = true, rows = { o.scope_row } }
  end
  sections[#sections + 1] = { id = "available", title = "Available", rows = o.rows.available }
  sections[#sections + 1] = { id = "installable", title = "Installable through Mason", rows = o.rows.installable }
  sections[#sections + 1] = { id = "other", title = "Not applicable", collapsed = true, rows = o.rows.other }
  local keys = {}
  if o.scope_row then
    keys[#keys + 1] = { key = o.scope_key, desc = "scope", action = "scope", priority = 1 }
  end
  keys[#keys + 1] = { key = "i", desc = "install", action = "install", priority = 2 }
  keys[#keys + 1] = { key = "x", desc = "clear", action = "clear", priority = 3 }
  keys[#keys + 1] = {
    key = "f",
    desc = "format-on-save",
    action = "fos",
    priority = 4,
  }
  return {
    id = o.id,
    title = o.title .. (o.fos_on == false and "  (format-on-save off)" or ""),
    intro = o.intro,
    sections = sections,
    keys = keys,
    free_keys = o.scope_row and o.scope_key == "<Tab>" and { "<Tab>" } or nil,
    search = true,
    esc = "close",
    select_desc = "use",
    start = o.start,
  }
end

--- Preview text for a row that is not a formatter. Pure.
--- @param row_id string
--- @param o { scope_hint: string|nil, saved: string|nil, installable: string|nil }
--- @return string[]
function M.note_lines(row_id, o)
  if row_id == "scope" then
    return {
      "Scope of the choice",
      "",
      o.scope_hint or "",
      "",
      o.saved and ("Saved here: `%s`"):format(o.saved) or "Nothing saved at this scope.",
      "",
      "Tab (or s) cycles: this file, name, extension, filetype.",
    }
  elseif row_id == NONE_ID then
    return { "No formatter", "", "Format-on-save skips these files." }
  end
  return { ("`%s` is not installed."):format(o.installable or "?"), "", "Press i to install it through Mason." }
end

--- Open the window.
--- ctx = {
---   bufnr, ft, id, title, items, installable, none_id,
---   scopes = { {id,label,hint}... }|nil, current = fun(scope) -> string[], saved = fun(scope) -> string|nil,
---   choose = fun(item, scope), clear = fun(scope), install = fun(item) (reopens when done), reopen,
---   fos = { get = fun():boolean, toggle = fun():boolean }, preview = fun(formatter, cb),
---   key_free = fun(key):boolean (tests), on_close = fun(reason)|nil,
--- }
--- @return table|nil handle
function M.open(ctx)
  local scopes, at = ctx.scopes, 1
  local lookup = {}
  local handle

  local function scope_id()
    return scopes and scopes[at].id or nil
  end
  local function scope_row()
    if not scopes then
      return nil
    end
    local s = scopes[at]
    return { id = "scope", label = ("%s  (%d/%d)"):format(s.label, at, #scopes), hint = s.hint }
  end
  local function build()
    local rows, look = M.rows(ctx.items, ctx.installable, ctx.ft, ctx.current(scope_id()), ctx.none_id)
    lookup = look
    return rows
  end

  local rows = build()
  local spec = M.spec {
    id = ctx.id,
    title = ctx.title,
    intro = ctx.intro,
    rows = rows,
    scope_row = scope_row(),
    scope_key = M.scope_key(ctx.key_free or M.key_free),
    fos_on = ctx.fos.get(),
  }

  local function refresh()
    if not handle then
      return
    end
    local r = build()
    handle:set_rows("available", r.available)
    handle:set_rows("installable", r.installable)
    handle:set_rows("other", r.other)
    if scopes then
      handle:set_rows("scope", { scope_row() })
    end
  end
  local function close()
    if handle then
      handle:close "select"
    end
  end

  spec.preview = {
    position = "right",
    size = 0.5,
    on_preview = function(row, cb)
      local item = lookup[row.id]
      if row.id == "scope" or row.id == NONE_ID then
        local s = scopes and scopes[at]
        return cb(M.note_lines(row.id, { scope_hint = s and s.hint, saved = ctx.saved(scope_id()) }))
      elseif row.id:sub(1, 2) == "i:" then
        return cb(M.note_lines(row.id, { installable = item and item.id }))
      end
      ctx.preview(item.id, function(r)
        if r.diff then
          cb { diff = r.diff }
        elseif r.message then
          cb { r.message }
        else
          cb(nil, r.error)
        end
      end)
    end,
  }

  local function cycle()
    if scopes then
      at = at % #scopes + 1
      refresh()
    end
  end
  spec.on_select = function(row)
    if row.id == "scope" then
      return cycle()
    end
    local item = lookup[row.id]
    if not item then
      return
    end
    if row.id:sub(1, 2) == "i:" then
      return ctx.install(item)
    end
    close()
    ctx.choose(item, scope_id())
  end
  spec.on_action = function(action, c)
    local row = c and c.row
    if action == "scope" then
      cycle()
    elseif action == "install" then
      local item = row and row.id:sub(1, 2) == "i:" and lookup[row.id]
      if item then
        ctx.install(item)
      end
    elseif action == "clear" then
      close()
      ctx.clear(scope_id())
    elseif action == "fos" then
      local on = ctx.fos.toggle()
      handle:update { title = ctx.title .. (on and "" or "  (format-on-save off)") }
    end
  end
  spec.on_close = ctx.on_close
  handle = require("opentui.ui").list(spec)
  return handle
end

return M
