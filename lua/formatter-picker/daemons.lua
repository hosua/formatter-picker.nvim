--- Formatter daemons (prettierd) that a picker run may start and must not leave behind.
---
--- prettierd starts one background node process per project directory the first time anything
--- formats through it, and never stops it on its own (~80-260M each). The picker itself starts
--- some: the preview and the save flow format through conform. `snapshot()` lists the daemons
--- alive now; `reap(before)` stops the ones that were not alive in `before`, so a daemon that
--- was already running (the user's own, another editor's) is never touched. A daemon another
--- editor starts in the same window of time is stopped too; prettierd starts a new one on its
--- next call.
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

--- Stop the daemons alive now that were not in `before`. SIGTERM: the daemon removes its own
--- runtime file. The pid is checked again just before the signal (pids get reused).
--- @param before table<integer, string> what `snapshot()` returned earlier
--- @return integer[] stopped
function M.reap(before)
  local stopped = {}
  for pid, name in pairs(M.snapshot()) do
    if not before[pid] and M.daemon_name(read("/proc/" .. pid .. "/cmdline") or "") == name then
      if uv.kill(pid, "sigterm") == 0 then
        stopped[#stopped + 1] = pid
      end
    end
  end
  table.sort(stopped)
  return stopped
end

return M
