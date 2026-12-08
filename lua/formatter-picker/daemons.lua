--- Formatter daemons (prettierd) that a picker run may start and must not leave behind.
---
--- prettierd starts one background node process per project directory the first time anything
--- formats through it, and never stops it on its own (~80-260M each). The picker itself starts
--- some: the preview and the save flow format through conform. `snapshot()` lists the daemons
--- alive now; `reap(before)` stops the ones that were not alive in `before`, so a daemon that
--- was already running (the user's own, another editor's) is never touched, and neither is one
--- started meanwhile in a directory the picker did not run a formatter in.
---
--- Linux only (it reads /proc); elsewhere both calls do nothing.
local M = {}

local uv = vim.uv or vim.loop

--- argv[0] basenames of the daemons we know. The daemon names itself (process.title).
M.NAMES = { prettierd = true }

--- Is this /proc cmdline (NUL separated) a daemon we manage? Pure.
--- A client run (`prettierd /path/file.md`) has arguments and is not a daemon.
--- @param raw string the content of /proc/<pid>/cmdline
--- @return string|nil name
function M.daemon_name(raw)
  local args = vim.split(raw, "\0", { plain = true, trimempty = true })
  if #args ~= 1 then
    return nil
  end
  local name = vim.fs.basename(args[1])
  return M.NAMES[name] and name or nil
end

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read "*a"
  f:close()
  return s
end

--- Pids of the daemons alive now, owned by this user.
--- @return table<integer, string> pid -> name
function M.snapshot()
  local out = {}
  local me = uv.fs_stat "/proc/self"
  if not me then
    return out
  end
  local dir = uv.fs_scandir "/proc"
  while dir do
    local entry = uv.fs_scandir_next(dir)
    if not entry then
      break
    end
    local pid = tonumber(entry)
    if pid then
      local st = uv.fs_stat("/proc/" .. entry)
      if st and st.uid == me.uid then
        local name = M.daemon_name(read("/proc/" .. entry .. "/cmdline") or "")
        if name then
          out[pid] = name
        end
      end
    end
  end
  return out
end

--- Real path of a directory, or nil.
--- @param dir string|nil
--- @return string|nil
function M.realpath(dir)
  return dir and uv.fs_realpath(dir) or nil
end

--- The directory a daemon was started in (prettierd keeps one daemon per directory).
--- @param pid integer
--- @return string|nil
function M.cwd_of(pid)
  return M.realpath("/proc/" .. pid .. "/cwd")
end

--- The directory conform runs `formatter` in for this buffer: the formatter's own `cwd` (e.g. the
--- project root with a prettier config), else Neovim's cwd. This is where its daemon is started.
--- @param bufnr integer
--- @param formatter string
--- @return string|nil
function M.formatter_cwd(bufnr, formatter)
  local cwd
  local ok, conform = pcall(require, "conform")
  local config = ok and conform.get_formatter_config(formatter, bufnr) or nil
  if config and type(config.cwd) == "function" then
    local built, ctx = pcall(require("conform.runner").build_context, bufnr, config)
    if built then
      local called, dir = pcall(config.cwd, config, ctx)
      cwd = called and dir or nil
    end
  end
  return M.realpath(cwd or vim.fn.getcwd())
end

--- Stop the daemons alive now that were not in `before` and that run in one of `cwds` (a set of
--- real paths: where the picker ran its formatters). A daemon another editor started in
--- another directory is left alone. SIGTERM: the daemon removes its own runtime file. The pid
--- is checked again just before the signal (pids get reused).
--- @param before table<integer, string> what `snapshot()` returned earlier
--- @param cwds table<string, boolean> directories the picker ran formatters in
--- @return integer[] stopped
function M.reap(before, cwds)
  local stopped = {}
  for pid, name in pairs(M.snapshot()) do
    local cwd = not before[pid] and M.cwd_of(pid) or nil
    if cwd and cwds[cwd] and M.daemon_name(read("/proc/" .. pid .. "/cmdline") or "") == name then
      if uv.kill(pid, "sigterm") == 0 then
        stopped[#stopped + 1] = pid
      end
    end
  end
  table.sort(stopped)
  return stopped
end

return M
