--- Best-effort filetype for a buffer, narrowed to the filetypes one formatter
--- handles. Used by formatter-picker for files with no extension.
---
--- Four stages, each a fallback for the one before. Each keeps only the
--- candidates it agrees with and stops as soon as one is left:
---   1. Neovim's own detection (vim.filetype.match: name, shebang, contents).
---   2. Tree-sitter: parse a sample with every candidate's parser (async, all
---      at once) and keep the ones with the fewest syntax errors. Grammars
---      that accept any prose (markdown, html) only count when nothing
---      stricter parsed clean.
---   3. Formatter dry run: format the sample as each remaining candidate, at
---      most MAX_JOBS in parallel, and keep the ones the formatter accepts.
---      A formatter run on its own format changes little (mostly whitespace),
---      so the one that changed the fewest non-space characters, then the
---      fewest characters, wins when it is a clear winner.
---   4. plenary.nvim (file name, shebang, modeline).
---
--- The sample is the first MAX_LINES lines, cut back to the last blank line so
--- a construct is less likely to be cut in half. When the file was cut,
--- Tree-sitter errors on the sample's last line are ignored, and a dry run
--- that every candidate fails is ignored too (the cut probably broke it).
local M = {}

M.MAX_LINES = 300
M.MAX_JOBS = 4
M.TIMEOUT_MS = 2500

---@class FiletypeGuess
---@field guess string|nil the filetype, when one stage settled it
---@field source string|nil "formatter"|"neovim"|"tree-sitter"|"dry-run"|"plenary"
---@field plenary string|nil plenary's answer, even when it was not used
---@field likely string[] candidates left when nothing settled it, most likely first

-- plenary's extension table turned around (sh -> "sh", python -> "py"), plus
-- the common ones it lacks.
local plenary_exts
local KNOWN_EXTS = {
  javascript = "js",
  javascriptreact = "jsx",
  typescript = "ts",
  typescriptreact = "tsx",
  markdown = "md",
}

--- How well `ext` names filetype `ft`: the filetype itself, then a prefix of
--- it (py), then its letters in order from the first one (js), then anything.
local function ext_rank(ext, ft)
  if ext == ft then
    return 0
  elseif ft:sub(1, #ext) == ext then
    return 1
  elseif
    ext:sub(1, 1) == ft:sub(1, 1) and ft:match(ext:gsub(".", function(c)
      return vim.pesc(c) .. ".-"
    end))
  then
    return 2
  end
  return 3
end

--- The extension plenary.nvim knows for a filetype, else the filetype itself.
---@param ft string
---@return string
function M.ext_for(ft)
  if KNOWN_EXTS[ft] then
    return KNOWN_EXTS[ft]
  end
  if not plenary_exts then
    plenary_exts = {}
    pcall(require, "plenary.filetype") -- puts plenary on the runtimepath
    for _, file in ipairs(vim.api.nvim_get_runtime_file("data/plenary/filetypes/*.lua", true)) do
      local ok, data = pcall(dofile, file)
      for ext, f in pairs(ok and type(data) == "table" and data.extension or {}) do
        local cur = plenary_exts[f]
        local better = not cur
        if cur then
          local a, b = ext_rank(ext, f), ext_rank(cur, f)
          better = a < b or (a == b and (#ext < #cur or (#ext == #cur and ext < cur)))
        end
        if better then
          plenary_exts[f] = ext
        end
      end
    end
  end
  return plenary_exts[ft] or ft
end

--- First MAX_LINES lines, cut back to the last blank line when the file is longer.
---@return string[] lines
---@return boolean truncated
local function sample(bufnr)
  local count = vim.api.nvim_buf_line_count(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, M.MAX_LINES, false)
  if count <= M.MAX_LINES then
    return lines, false
  end
  for i = #lines, math.floor(#lines / 2), -1 do
    if lines[i]:match "^%s*$" then
      return vim.list_slice(lines, 1, i - 1), true
    end
  end
  return lines, true
end

--- Syntax errors in a tree: ERROR and MISSING nodes, skipping those that start
--- on or after `ignore_from` (0-based row).
local function count_errors(node, ignore_from)
  if not node:has_error() then
    return 0
  end
  local n = (node:type() == "ERROR" or node:missing()) and node:start() < ignore_from and 1 or 0
  for child in node:iter_children() do
    n = n + count_errors(child, ignore_from)
  end
  return n
end

-- Prose no real format accepts. A grammar that reads both without an error
-- (markdown, html, vim, properties) reads almost anything, so its clean
-- parse is weak evidence: it only counts when nothing stricter parsed clean.
local PROBES = {
  "The quick brown fox: jumps over: the lazy dog.\n\tit said { hello [there\n",
  "Hello there, this is plain prose: it has no syntax at all.\nSecond line: with words (and a parenthesis\n",
}
local permissive_cache = {}

---@return boolean
local function permissive(lang)
  if permissive_cache[lang] == nil then
    permissive_cache[lang] = true
    for _, probe in ipairs(PROBES) do
      local ok, trees = pcall(function()
        return vim.treesitter.get_string_parser(probe, lang):parse()
      end)
      if not ok or not trees[1] or trees[1]:root():has_error() then
        permissive_cache[lang] = false
        break
      end
    end
  end
  return permissive_cache[lang]
end

--- Stage 2. Calls back with the candidates whose parser found the fewest
--- errors, or nil when Tree-sitter could not narrow anything down.
local function by_treesitter(cands, lines, truncated, done)
  local by_lang, langs = {}, {}
  for _, ft in ipairs(cands) do
    local lang = vim.treesitter.language.get_lang(ft) or ft
    local ok, added = pcall(vim.treesitter.language.add, lang)
    if ok and added then
      if not by_lang[lang] then
        by_lang[lang] = {}
        langs[#langs + 1] = lang
      end
      table.insert(by_lang[lang], ft)
    end
  end
  if #langs == 0 then
    return done(nil)
  end

  local text = table.concat(lines, "\n")
  local ignore_from = truncated and #lines - 1 or math.huge
  local errors, pending, finished = {}, #langs, false
  local function settle()
    if finished then
      return
    end
    finished = true
    local best = math.huge
    for _, n in pairs(errors) do
      best = math.min(best, n)
    end
    local strict_clean = false
    for lang, n in pairs(errors) do
      if n == best and not permissive(lang) then
        strict_clean = true
      end
    end
    local keep, beaten = {}, false
    for _, lang in ipairs(langs) do
      if errors[lang] == best and not (strict_clean and permissive(lang)) then
        vim.list_extend(keep, by_lang[lang])
      else
        beaten = true
      end
    end
    -- Tree-sitter says nothing about candidates it has no parser for.
    for _, ft in ipairs(cands) do
      local lang = vim.treesitter.language.get_lang(ft) or ft
      if not by_lang[lang] then
        keep[#keep + 1] = ft
      end
    end
    done(beaten and keep or nil)
  end

  for _, lang in ipairs(langs) do
    local ok = pcall(function()
      vim.treesitter.get_string_parser(text, lang):parse(true, function(err, trees)
        errors[lang] = (not err and trees and trees[1]) and count_errors(trees[1]:root(), ignore_from) or math.huge
        pending = pending - 1
        if pending == 0 then
          settle()
        end
      end)
    end)
    if not ok then
      errors[lang] = math.huge
      pending = pending - 1
    end
  end
  if pending == 0 then
    settle()
  end
  vim.defer_fn(settle, M.TIMEOUT_MS)
end

--- Characters a diff of `a` against `b` touches (one character per diff line).
local function char_changes(a, b)
  local split = function(text)
    return (text:gsub(".", "%0\n"))
  end
  local n = 0
  for _, h in ipairs(vim.text.diff(split(a), split(b), { result_type = "indices" }) or {}) do
    n = n + math.max(h[2], h[4])
  end
  return n
end

--- Format `lines` as filetype `ft` in a hidden scratch buffer. Autocommands
--- are off while it is set up, so no LSP or plugin attaches to it.
local function dry_run_one(formatter, ft, lines, done)
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  local buf = vim.api.nvim_create_buf(false, true)
  local ok = pcall(function()
    vim.api.nvim_buf_set_name(buf, ("%s/sample.%s"):format(vim.fn.tempname(), M.ext_for(ft)))
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = ft
    vim.b[buf].filetype_guess_dry_run = true
  end)
  vim.o.eventignore = ei
  local function finish(accepted)
    local change
    if accepted and vim.api.nvim_buf_is_valid(buf) then
      local after = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      local before = table.concat(lines, "\n")
      local strip = function(text)
        return (text:gsub("%s+", ""))
      end
      change = char_changes(strip(before), strip(after)) * 100000 + char_changes(before, after)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      local saved = vim.o.eventignore
      vim.o.eventignore = "all"
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
      vim.o.eventignore = saved
    end
    done(accepted, change)
  end
  if not ok then
    return finish(false)
  end
  local called = false
  local started = pcall(require("conform").format, {
    bufnr = buf,
    formatters = { formatter },
    async = true,
    quiet = true,
    timeout_ms = M.TIMEOUT_MS,
  }, function(err)
    if not called then
      called = true
      finish(err == nil)
    end
  end)
  if not started then
    finish(false)
  end
end

--- Stage 3. Calls back with the candidates the formatter accepted, least
--- changed first, and whether the first is a clear winner; or nil when the
--- dry run could not narrow anything down.
local function by_dry_run(formatter, cands, lines, truncated, done)
  local change, queue, left = {}, vim.list_slice(cands), #cands
  local finished = false
  local function settle()
    if finished then
      return
    end
    finished = true
    local keep = vim.tbl_filter(function(ft)
      return change[ft] ~= nil
    end, cands)
    if #keep == 0 and truncated then
      return done(nil)
    end
    table.sort(keep, function(a, b)
      if change[a] ~= change[b] then
        return change[a] < change[b]
      end
      return a < b
    end)
    local clear = #keep == 1 or (#keep > 1 and change[keep[1]] < change[keep[2]])
    if #keep == #cands and not clear then
      return done(nil)
    end
    done(keep, clear)
  end
  local function next_job()
    local ft = table.remove(queue, 1)
    if not ft then
      return
    end
    dry_run_one(formatter, ft, lines, function(accepted, score)
      change[ft] = accepted and score or nil
      left = left - 1
      if left == 0 then
        settle()
      else
        next_job()
      end
    end)
  end
  if #queue == 0 then
    return done(nil)
  end
  for _ = 1, math.min(M.MAX_JOBS, #queue) do
    next_job()
  end
  vim.defer_fn(settle, M.TIMEOUT_MS * 2)
end

--- Guess the filetype of `bufnr` among `fts` (the filetypes `formatter`
--- handles). Calls `done(result)` once, on the main loop.
---@param bufnr integer
---@param formatter string
---@param fts string[]
---@param opts { norm: (fun(ft: string): string)|nil }|nil norm maps another tool's name to a Neovim filetype
---@param done fun(result: FiletypeGuess)
function M.guess(bufnr, formatter, fts, opts, done)
  opts = opts or {}
  local norm = function(ft)
    if not ft or ft == "" then
      return nil
    end
    return opts.norm and opts.norm(ft) or ft
  end
  local path = vim.api.nvim_buf_get_name(bufnr)
  local plenary_ft
  local ok, plenary = pcall(require, "plenary.filetype")
  if ok and path ~= "" then
    local detected_ok, ft = pcall(plenary.detect, path, {})
    plenary_ft = detected_ok and norm(ft) or nil
  end

  local result = { plenary = plenary_ft, likely = {} }
  local function finish(ft, source, left)
    result.guess, result.source = ft, source
    if not ft then
      result.likely = left or {}
    end
    vim.schedule(function()
      done(result)
    end)
  end

  local cands = vim.list_slice(fts)
  local function contains(list, ft)
    return ft and vim.tbl_contains(list, ft)
  end
  if #cands == 1 then
    return finish(cands[1], "formatter")
  end

  -- 1. Neovim
  local matched_ok, matched = pcall(vim.filetype.match, { buf = bufnr })
  for _, ft in ipairs { norm(vim.bo[bufnr].filetype), matched_ok and norm(matched) or nil } do
    if contains(cands, ft) then
      return finish(ft, "neovim")
    end
  end

  local lines, truncated = sample(bufnr)
  local function last_resort(left)
    -- 4. plenary
    if contains(left, plenary_ft) then
      return finish(plenary_ft, "plenary")
    end
    finish(nil, nil, #left < #fts and left or {})
  end

  -- 2. Tree-sitter
  by_treesitter(cands, lines, truncated, function(kept)
    cands = kept or cands
    if #cands == 1 then
      return finish(cands[1], "tree-sitter")
    end
    -- 3. formatter dry run
    by_dry_run(formatter, cands, lines, truncated, function(accepted, clear)
      cands = accepted or cands
      if #cands == 1 or clear then
        return finish(cands[1], "dry-run")
      end
      last_resort(cands)
    end)
  end)
end

return M
