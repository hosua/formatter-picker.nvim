--- The picker's flow: which menu comes next and what is saved at the end. The
--- text and rows come from `model`, the choices from `state`, every window from
--- `ui`; this module only wires them.
---
--- Entry points:
---   * format-on-save finds nothing that can format the buffer -> `prompt()`
---     asks instead of silently falling back to some default formatter.
---   * `:FormatterPicker` (or its keys) -> `pick()` switches the formatter on
---     the fly, for this file or for its name, extension or filetype, even
---     after a choice was saved.
---
--- In the scope and highlight menus Backspace goes back one menu and q aborts
--- the whole pick with nothing saved or formatted. Every saved choice shows a
--- toast saying how to pick again (the keys are looked up from the user's own
--- mappings, see `picker_keys`).
local config = require "formatter-picker.config"
local model = require "formatter-picker.model"
local prettier = require "formatter-picker.prettier"
local scope = require "formatter-picker.scope"
local state = require "formatter-picker.state"
local ui = require "formatter-picker.ui"

local M = {}

local NONE = scope.NONE
local buf_path, path_ext = scope.buf_path, scope.path_ext

local asked = {} -- bufnr -> true; one prompt per buffer per session

--- Info messages obey the `notify` option; warnings and errors always show.
local function info(msg)
  if config.get().notify then
    ui.say("formatter-picker: " .. msg)
  end
end

--- Formatter the user chose for this buffer, and the scope it was saved
--- under. The most specific entry wins: this file, then this file name, then
--- this extension (this repo, then global), then this filetype.
--- @return string|nil formatter
--- @return string|nil scope
function M.override(bufnr)
  return scope.first(state.saved_by_scope(bufnr, "formatter"))
end

--- What format-on-save runs when nothing was picked: conform's formatters for
--- the filetype, else the LSP clients that can format.
--- @return string[]
local function detected_formatters(bufnr)
  local names = vim.tbl_map(function(i)
    return i.name
  end, require("conform").list_formatters(bufnr))
  if #names > 0 then
    return names
  end
  return vim.tbl_map(function(client)
    return client.name .. " (LSP)"
  end, vim.lsp.get_clients { bufnr = bufnr, method = "textDocument/formatting" })
end

--- Formatters the files of `which` use right now: a saved choice at that scope or a wider
--- one, else what is detected.
--- @return string[] formatters empty when nothing formats the buffer
--- @return string|nil from scope it was saved under, nil when detected
local function current_for(bufnr, which)
  local value, from = scope.covering(state.saved_by_scope(bufnr, "formatter"), which)
  if value then
    return { value }, from
  end
  return detected_formatters(bufnr), nil
end

--- Extra args for prettier/prettierd (conform `append_args`).
--- @return string[]
function M.prettier_args(bufnr)
  local formatter, which = M.override(bufnr)
  local path = buf_path(bufnr)
  return prettier.args {
    formatter = formatter,
    scope = which,
    ft_scope = scope.FT,
    path = path,
    known_filetype = path ~= nil and vim.filetype.match { filename = path } ~= nil,
    filetype = vim.bo[bufnr].filetype,
    lines = vim.api.nvim_buf_get_lines(bufnr, 0, 200, false),
    dry_run = vim.b[bufnr].filetype_guess_dry_run == true,
  }
end

--- Feed the saved filetypes to Neovim's filetype detection, after moving an
--- old state.json into the new files once.
function M.register_filetypes()
  local moved = state.migrate()
  if moved then
    vim.schedule(function()
      vim.notify("formatter-picker: moved state.json into " .. table.concat(
        vim.tbl_map(function(f)
          return vim.fn.fnamemodify(f, ":~")
        end, moved),
        ", "
      ), vim.log.levels.INFO)
    end)
  end
  state.register_filetypes()
end

--- @return boolean
function M.never_ask()
  return state.never_ask()
end

local function formatter_filetypes(formatter, languages)
  return model.formatter_filetypes(
    formatter,
    languages,
    vim.fn.getcompletion("", "filetype"),
    require("conform").formatters_by_ft,
    vim.tbl_keys(prettier.PARSERS)
  )
end

-- ── Mason formatters ────────────────────────────────────────────────────────

--- Mason-installed formatter packages that conform knows, as menu items.
--- @return table[]
local function mason_formatters(not_installed)
  local ok, registry = pcall(require, "mason-registry")
  if not ok then
    return {}
  end
  local by_command = {}
  for _, i in ipairs(require("conform").list_all_formatters()) do
    local command = type(i.command) == "string" and vim.fs.basename(i.command) or nil
    if command then
      by_command[command] = by_command[command] or {}
      table.insert(by_command[command], i.name)
    end
  end
  if not_installed then
    local all_ok, all = pcall(registry.get_all_packages)
    local packages = {}
    for _, pkg in ipairs(all_ok and all or {}) do
      local installed_ok, installed = pcall(pkg.is_installed, pkg)
      if not (installed_ok and installed) then
        packages[#packages + 1] = pkg
      end
    end
    return model.mason_items(packages, by_command)
  end
  return model.mason_items(registry.get_installed_packages(), by_command)
end

local function apply(bufnr, formatter)
  if formatter == NONE or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local session = require "formatter-picker.session"
  session.begin()
  session.note_formatter(bufnr, formatter)
  require("conform").format { bufnr = bufnr, formatters = { formatter }, timeout_ms = config.get().format_timeout_ms }
  session.finish() -- a formatter daemon this format started goes with the picker
end

-- ── how to pick again ───────────────────────────────────────────────────────

--- Source text of a Lua keymap callback, read from the file that defines it,
--- so `function() require("formatter-picker").pick() end` is found.
local function callback_text(fn, cache)
  local i = debug.getinfo(fn, "S")
  if not i or i.source:sub(1, 1) ~= "@" or i.linedefined < 1 then
    return ""
  end
  local file = i.source:sub(2)
  if cache[file] == nil then
    local ok, lines = pcall(vim.fn.readfile, file)
    cache[file] = ok and lines or false
  end
  if not cache[file] then
    return ""
  end
  return table.concat(vim.list_slice(cache[file], i.linedefined, i.lastlinedefined), "\n")
end

--- Normal-mode keys that open this picker, as the user would type them
--- (`<leader>pf`): any mapping whose rhs runs :FormatterPicker, or whose Lua
--- callback calls formatter-picker's pick. Read from the live keymaps, so it
--- follows whatever the user mapped. Best effort: a callback reached through
--- a local alias is not recognised.
--- @return string[]
function M.picker_keys()
  local leader = vim.g.mapleader or "\\"
  local cache, found = {}, {}
  for _, m in ipairs(vim.api.nvim_get_keymap "n") do
    local text = m.rhs or (m.callback and callback_text(m.callback, cache)) or ""
    if text:find("FormatterPicker", 1, true) or text:find "formatter%-picker[\"']?%)?%.pick%f[^%w_]" then
      local lhs = m.lhs
      if leader ~= "" and lhs:sub(1, #leader) == leader then
        lhs = "<leader>" .. vim.fn.keytrans(lhs:sub(#leader + 1))
      else
        lhs = vim.fn.keytrans(lhs)
      end
      found[#found + 1] = lhs
    end
  end
  table.sort(found)
  return found
end

--- "Use :FormatterPicker or press <leader>pf or <leader>fp"
local function how_to_pick_again()
  local keys = M.picker_keys()
  local text = "Use :FormatterPicker"
  if #keys > 0 then
    text = text .. " or press " .. table.concat(keys, " or ")
  end
  return text
end

-- ── menus ───────────────────────────────────────────────────────────────────

--- Backspace (back one menu) and the q abort, shared by the scope and
--- highlight menus.
local function nav_spec(spec, back)
  spec.keys = spec.keys or {}
  if back then
    table.insert(spec.keys, 1, {
      key = "<BS>",
      desc = "back",
      fn = function(_, close)
        close()
        back()
      end,
    })
  end
  spec.dismiss_keys = { "<Esc>", "q" }
  spec.dismiss_desc = "abort, change nothing"
  spec.on_dismiss = function()
    info "aborted, nothing saved or formatted"
  end
  return spec
end

--- Third question: which filetype to highlight the file as. `done(ft)` runs
--- after an answer with the picked filetype, or nil to keep the current one.
--- `back` reopens the scope menu; q aborts everything. For a file with no
--- extension the guess (filetype_guess) runs first, async.
local function ask_highlight(bufnr, formatter, languages, which, done, back)
  if formatter == NONE then
    return done(nil)
  end
  local fts = formatter_filetypes(formatter, languages)
  if #fts == 0 or not model.HIGHLIGHT_SCOPES[which] then
    return done(nil)
  end
  local path = buf_path(bufnr)
  local current = vim.bo[bufnr].filetype

  local function item_for(ft, hint)
    return { id = ft, label = ft, mark = ft == current, level = ft == current and "ok" or nil, hint = hint }
  end
  local keep = {
    title = "Keep",
    hide_count = true,
    items = {
      {
        id = false,
        label = current == "" and "Keep no highlighting" or ("Keep `%s`"):format(current),
        level = current ~= "" and "ok" or nil,
      },
    },
  }
  local already = current ~= ""
      and model.note(("`%s` is already highlighted as `%s`."):format(vim.fs.basename(path or ""), current), "warn")
    or {}

  local function open(header, groups, start)
    ui.list(nav_spec({
      id = "highlight",
      search = true,
      title = "Highlight as...",
      header = header,
      groups = groups,
      start = start,
      footer = {
        "Applies to the same files as the formatter choice.",
        "Saved in " .. vim.fn.fnamemodify(state.file_for(bufnr, which), ":~"),
      },
      on_select = function(item, close)
        close()
        done(item.id or nil)
      end,
    }, back))
  end

  if path and path_ext(path) then
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 200, false)
    local json = current == "" and prettier.looks_like_json(lines) and "jsonc" or nil
    local items = {}
    for _, ft in ipairs(fts) do
      items[#items + 1] = item_for(ft, ft == json and "text looks like JSON with comments" or nil)
    end
    return open(already, { keep, { title = ("Filetypes `%s` handles"):format(formatter), items = items } })
  end

  info "guessing the filetype..."
  local guess = require "formatter-picker.filetype_guess"
  local session = require "formatter-picker.session"
  session.begin() -- the dry runs may start a formatter daemon; it goes when the guess is done
  session.note_formatter(bufnr, formatter)
  session.note_cwd(require("formatter-picker.daemons").realpath(vim.fn.getcwd())) -- the scratch buffers have no project
  guess.guess(bufnr, formatter, fts, {
    norm = function(ft)
      return model.LANGUAGE_FILETYPES[ft] or ft
    end,
  }, function(result)
    session.finish()
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    local header = model.note(model.guess_note(formatter, result, guess.ext_for), result.guess and "info" or "warn")
    if #already > 0 then
      header[#header + 1] = ""
      vim.list_extend(header, already)
    end
    -- Guess (or the likely ones) on top with the cursor there, the rest A-Z.
    local top = result.guess and { result.guess } or result.likely
    local groups = {}
    if #top > 0 then
      groups[1] = {
        title = result.guess and "Best guess" or "Likely",
        hide_count = result.guess ~= nil,
        items = vim.tbl_map(function(ft)
          return item_for(ft, result.guess and result.source or nil)
        end, top),
      }
    end
    local others = vim.tbl_filter(function(ft)
      return not vim.tbl_contains(top, ft)
    end, fts)
    if #others > 0 then
      groups[#groups + 1] = {
        title = #top > 0 and ("Other filetypes `%s` handles"):format(formatter)
          or ("Filetypes `%s` handles"):format(formatter),
        items = vim.tbl_map(item_for, others),
      }
    end
    groups[#groups + 1] = keep
    open(header, groups, top[1])
  end)
end

--- Save the formatter (and filetype, when one was picked) at `which`, switch
--- the buffer to the new filetype and format it. Every saved choice is
--- permanent, so a toast says how to undo it.
local function save_choice(bufnr, formatter, which, new_ft, label)
  local existing = state.choices(bufnr)[which] or {}
  local saved = state.set(bufnr, which, { formatter = formatter, filetype = new_ft or existing.filetype })
  if saved then
    state.register_filetypes()
    info(
      ("%s -> %s (saved in %s)"):format(
        model.quote(formatter),
        label:lower(),
        vim.fn.fnamemodify(state.file_for(bufnr, which), ":~")
      )
    )
  end
  if new_ft then
    vim.bo[bufnr].filetype = new_ft
  end
  apply(bufnr, formatter)
  if saved then
    local lines =
      model.wrap(("Detected filetype incorrect? %s to pick another formatter."):format(how_to_pick_again()), 60)
    table.insert(lines, 1, "Formatter saved")
    ui.toast(lines, { timeout_ms = config.get().toast_ms })
  end
end

--- [y/N] gate in front of a choice for files that already have a formatter
--- or a filetype, picked earlier or detected. A choice that changes neither is
--- refused with an error notice and nothing is saved. Runs `done` straight
--- away for a file nothing is known about.
local function confirm_change(bufnr, formatter, new_ft, which, done)
  local current, from = current_for(bufnr, which)
  local verdict = model.confirm_change {
    path = buf_path(bufnr),
    ft = vim.bo[bufnr].filetype,
    scope = which,
    formatter = formatter,
    new_ft = new_ft,
    current = current,
    from = from,
    how_again = how_to_pick_again(),
  }
  if verdict.kind == "free" then
    return done()
  elseif verdict.kind == "refused" then
    return ui.notice(table.concat(verdict.lines, "\n"), verdict.title, "error")
  end
  ui.confirm {
    title = verdict.title,
    message = verdict.message,
    question = "Are you sure you want to change this?",
    no = verdict.no,
    yes = verdict.yes,
    on_yes = done,
    on_no = function()
      info "kept the current formatter, nothing saved"
    end,
  }
end

--- Second question: remember the choice for this file, for every file with
--- the same name, for this extension in this repo, or for the filetype.
--- Default (first row) is this file only. Nothing is saved until the
--- highlight question and the [y/N] gate are answered. `back` reopens the
--- formatter list; q aborts.
local function ask_scope(bufnr, formatter, languages, back)
  local path = buf_path(bufnr)
  if not path then
    apply(bufnr, formatter) -- unnamed buffer: nothing to remember
    return
  end
  local root, in_repo = scope.ext_root(path)
  local rows = model.scope_rows { path = path, filetype = vim.bo[bufnr].filetype, root = root, in_repo = in_repo }

  local function reopen()
    ask_scope(bufnr, formatter, languages, back)
  end
  ui.list(nav_spec({
    id = "scope",
    title = formatter == NONE and "Don't format..." or ("Use `%s` for..."):format(formatter),
    groups = { { title = "Apply to", items = rows } },
    footer = {
      "Change this later:",
      "  • " .. how_to_pick_again() .. " to pick another formatter for the current file",
      "  • c in that menu to clear the saved choices for this file",
      "  • :FormatterPicker forget to drop the saved choices (formatter and highlighting) for this file",
      "  • :FormatterPicker ask to turn the prompt back on after Ctrl+q",
      "Folder choices are saved in that folder's .nvim.lua ('exrc'), the rest in",
      "  " .. vim.fn.fnamemodify(state.global_file(), ":~"),
    },
    on_select = function(item, close)
      close()
      ask_highlight(bufnr, formatter, languages, item.id, function(new_ft)
        confirm_change(bufnr, formatter, new_ft, item.id, function()
          save_choice(bufnr, formatter, item.id, new_ft, item.label)
        end)
      end, reopen)
    end,
  }, back))
end

--- Drop every saved choice (formatter and highlighting) that covers this
--- buffer (see state.forget). vim.filetype.add has no remove, so highlighting
--- already registered this session stays until Neovim restarts.
--- @return boolean saved
local function forget(bufnr)
  if not state.forget(bufnr) then
    return false
  end
  state.register_filetypes()
  asked[bufnr] = nil
  return true
end

local open_menu, open_window

--- The "c: clear saved choice" key, only when the picker saved something here.
local function clear_key(bufnr, opts, saved)
  return {
    key = "c",
    desc = "clear saved choice",
    fn = function(_, close)
      close()
      local message = { { text = "Clear these saved choices for this file?", level = "warn" } }
      for _, line in ipairs(saved) do
        message[#message + 1] = "• " .. line
      end
      message[#message + 1] = ""
      message[#message + 1] = {
        text = "Formatting goes back to autodetection now. Highlighting already applied stays "
          .. "until you restart Neovim.",
        level = "info",
      }
      ui.confirm {
        title = "Clear saved choice?",
        message = message,
        question = "Clear them?",
        no = "No, keep them",
        yes = ("Yes, clear %d saved choice%s"):format(#saved, #saved == 1 and "" or "s"),
        danger = true,
        on_yes = function()
          if forget(bufnr) then
            info("cleared saved choices for " .. vim.fs.basename(buf_path(bufnr) or ""))
            open_menu(bufnr, opts)
          end
        end,
        on_no = function()
          open_menu(bufnr, opts)
        end,
      }
    end,
  }
end

--- @param bufnr integer
--- @param opts { header: table[]|nil }
function open_menu(bufnr, opts)
  if ui.renderer() == "opentui" and require("formatter-picker.window").supported() then
    return open_window(bufnr, opts)
  end
  local items = mason_formatters()
  if #items == 0 then
    vim.notify("formatter-picker: no Mason-installed formatters conform can use (try :Mason)", vim.log.levels.WARN)
    return
  end

  local path, ft = buf_path(bufnr), vim.bo[bufnr].filetype
  local current, from = current_for(bufnr, scope.FILE)
  local header = model.already_known_note(path, ft, current, from)
  vim.list_extend(header, opts.header or {})

  local saved = model.saved_lines(
    model.scope_names(path, ft),
    state.saved_by_scope(bufnr, "formatter"),
    state.saved_by_scope(bufnr, "filetype")
  )
  local groups = { model.none_group(vim.tbl_contains(current, NONE)) }
  vim.list_extend(groups, model.group_items(items, ft, current))

  ui.list {
    id = "formatters",
    search = true,
    title = "Pick a formatter",
    header = header,
    keys = #saved > 0 and { clear_key(bufnr, opts, saved) } or nil,
    groups = groups,
    on_select = function(item, close)
      close()
      ask_scope(bufnr, item.id, item.languages, function()
        open_menu(bufnr, opts)
      end)
    end,
  }
end

--- The one-window picker (window.lua): the same questions and saves as the chained menus, with
--- the scope chosen in the window instead of a menu of its own.
--- @param bufnr integer
--- @param opts { header: table[]|nil }
function open_window(bufnr, opts)
  local window = require "formatter-picker.window"
  local items = mason_formatters()
  if #items == 0 then
    vim.notify("formatter-picker: no Mason-installed formatters conform can use (try :Mason)", vim.log.levels.WARN)
    return
  end
  local path, ft = buf_path(bufnr), vim.bo[bufnr].filetype
  local scopes
  if path then
    local root, in_repo = scope.ext_root(path)
    scopes = model.scope_rows { path = path, filetype = ft, root = root, in_repo = in_repo }
  end
  local function label_of(which)
    for _, row in ipairs(scopes or {}) do
      if row.id == which then
        return row.label
      end
    end
    return which
  end
  local function reopen()
    open_menu(bufnr, opts)
  end
  local installable = mason_formatters(true)
  local session = require "formatter-picker.session"
  session.begin()
  local closed = false
  local now, from = current_for(bufnr, scope.FILE)
  local intro = model.already_known_note(path, ft, now, from)
  vim.list_extend(intro, opts.header or {})
  for i, line in ipairs(intro) do
    intro[i] = type(line) == "table" and line.text or line
  end
  local win = window.open {
    bufnr = bufnr,
    ft = ft,
    id = "formatter-picker.window",
    title = "Pick a formatter",
    intro = #intro > 0 and intro or nil,
    items = items,
    installable = installable,
    none_id = NONE,
    scopes = scopes,
    reopen = reopen,
    on_close = function()
      if not closed then
        closed = true
        session.finish()
      end
    end,
    current = function(which)
      return (current_for(bufnr, which or scope.FILE))
    end,
    saved = function(which)
      return which and state.saved_by_scope(bufnr, "formatter")[which] or nil
    end,
    preview = function(formatter, cb)
      require("formatter-picker.dryrun").run(bufnr, formatter, cb)
    end,
    fos = require "formatter-picker.fos",
    choose = function(item, which)
      if not path then
        return apply(bufnr, item.id) -- unnamed buffer: nothing to remember
      end
      ask_highlight(bufnr, item.id, item.languages, which, function(new_ft)
        confirm_change(bufnr, item.id, new_ft, which, function()
          save_choice(bufnr, item.id, which, new_ft, label_of(which))
        end)
      end, reopen)
    end,
    clear = function(which)
      local had = which
        and (state.saved_by_scope(bufnr, "formatter")[which] or state.saved_by_scope(bufnr, "filetype")[which])
      if not had then
        info("nothing saved at this scope: " .. label_of(which or ""):lower())
        return reopen()
      end
      ui.confirm {
        title = "Clear saved choice?",
        message = {
          { text = ("Clear the choice saved for: %s"):format(label_of(which)), level = "warn" },
          "Formatting goes back to autodetection there. Highlighting already applied stays until you restart Neovim.",
        },
        question = "Clear it?",
        no = "No, keep it",
        yes = "Yes, clear it",
        danger = true,
        on_yes = function()
          if state.set(bufnr, which, nil) then
            state.register_filetypes()
            asked[bufnr] = nil
            info("cleared the saved choice for " .. label_of(which))
          end
          reopen()
        end,
        on_no = reopen,
      }
    end,
    install = function(item)
      local ok, registry = pcall(require, "mason-registry")
      local pkg = ok and select(2, pcall(registry.get_package, item.package or item.id))
      if not (pkg and type(pkg) == "table" and pkg.install) then
        return ui.say(
          "formatter-picker: Mason has no package " .. model.quote(item.package or item.id),
          vim.log.levels.WARN
        )
      end
      info("installing " .. model.quote(item.package or item.id) .. " through Mason...")
      local started, handle = pcall(pkg.install, pkg)
      if started and type(handle) == "table" and handle.once then
        handle:once("closed", function()
          vim.schedule(function()
            info(model.quote(item.package or item.id) .. " installed")
            reopen()
          end)
        end)
      else
        ui.say("formatter-picker: could not start the Mason install", vim.log.levels.WARN)
      end
    end,
  }
  if not win and not closed then
    closed = true
    session.finish()
  end
end

-- ── entry points ────────────────────────────────────────────────────────────

--- Format-on-save found nothing to run: say so (yellow), ask whether to choose
--- a formatter, and open the list only if the answer is yes. Asks at most once
--- per buffer per session and never when "never ask" is saved.
function M.prompt(bufnr)
  if asked[bufnr] or M.never_ask() then
    return
  end
  asked[bufnr] = true
  local ft = vim.bo[bufnr].filetype
  local reason = ft == "" and "Could not determine the filetype, so autoformat failed."
    or ("No formatter for filetype `%s`, so autoformat failed."):format(ft)
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    if ui.core_confirm() then
      return ui.choose {
        title = "No formatter",
        level = "warn",
        lines = { reason, "", "Choose a Mason-installed formatter now?" },
        choices = {
          { key = "y", label = "Yes, show the formatter list", default = true },
          { key = "n", label = "Not now" },
          { key = "a", label = "Never ask again" },
        },
        on_choice = function(key)
          if key == "y" then
            open_menu(bufnr, { header = { "Choose a Mason-installed formatter:" } })
          elseif key == "a" and state.set_never_ask(true) then
            info "won't ask again (`:FormatterPicker ask` re-enables)"
          end
        end,
      }
    end
    ui.list {
      id = "prompt",
      title = "No formatter",
      header = { { text = reason, level = "warn" } },
      groups = {
        {
          title = "Choose a Mason-installed formatter now?",
          hide_count = true,
          items = {
            { id = "yes", label = "Yes, show the formatter list" },
            { id = "no", label = "Not now" },
          },
        },
      },
      keys = {
        {
          key = "<C-q>",
          desc = "never ask again",
          fn = function(_, close)
            close()
            if state.set_never_ask(true) then
              info "won't ask again (`:FormatterPicker ask` re-enables)"
            end
          end,
        },
      },
      on_select = function(item, close)
        close()
        if item.id == "yes" then
          open_menu(bufnr, { header = { "Choose a Mason-installed formatter:" } })
        end
      end,
    }
  end)
end

--- Switch the formatter for a buffer (default: the current one) on demand.
--- @param bufnr integer|nil
function M.pick(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  open_menu(bufnr, { header = { "Choose a Mason-installed formatter:" } })
end

--- Drop the saved choices for a buffer and say so.
--- @param bufnr integer|nil
function M.forget(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local path = buf_path(bufnr)
  if not path then
    return vim.notify("formatter-picker: buffer has no file name", vim.log.levels.WARN)
  end
  if forget(bufnr) then
    info("forgot saved formatter for " .. vim.fs.basename(path))
  end
end

--- Turn the format-on-save prompt back on.
function M.ask_again()
  if state.set_never_ask(false) then
    info "will ask again"
  end
end

return M
