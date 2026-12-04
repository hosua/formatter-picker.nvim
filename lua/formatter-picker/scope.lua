--- Which saved choice applies to a file. A choice is saved at a scope, narrowest
--- first: this file, every file with this name, this extension, files without
--- an extension in this folder, files without one anywhere, this filetype. The
--- narrowest saved scope wins. Pure except `buf_path` and `ext_root`.
local M = {}

M.FILE = "file"
M.NAME = "name"
M.EXT = "ext"
M.NOEXT_DIR = "noext_dir"
M.NOEXT = "noext"
M.FT = "ft"
--- Narrowest first. A saved choice covers the files of every wider scope, so
--- lookups walk this list and stop at the first hit. EXT and the NOEXT scopes
--- never both apply to one file.
M.ORDER = { M.FILE, M.NAME, M.EXT, M.NOEXT_DIR, M.NOEXT, M.FT }

--- The saved "formatter" that means: do not format these files.
M.NONE = "none"

-- ── paths ───────────────────────────────────────────────────────────────────

--- @param bufnr integer
--- @return string|nil absolute path, nil for an unnamed buffer
function M.buf_path(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name ~= "" and vim.fn.fnamemodify(name, ":p") or nil
end

--- Extension of a path without the dot ("foo.tar.gz" gives "gz"), or nil for
--- names like "Makefile" or ".bashrc" that have none.
--- @param path string
--- @return string|nil
function M.path_ext(path)
  local ext = vim.fn.fnamemodify(path, ":e")
  return ext ~= "" and ext or nil
end

--- Where *.ext choices for this file are saved: its git repo root, else its
--- directory.
--- @param path string
--- @return string root
--- @return boolean in_repo
function M.ext_root(path)
  local root = vim.fs.root(path, ".git")
  if root then
    return root, true
  end
  return vim.fs.dirname(path), false
end

--- `dir` and every folder above it, nearest first.
--- @param dir string
--- @return string[]
function M.dir_and_parents(dir)
  local list = { dir }
  for parent in vim.fs.parents(dir) do
    list[#list + 1] = parent
  end
  return list
end

-- ── resolution ──────────────────────────────────────────────────────────────

--- Every saved choice that covers a file, by scope. Pure: the folder files
--- are read through `folder(dir)`, the global ones come in as `globals`.
--- @param file { path: string|nil, filetype: string }
--- @param folder fun(dir: string): table|nil rules saved for that folder
--- @param globals { names: table, exts: table, fts: table, noext: table|nil }
--- @return table<string, table> scope -> { formatter?, filetype? }
function M.collect(file, folder, globals)
  local out = {}
  local path = file.path
  if path then
    local dir, name, ext = vim.fs.dirname(path), vim.fs.basename(path), M.path_ext(path)
    local here = folder(dir)
    out[M.FILE] = here and here.files and here.files[name]
    out[M.NAME] = globals.names[name]
    if ext then
      for _, d in ipairs(M.dir_and_parents(dir)) do
        local rules = folder(d)
        if rules and rules.exts and rules.exts[ext] then
          out[M.EXT] = rules.exts[ext]
          break
        end
      end
      out[M.EXT] = out[M.EXT] or globals.exts[ext]
    else
      out[M.NOEXT_DIR] = here and here.noext
      out[M.NOEXT] = globals.noext
    end
  end
  local ft = file.filetype
  out[M.FT] = ft ~= "" and globals.fts[ft] or nil
  return out
end

--- The saved `field` ("formatter" or "filetype") at each scope that has one.
---
--- The global no-extension formatter only covers files Neovim could not
--- identify: no filetype, or the one the global no-extension choice gave them.
--- A Makefile or a `#!/bin/sh` script keeps its own formatter.
--- @param choices table<string, table> from `collect`
--- @param field string
--- @param filetype string the buffer's filetype
--- @return table<string, string>
function M.by_field(choices, field, filetype)
  local saved = {}
  for scope, choice in pairs(choices) do
    saved[scope] = choice[field]
  end
  if field == "formatter" and saved[M.NOEXT] then
    local g = choices[M.NOEXT] or {}
    if not (filetype == "" or filetype == g.filetype) then
      saved[M.NOEXT] = nil
    end
  end
  return saved
end

--- The narrowest saved value and the scope it was saved under.
--- @param saved table<string, string> from `by_field`
--- @return string|nil value
--- @return string|nil scope
function M.first(saved)
  for _, scope in ipairs(M.ORDER) do
    if saved[scope] then
      return saved[scope], scope
    end
  end
  return nil
end

--- The saved value the files of `scope` use right now: a saved choice at
--- `scope` or a wider one wins; narrower ones (this file only) do not count,
--- because they do not cover the other files.
--- @param saved table<string, string>
--- @param scope string
--- @return string|nil value
--- @return string|nil from the scope it was saved under
function M.covering(saved, scope)
  local start = vim.fn.index(M.ORDER, scope) + 1
  for i = start, #M.ORDER do
    if saved[M.ORDER[i]] then
      return saved[M.ORDER[i]], M.ORDER[i]
    end
  end
  return nil
end

return M
