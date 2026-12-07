--- Everything the picker's menus show, as plain data in and plain data out:
--- row groups, header notes, the scope rows, the confirm text. No windows, no
--- editor state: the caller passes in what it read. Spec'd in tests/spec/model_spec.lua.
local scope = require "formatter-picker.scope"

local M = {}

local NONE = scope.NONE

-- Mason lists languages by name, not by Neovim filetype.
M.LANGUAGE_FILETYPES = {
  ["c#"] = "cs",
  ["c++"] = "cpp",
  bash = "sh",
  jsx = "javascriptreact",
  shell = "sh",
  tsx = "typescriptreact",
}

--- Scopes that also ask which filetype to highlight the file as.
M.HIGHLIGHT_SCOPES = {
  [scope.FILE] = true,
  [scope.NAME] = true,
  [scope.EXT] = true,
  [scope.NOEXT_DIR] = true,
  [scope.NOEXT] = true,
}

-- ── text ────────────────────────────────────────────────────────────────────

--- Word-wrap one sentence into lines no wider than `width` (default 72).
--- @param text string
--- @param width integer|nil
--- @return string[]
function M.wrap(text, width)
  width = width or 72
  local lines, line = {}, ""
  for word in text:gmatch "%S+" do
    if line ~= "" and #line + 1 + #word > width then
      lines[#lines + 1] = line
      line = word
    else
      line = line == "" and word or (line .. " " .. word)
    end
  end
  if line ~= "" then
    lines[#lines + 1] = line
  end
  return lines
end

--- One header sentence wrapped into note lines of the same level.
--- @param text string
--- @param level string|nil error|warn|ok|info, nil for grey
--- @return table[]
function M.note(text, level)
  return vim.tbl_map(function(line)
    return { text = line, level = level }
  end, M.wrap(text))
end

--- A formatter name for messages: `stylua`, or "no formatter" for NONE.
--- @param name string
--- @return string
function M.quote(name)
  return name == NONE and "no formatter" or ("`" .. name .. "`")
end

--- @param list string[]
--- @return string
function M.quote_list(list)
  return table.concat(vim.tbl_map(M.quote, list), ", ")
end

--- "picked for this file", "detected from filetype `lua`", ...
--- @param path string|nil
--- @param ft string
--- @param from string|nil the scope the choice was saved under, nil when detected
--- @return string
function M.describe_source(path, ft, from)
  path = path or ""
  local sources = {
    [scope.FILE] = "picked for this file",
    [scope.NAME] = ("picked for files named `%s`"):format(vim.fs.basename(path)),
    [scope.EXT] = ("picked for `*.%s` files"):format(scope.path_ext(path) or ""),
    [scope.NOEXT_DIR] = ("picked for files without an extension in `%s`"):format(
      vim.fn.fnamemodify(vim.fs.dirname(path), ":~")
    ),
    [scope.NOEXT] = "picked for all files without an extension",
    [scope.FT] = ("picked for filetype `%s`"):format(ft),
  }
  if from then
    return sources[from]
  end
  return ft == "" and "detected" or ("detected from filetype `%s`"):format(ft)
end

--- The name each scope's messages fill in: file name, extension, folder, filetype.
--- @param path string|nil
--- @param ft string
--- @return table<string, string|nil>
function M.scope_names(path, ft)
  return {
    [scope.FILE] = path and vim.fs.basename(path),
    [scope.NAME] = path and vim.fs.basename(path),
    [scope.EXT] = path and scope.path_ext(path),
    [scope.NOEXT_DIR] = path and vim.fn.fnamemodify(vim.fs.dirname(path), ":~"),
    [scope.NOEXT] = "",
    [scope.FT] = ft,
  }
end

-- How each scope reads in "formatter `x` for ...".
local SCOPE_TARGETS = {
  [scope.FILE] = "this file",
  [scope.NAME] = "every file named `%s`",
  [scope.EXT] = "`*.%s` files in this repo",
  [scope.NOEXT_DIR] = "files without an extension in `%s`",
  [scope.NOEXT] = "files without an extension anywhere",
  [scope.FT] = "the `%s` filetype",
}

--- The saved choices that cover a buffer, one line each ("formatter
--- `stylua` for `*.lua` files in this repo"). Empty when nothing is saved.
--- @param names table<string, string|nil> from scope_names
--- @param formatters table<string, string> scope -> formatter
--- @param filetypes table<string, string> scope -> filetype
--- @return string[]
function M.saved_lines(names, formatters, filetypes)
  local lines = {}
  for _, kind in ipairs {
    { "formatter", formatters },
    { "highlighting as", filetypes },
  } do
    for _, which in ipairs(scope.ORDER) do
      local value = kind[2][which]
      if value then
        lines[#lines + 1] = ("%s `%s` for %s"):format(kind[1], value, SCOPE_TARGETS[which]:format(names[which] or ""))
      end
    end
  end
  return lines
end

--- Warning above the formatter list when the file already formats with
--- something, picked earlier or detected from its filetype.
--- @return table[]
function M.already_known_note(path, ft, current, from)
  if #current == 0 then
    return {}
  end
  local name = path and ("`%s`"):format(vim.fs.basename(path)) or "This buffer"
  local text = ft == "" and name or (name .. (" is filetype `%s` and"):format(ft))
  if current[1] == NONE then
    text = text
      .. (" is set to no formatter (%s), so saving does not format it."):format(M.describe_source(path, ft, from))
  else
    text = text .. (" already formats with %s (%s)."):format(M.quote_list(current), M.describe_source(path, ft, from))
  end
  local lines = M.note(text, "warn")
  lines[#lines + 1] = ""
  return lines
end

-- ── formatter list ──────────────────────────────────────────────────────────

--- Mason-installed formatter packages that conform knows, as menu items.
--- A package matches a conform formatter by package name or by the binary the
--- package installs (`ruff` installs `ruff`, conform calls it `ruff_format`).
--- @param packages { name: string, spec: table|nil }[] installed Mason packages
--- @param by_command table<string, string[]> binary name -> conform formatter names
--- @return table[] items { id, label, hint, languages }
function M.mason_items(packages, by_command)
  local items, seen = {}, {}
  for _, pkg in ipairs(packages) do
    local spec = pkg.spec or {}
    if vim.tbl_contains(spec.categories or {}, "Formatter") then
      local names = vim.deepcopy(by_command[pkg.name] or {})
      for bin in pairs(spec.bin or {}) do
        vim.list_extend(names, by_command[bin] or {})
      end
      local languages = vim.tbl_map(string.lower, spec.languages or {})
      for _, name in ipairs(names) do
        if not seen[name] then
          seen[name] = true
          items[#items + 1] = {
            id = name,
            package = pkg.name,
            label = name == pkg.name and name or ("%s  %s"):format(name, pkg.name),
            hint = #languages > 0 and ("keywords: " .. table.concat(languages, ", ")) or nil,
            languages = languages,
          }
        end
      end
    end
  end
  table.sort(items, function(a, b)
    return a.id < b.id
  end)
  return items
end

--- Split items into "matches this filetype" and "everything else" groups.
--- The formatters already in use get the check icon and a green label.
--- @param items table[]
--- @param ft string
--- @param current string[]
--- @return table[] groups
function M.group_items(items, ft, current)
  local match, other = {}, {}
  for _, item in ipairs(items) do
    item.mark = vim.tbl_contains(current, item.id)
    item.level = item.mark and "ok" or nil
    if ft ~= "" and vim.tbl_contains(item.languages, ft) then
      match[#match + 1] = item
    else
      other[#other + 1] = item
    end
  end
  local groups = {}
  if #match > 0 then
    groups[#groups + 1] = { title = ("Matches filetype `%s`"):format(ft), items = match }
  end
  if #other > 0 then
    groups[#groups + 1] =
      { title = #match > 0 and "Other Mason formatters" or "Installed Mason formatters", items = other }
  end
  return groups
end

--- The "Don't format" group in front of the formatter groups.
--- @param off boolean is "no formatter" the current choice
--- @return table
function M.none_group(off)
  return {
    title = "Don't format",
    hide_count = true,
    items = {
      {
        id = NONE,
        label = "No formatter",
        hint = "format-on-save skips it, e.g. COMMIT_EDITMSG",
        languages = {},
        mark = off,
        level = off and "ok" or nil,
      },
    },
  }
end

--- Filetypes a formatter handles: the ones conform maps to it, the languages
--- its Mason package lists (when Neovim knows them as filetypes), and for
--- prettier every filetype we have a parser for.
--- @param formatter string
--- @param languages string[]|nil
--- @param known string[] every filetype Neovim knows
--- @param by_ft table<string, any> conform's formatters_by_ft
--- @param prettier_fts string[] filetypes prettier has a parser for
--- @return string[]
function M.formatter_filetypes(formatter, languages, known, by_ft, prettier_fts)
  local known_set = {}
  for _, ft in ipairs(known) do
    known_set[ft] = true
  end
  local seen, out = {}, {}
  local function add(ft)
    if ft and not seen[ft] then
      seen[ft] = true
      out[#out + 1] = ft
    end
  end
  for ft, list in pairs(by_ft) do
    if type(list) == "table" and vim.tbl_contains(list, formatter) then
      add(ft)
    end
  end
  for _, lang in ipairs(languages or {}) do
    local ft = M.LANGUAGE_FILETYPES[lang] or lang
    if known_set[ft] then
      add(ft)
    end
  end
  if formatter == "prettier" or formatter == "prettierd" then
    for _, ft in ipairs(prettier_fts) do
      add(ft)
    end
  end
  table.sort(out)
  return out
end

-- ── scope question ──────────────────────────────────────────────────────────

--- The rows of the "Apply to" group. A file with an extension gets a *.<ext>
--- row; one without gets "no extension in this folder" and "no extension
--- anywhere" instead. A buffer with no filetype gets no filetype row.
--- @param file { path: string, filetype: string, root: string, in_repo: boolean }
--- @return table[]
function M.scope_rows(file)
  local path, ft = file.path, file.filetype
  local basename = vim.fs.basename(path)
  local ext = scope.path_ext(path)
  local rows = {
    { id = scope.FILE, label = "This file only", hint = vim.fn.fnamemodify(path, ":~") },
    { id = scope.NAME, label = ("All files named `%s`"):format(basename), hint = "any directory" },
  }
  if ext then
    local where = file.in_repo and "this repo" or "this directory"
    local hint = file.in_repo and vim.fn.fnamemodify(file.root, ":~")
      or ("no git repo, so %s only"):format(vim.fn.fnamemodify(file.root, ":~"))
    rows[#rows + 1] = { id = scope.EXT, label = ("All `*.%s` files in %s"):format(ext, where), hint = hint }
  else
    rows[#rows + 1] = {
      id = scope.NOEXT_DIR,
      label = "All files without an extension in this folder",
      hint = vim.fn.fnamemodify(vim.fs.dirname(path), ":~") .. ", wins over the global one",
    }
    rows[#rows + 1] = {
      id = scope.NOEXT,
      label = "All files without an extension",
      hint = "any folder, only files Neovim can't identify" .. (ft ~= "" and ("; this one is `%s`"):format(ft) or ""),
    }
  end
  if ft ~= "" then
    rows[#rows + 1] = { id = scope.FT, label = ("All `%s` files"):format(ft), hint = "filetype, any extension" }
  end
  return rows
end

-- ── confirm text ────────────────────────────────────────────────────────────

-- Who "already uses" the old formatter, per scope.
local CONFIRM_SUBJECTS = {
  [scope.FILE] = "The file `%s` is",
  [scope.NAME] = "Files named `%s` are",
  [scope.EXT] = "The extension `*.%s` is",
  [scope.NOEXT_DIR] = "Files without an extension in `%s` are",
  [scope.NOEXT] = "Files without an extension are",
  [scope.FT] = "The filetype `%s` is",
}

-- Extension and filetype wide changes are better made in the config itself.
local CONFIG_ADVICE = {
  [scope.EXT] = "It is usually a better idea to edit your configs directly if you are changing the "
    .. "formatter/filetype for an extension (conform's formatters_by_ft, vim.filetype.add).",
  [scope.FT] = "It is usually a better idea to edit formatters_by_ft in your conform config "
    .. "if you are changing the formatter for a whole filetype.",
}

--- What the [y/N] gate or the "nothing to change" notice says. Pure.
--- @param req { path: string|nil, ft: string, scope: string, formatter: string, new_ft: string|nil, current: string[], from: string|nil, how_again: string }
--- @return { kind: "free"|"refused"|"ask", title: string|nil, lines: string[]|nil, message: table[]|nil, no: string|nil, yes: string|nil }
function M.confirm_change(req)
  local ft, current = req.ft, req.current
  if #current == 0 and ft == "" then
    return { kind = "free" }
  end
  local formatter_changes = not (#current == 1 and current[1] == req.formatter)
  local ft_changes = req.new_ft ~= nil and req.new_ft ~= ft

  local name = M.scope_names(req.path, ft)[req.scope]
  local old
  if #current > 0 then
    old = ("already using %s"):format(M.quote_list(current))
    if ft ~= "" and req.scope ~= scope.FT then
      old = old .. (" for `%s`"):format(ft)
    end
    old = old .. (" (%s)."):format(M.describe_source(req.path, ft, req.from))
  else
    old = ("already highlighted as `%s`."):format(ft)
  end
  local subject = CONFIRM_SUBJECTS[req.scope]:format(name) .. " " .. old

  if not (formatter_changes or ft_changes) then
    local lines = { ("Nothing to change: %s for `%s` is already in use."):format(M.quote(req.formatter), ft) }
    vim.list_extend(lines, M.wrap(subject))
    vim.list_extend(
      lines,
      M.wrap(
        ("Nothing was saved. Pick a different formatter or filetype, or press c in the formatter picker (%s) "):format(
          req.how_again
        ) .. "to clear a saved choice."
      )
    )
    return { kind = "refused", title = " Already set ", lines = lines }
  end

  local message = {
    { text = subject, level = "warn" },
    ("New: %s for `%s`."):format(M.quote(req.formatter), req.new_ft or (ft ~= "" and ft or "no filetype")),
  }
  if CONFIG_ADVICE[req.scope] then
    message[#message + 1] = ""
    message[#message + 1] = { text = CONFIG_ADVICE[req.scope], level = "info" }
  end
  return {
    kind = "ask",
    title = "Change formatter?",
    message = message,
    no = #current > 0 and ("No, keep %s"):format(M.quote_list(current)) or "No, keep it",
    yes = ("Yes, use %s"):format(M.quote(req.formatter))
      .. (ft_changes and (" and highlight as `%s`"):format(req.new_ft) or ""),
  }
end

-- ── filetype guess text ─────────────────────────────────────────────────────

-- Who settled the guess, as the header says it.
local GUESS_SOURCES = {
  neovim = "Neovim detected this file is a .%s file.",
  ["tree-sitter"] = "Tree-sitter parsed this file as a .%s file with the fewest errors.",
  ["dry-run"] = "A `%s` dry run fit this file best as a .%s file (accepted it, changed it least).",
  plenary = "plenary.nvim detected this file is a .%s file.",
  formatter = "`%s` only handles .%s files.",
}

--- The sentence above the guessed filetype.
--- @param formatter string
--- @param result { guess: string|nil, source: string|nil, likely: string[] }
--- @param ext_for fun(ft: string): string
--- @return string
function M.guess_note(formatter, result, ext_for)
  local confirm = "Press Enter if this is correct, otherwise choose the correct one listed below."
  if result.guess then
    local text = GUESS_SOURCES[result.source]
    if result.source == "dry-run" or result.source == "formatter" then
      text = text:format(formatter, ext_for(result.guess))
    else
      text = text:format(ext_for(result.guess))
    end
    return text .. " " .. confirm
  end
  local text = "Could not tell this file's type: Neovim, Tree-sitter, a `"
    .. formatter
    .. "` dry run"
    .. " and plenary.nvim had no single answer."
  if #result.likely > 0 then
    return text .. " The most likely ones are listed first."
  end
  return text .. " Choose the correct one below."
end

return M
