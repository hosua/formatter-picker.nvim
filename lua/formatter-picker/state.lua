--- Where the picker saves choices, and which saved choice applies to a buffer.
---
--- Choices tied to a folder go in a managed block of that folder's
--- `.nvim.lua`, the project config file Neovim's 'exrc' runs (`:h exrc`):
---   * this file only              -> .nvim.lua next to it,      files[<name>]
---   * no-extension files, folder  -> .nvim.lua in that folder,  noext
---   * *.ext files in this repo    -> .nvim.lua at the git root (else the folder), exts[<ext>]
--- The rest go in the choices file (`choices_file` option; the owner's config
--- points it at a tracked file so git carries it to every machine):
--- names[<name>], noext, exts[<ext>] (old global extension choices),
--- fts[<filetype>], never_ask.
---
--- Every choice is { formatter = "shfmt", filetype = "sh" }; either may be
--- missing. formatter = "none" means do not format.
---
--- 'exrc' only runs the .nvim.lua files of the start directory and its
--- parents. For a buffer anywhere else this module reads the block itself:
--- only from files on Neovim's :trust list, and only the block's table
--- (loaded with an empty environment), never the rest of the file.
---
--- The old stdpath("data")/formatter-picker/state.json is moved into these
--- files once by `migrate()` and renamed to state.json.migrated.
local exrc = require "formatter-picker.exrc"
local scope = require "formatter-picker.scope"
local serialize = require "formatter-picker.serialize"

local S = {}

S.EXRC = exrc.FILE
S.OLD_STATE = vim.fn.stdpath "data" .. "/formatter-picker/state.json"

--- The file for the choices that are not tied to a folder.
--- @return string
function S.global_file()
  return require("formatter-picker.config").get().choices_file
end

local read_all, write_all = exrc.read, exrc.write_atomic

-- ── folder files (.nvim.lua) ────────────────────────────────────────────────

local folders = {} -- dir -> { stamp = string|false, rules = table|nil }
local warned = {} -- file -> true: "not trusted" said once per session

local function stamp(st)
  return st and (st.mtime.sec .. "." .. st.mtime.nsec .. "." .. st.size) or false
end

--- Choices from a folder's .nvim.lua become visible to filetype detection:
--- file choices go into the exact-path filename table, which runs before
--- Neovim's own name matches (so ~/.bashrc can be pinned too).
local function register_files(dir, rules)
  local filename = {}
  for name, choice in pairs(rules.files or {}) do
    if choice.filetype then
      filename[dir .. "/" .. name] = choice.filetype
    end
  end
  if not vim.tbl_isempty(filename) then
    vim.filetype.add { filename = filename }
  end
end

--- The rules saved for `dir` (cached until the file changes), or nil.
--- @param dir string
--- @return table|nil
function S.folder(dir)
  local file = dir .. "/" .. S.EXRC
  local st = vim.uv.fs_stat(file)
  local cached = folders[dir]
  if cached and cached.stamp == stamp(st) then
    return cached.rules
  end
  local rules
  local content = st and read_all(file)
  if content and content:find(exrc.BEGIN, 1, true) then
    if exrc.trusted(file, content) then
      rules = exrc.parse(content)
    elseif not warned[file] then
      warned[file] = true
      vim.schedule(function()
        vim.notify(
          ("formatter-picker: %s has saved formatter choices but is not trusted; open it and run :trust"):format(
            vim.fn.fnamemodify(file, ":~")
          ),
          vim.log.levels.WARN
        )
      end)
    end
  end
  folders[dir] = { stamp = stamp(st), rules = rules }
  if rules then
    register_files(dir, rules)
  end
  return rules
end

--- Called by the managed block when 'exrc' runs a .nvim.lua (already trusted).
--- @param file string
--- @param rules table
function S.add_folder(file, rules)
  file = vim.fs.normalize(file)
  local dir = vim.fs.dirname(file)
  folders[dir] = { stamp = stamp(vim.uv.fs_stat(file)), rules = rules }
  register_files(dir, rules)
end

--- Write `rules` as the managed block of dir/.nvim.lua, keeping anything else
--- in the file. A file the picker created, or one that was trusted, is
--- trusted again after the write; any other file is left for the user to
--- review and :trust. A file left with nothing in it is removed.
--- @return boolean ok
local function write_folder(dir, rules)
  rules = serialize.prune(rules)
  local file = dir .. "/" .. S.EXRC
  local old = read_all(file)
  local was_trusted = old == nil or exrc.trusted(file, old)
  local new = exrc.replace(old, rules)

  folders[dir] = nil
  if not new:match "%S" then
    if old then
      os.remove(file)
      vim.secure.trust { action = "remove", path = file }
    end
    return true
  end
  if not write_all(file, new) then
    return false
  end
  if was_trusted then
    vim.secure.trust { action = "allow", path = file }
  else
    vim.notify(
      ("formatter-picker: saved in %s, which was not trusted before; review it and run :trust"):format(
        vim.fn.fnamemodify(file, ":~")
      ),
      vim.log.levels.WARN
    )
  end
  S.folder(dir)
  return true
end

-- ── global file ─────────────────────────────────────────────────────────────

local global_cache -- { file, stamp, data }

local function empty_globals()
  return { names = {}, exts = {}, fts = {}, noext = nil, never_ask = false }
end

--- @return table
function S.globals()
  local file = S.global_file()
  local st = vim.uv.fs_stat(file)
  if global_cache and global_cache.file == file and global_cache.stamp == stamp(st) then
    return global_cache.data
  end
  local data = empty_globals()
  if st then
    local chunk = loadfile(file)
    local ok, loaded = pcall(chunk or error)
    if ok and type(loaded) == "table" then
      data = vim.tbl_deep_extend("force", data, loaded)
    end
  end
  global_cache = { file = file, stamp = stamp(st), data = data }
  return data
end

--- @return boolean ok
local function write_globals(data)
  data = serialize.prune(vim.deepcopy(data))
  if data.never_ask == false then
    data.never_ask = nil
  end
  local content = table.concat({
    "-- Formatter and filetype choices for every folder, written by formatter-picker.nvim",
    "-- (<leader>pf / :FormatterPicker). Folder choices live in each folder's .nvim.lua",
    "-- instead. Hand edits are fine; the picker rewrites the file.",
    "return " .. serialize.serialize(data),
    "",
  }, "\n")
  global_cache = nil
  local file = S.global_file()
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  return write_all(file, content)
end

-- ── lookups ─────────────────────────────────────────────────────────────────

--- Every saved choice that covers this buffer, by scope.
--- @return table<string, table> scope -> { formatter?, filetype? }
function S.choices(bufnr)
  return scope.collect({ path = scope.buf_path(bufnr), filetype = vim.bo[bufnr].filetype }, S.folder, S.globals())
end

--- The saved `field` ("formatter" or "filetype") at each scope that has one.
--- @return table<string, string>
function S.saved_by_scope(bufnr, field)
  return scope.by_field(S.choices(bufnr), field, vim.bo[bufnr].filetype)
end

--- Where a scope's choice lives for this buffer: ("folder", dir, key path)
--- or ("global", nil, key path).
local function location(bufnr, which)
  local path = scope.buf_path(bufnr)
  local name = path and vim.fs.basename(path)
  if which == scope.FILE then
    return "folder", vim.fs.dirname(path), { "files", name }
  elseif which == scope.NOEXT_DIR then
    return "folder", vim.fs.dirname(path), { "noext" }
  elseif which == scope.EXT then
    return "folder", (scope.ext_root(path)), { "exts", scope.path_ext(path) }
  elseif which == scope.NAME then
    return "global", nil, { "names", name }
  elseif which == scope.NOEXT then
    return "global", nil, { "noext" }
  end
  return "global", nil, { "fts", vim.bo[bufnr].filetype }
end

--- Save `choice` ({ formatter?, filetype? }, or nil to remove it) at `which`.
--- @return boolean ok
function S.set(bufnr, which, choice)
  local kind, dir, keys = location(bufnr, which)
  local data = kind == "folder" and vim.deepcopy(S.folder(dir) or {}) or vim.deepcopy(S.globals())
  local t = data
  for i = 1, #keys - 1 do
    t[keys[i]] = t[keys[i]] or {}
    t = t[keys[i]]
  end
  t[keys[#keys]] = choice
  if kind == "folder" then
    return write_folder(dir, data)
  end
  return write_globals(data)
end

--- The file a scope's choice is saved in, for messages.
function S.file_for(bufnr, which)
  local kind, dir = location(bufnr, which)
  return kind == "folder" and (dir .. "/" .. S.EXRC) or S.global_file()
end

--- Remove every choice covering this buffer: its file, name, extension (the
--- nearest folder that has one, and the old global one), its folder's
--- no-extension choice, the global no-extension choice when it applies, and
--- its filetype.
--- @return boolean ok
function S.forget(bufnr)
  local ok = true
  local saved = S.choices(bufnr)
  local covers_noext = S.saved_by_scope(bufnr, "formatter")[scope.NOEXT] ~= nil
    or (saved[scope.NOEXT] and saved[scope.NOEXT].filetype == vim.bo[bufnr].filetype)
  for _, which in ipairs(scope.ORDER) do
    if saved[which] and (which ~= scope.NOEXT or covers_noext) then
      ok = S.set(bufnr, which, nil) and ok
    end
  end
  -- An extension choice may sit in a folder between the file and the repo
  -- root, or in the old global table; drop those too.
  local path = scope.buf_path(bufnr)
  local ext = path and scope.path_ext(path)
  if ext then
    for _, d in ipairs(scope.dir_and_parents(vim.fs.dirname(path))) do
      local rules = S.folder(d)
      if rules and rules.exts and rules.exts[ext] then
        local copy = vim.deepcopy(rules)
        copy.exts[ext] = nil
        ok = write_folder(d, copy) and ok
      end
    end
    local g = S.globals()
    if g.exts[ext] then
      local copy = vim.deepcopy(g)
      copy.exts[ext] = nil
      ok = write_globals(copy) and ok
    end
  end
  return ok
end

--- @return boolean
function S.never_ask()
  return S.globals().never_ask == true
end

--- @return boolean ok
function S.set_never_ask(value)
  local g = vim.deepcopy(S.globals())
  g.never_ask = value
  return write_globals(g)
end

-- ── filetype detection ──────────────────────────────────────────────────────

--- Saved filetype for a path, for vim.filetype.add's high-priority pattern:
--- this file, the folder's no-extension choice, the nearest *.ext choice.
local function folder_filetype(path)
  local dir, ext = vim.fs.dirname(path), scope.path_ext(path)
  local here = S.folder(dir)
  local file = here and here.files and here.files[vim.fs.basename(path)]
  if file and file.filetype then
    return file.filetype
  end
  if not ext then
    return here and here.noext and here.noext.filetype or nil
  end
  for _, d in ipairs(scope.dir_and_parents(dir)) do
    local rules = S.folder(d)
    local choice = rules and rules.exts and rules.exts[ext]
    if choice then
      return choice.filetype
    end
  end
end

--- Feed the saved filetypes to Neovim's filetype detection. Runs from
--- setup() before any file is opened, and again after the choices file
--- changes. Folder choices are read when a buffer is detected, so they need
--- no registration here; a BufReadPre hook loads the folder first so its
--- exact-path entries beat Neovim's own file-name matches.
function S.register_filetypes()
  local g = S.globals()
  local names, exts = {}, {}
  for name, choice in pairs(g.names) do
    names[name] = choice.filetype
  end
  for ext, choice in pairs(g.exts) do
    exts[ext] = choice.filetype
  end
  vim.filetype.add {
    filename = names,
    extension = exts,
    pattern = {
      -- Above Neovim's own patterns, extensions and contents checks.
      [".*"] = { folder_filetype, { priority = 10 } },
      -- No extension anywhere: only when Neovim has no other answer, the
      -- contents included (patterns run before the contents check).
      [".+"] = {
        function(path, bufnr)
          local global = S.globals().noext
          if not (global and global.filetype) or scope.path_ext(path) then
            return nil
          end
          if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
            local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 100, false)
            local ok, by_contents = pcall(vim.filetype.match, { contents = lines })
            if ok and by_contents then
              return nil
            end
          end
          return global.filetype
        end,
        { priority = -math.huge },
      },
    },
  }
  if not S._autocmd then
    S._autocmd = vim.api.nvim_create_autocmd("BufReadPre", {
      group = vim.api.nvim_create_augroup("formatter_picker_folders", { clear = true }),
      callback = function(args)
        local path = args.file ~= "" and vim.fn.fnamemodify(args.file, ":p")
        if path then
          S.folder(vim.fs.dirname(path))
        end
      end,
    })
  end
end

-- ── one-time move from state.json ───────────────────────────────────────────

--- Move stdpath("data")/formatter-picker/state.json into .nvim.lua files and
--- the choices file, then rename it to state.json.migrated. No-op when there
--- is nothing to move.
--- @return string[]|nil written files written, nil when nothing was moved
function S.migrate()
  local content = read_all(S.OLD_STATE)
  if not content then
    return nil
  end
  local ok, old = pcall(vim.json.decode, content)
  if not ok or type(old) ~= "table" then
    return nil
  end
  local hl = type(old.highlight) == "table" and old.highlight or {}
  local function choice(formatter, filetype)
    return (formatter or filetype) and { formatter = formatter, filetype = filetype } or nil
  end
  local function merged(a, b)
    local out = {}
    for k in pairs(vim.tbl_extend("force", {}, a or {}, b or {})) do
      out[k] = choice((a or {})[k], (b or {})[k])
    end
    return out
  end

  local g = vim.deepcopy(S.globals())
  g.never_ask = old.never_ask == true or g.never_ask
  g.names = vim.tbl_extend("keep", g.names, merged(old.names, hl.names))
  g.exts = vim.tbl_extend("keep", g.exts, merged(old.exts, hl.exts))
  g.fts = vim.tbl_extend("keep", g.fts, merged(old.fts))
  if not g.noext and (old.noext or hl.noext) then
    g.noext = choice(old.noext, hl.noext)
  end

  local by_dir = {}
  local function folder(dir)
    by_dir[dir] = by_dir[dir] or vim.deepcopy(S.folder(dir) or {})
    return by_dir[dir]
  end
  for path, c in pairs(merged(old.files, hl.files)) do
    local f = folder(vim.fs.dirname(path))
    f.files = f.files or {}
    f.files[vim.fs.basename(path)] = f.files[vim.fs.basename(path)] or c
  end
  for dir, c in pairs(merged(old.noext_dirs, hl.noext_dirs)) do
    local f = folder(dir)
    f.noext = f.noext or c
  end
  for root, exts in pairs(old.repo_exts or {}) do
    local f = folder(root)
    f.exts = vim.tbl_extend("keep", f.exts or {}, merged(exts, (hl.repo_exts or {})[root]))
  end

  local written = {}
  local all_ok = write_globals(g)
  written[#written + 1] = S.global_file()
  for dir, rules in pairs(by_dir) do
    if vim.uv.fs_stat(dir) then
      all_ok = write_folder(dir, rules) and all_ok
      written[#written + 1] = dir .. "/" .. S.EXRC
    end
  end
  if all_ok then
    os.rename(S.OLD_STATE, S.OLD_STATE .. ".migrated")
  end
  table.sort(written)
  return written
end

return S
