--- Dry run of a formatter on a copy of the buffer's lines, for the preview pane. Nothing is
--- written to the buffer or to the file: conform runs the formatter on the lines it is given
--- (its own temp copy when the formatter wants a file) and the result is shown as a diff.
---
--- Memory: prettierd would start a node daemon that outlives the picker, so the preview runs
--- prettier once as a plain process instead (the project's own prettier, else the one bundled
--- with prettierd) and the process is gone when the diff is back. Results are cached per
--- (buffer, changedtick, formatter) while the picker is open (at most `MAX_ENTRIES`, each at
--- most `MAX_DIFF_LINES` lines) and dropped by `clear()` when it closes.
local M = {}

M.MAX_ENTRIES = 8
M.MAX_DIFF_LINES = 2000
M.TIMEOUT_MS = 10000 -- a run that never answers frees the slot

local ONESHOT = "formatter_picker_prettier"

--- Unified diff of two line lists. Pure. Empty string when they are equal.
--- @param old string[]
--- @param new string[]
--- @param name string|nil file label for the header
--- @return string
function M.diff(old, new, name)
  local a = table.concat(old, "\n") .. "\n"
  local b = table.concat(new, "\n") .. "\n"
  if a == b then
    return ""
  end
  local text = vim.diff(a, b, { result_type = "unified", ctxlen = 3 })
  text = type(text) == "string" and text or ""
  if text == "" then
    return ""
  end
  return ("--- %s\n+++ %s (formatted)\n%s"):format(name or "buffer", name or "buffer", text)
end

--- The text the preview shows for a formatter. Pure given conform's answer.
--- @param err table|string|nil conform's error
--- @param old string[]
--- @param new string[]|nil
--- @param name string|nil
--- @return { diff: string }|{ message: string }|{ error: string }
function M.result(err, old, new, name)
  if err then
    return { error = type(err) == "table" and err.message or tostring(err) }
  end
  local d = M.diff(old, new or old, name)
  if d == "" then
    return { message = "Already formatted: no changes" }
  end
  return { diff = d }
end

--- Prettier's bin script: the project's own (node_modules/prettier in the file's directory or
--- above), else the copy bundled with prettierd. Nil when neither is found.
--- @param dirname string|nil directory of the buffer's file
--- @return string|nil
function M.prettier_cli(dirname)
  local function in_dir(dir)
    for _, rel in ipairs { "bin/prettier.cjs", "bin/prettier.js" } do
      local path = dir .. "/node_modules/prettier/" .. rel
      if vim.uv.fs_stat(path) then
        return path
      end
    end
  end
  local function walk(start)
    for dir in vim.fs.parents(start .. "/x") do
      local found = in_dir(dir)
      if found then
        return found
      end
    end
  end
  if dirname and dirname ~= "" then
    local found = walk(dirname)
    if found then
      return found
    end
  end
  local exe = vim.fn.exepath "prettierd"
  local real = exe ~= "" and vim.uv.fs_realpath(exe) or nil
  return real and walk(vim.fs.dirname(real)) or nil
end

--- dirname of each buffer -> prettier script, read by the oneshot formatter below.
local clis = {}
--- buffer -> V8 old-space cap in MB for its next oneshot run (nil = no cap).
local caps = {}

--- V8 old-space cap (MB) for prettier on a buffer of `bytes`. Pure. Prettier's markdown parser
--- needs about 0.4 MB per KB of text (measured: 20 KB ok at 24 MB, 120 KB at 48, 240 KB at 96);
--- the cap is 0.5 MB per KB with a 48 MB floor. Without a cap V8 lets the heap grow to
--- hundreds of MB before it collects (174M -> 138M peak on a 120 KB file, 0.3 s -> 0.4 s).
--- @param bytes integer
--- @return integer
function M.heap_cap_mb(bytes)
  return math.max(48, math.ceil(bytes / 2048))
end

--- Did node die because the heap cap was too tight? Pure.
--- @param err table|string|nil conform's error
--- @return boolean
function M.is_heap_oom(err)
  local msg = type(err) == "table" and err.message or tostring(err or "")
  return msg:find("out of memory", 1, true) ~= nil
    or msg:find("Reached heap limit", 1, true) ~= nil
    or msg:find("heap limit", 1, true) ~= nil
end

--- Teach conform a formatter that runs prettier once, with prettierd's own settings (cwd,
--- append_args) but not its daemon. node runs with a 1 MB young generation: the same output with
--- about 60M less peak memory (237M -> 170M on a 5100-line markdown file, 0.3 s either way). Returns its name, or nil when it cannot be set up (no
--- node, no prettier): the caller then uses prettierd itself.
--- @param conform table
--- @param bufnr integer
--- @param dirname string
--- @return string|nil
function M.oneshot(conform, bufnr, dirname)
  local node = vim.fn.exepath "node"
  local cli = node ~= "" and M.prettier_cli(dirname) or nil
  if not cli then
    return nil
  end
  clis[bufnr] = cli
  conform.formatters[ONESHOT] = function(buf)
    local base = conform.get_formatter_config("prettierd", buf) or {}
    return vim.tbl_extend("force", base, {
      inherit = false,
      command = node,
      args = function(_, ctx)
        local a = { "--max-semi-space-size=1" }
        if caps[ctx.buf] then
          a[#a + 1] = "--max-old-space-size=" .. caps[ctx.buf]
        end
        vim.list_extend(a, { clis[ctx.buf] or cli, "--stdin-filepath", ctx.filename })
        return a
      end,
      range_args = false,
    })
  end
  return ONESHOT
end

--- Cache: key -> result, oldest first in `order`. In flight: key -> callbacks waiting.
--- One run at a time (`running`); the newest request that arrives meanwhile waits in `pending`
--- and replaces an older one, so scrolling the list never piles up node processes.
local cache, order, inflight = {}, {}, {}
local running, pending = false, nil

--- Drop every cached result and the waiting request (the picker closed). A run already going
--- finishes on its own and its answer is ignored.
function M.clear()
  cache, order, inflight, pending = {}, {}, {}, nil
  clis, caps = {}, {}
end

--- @return integer entries cached right now
function M.size()
  return #order
end

--- Cut a diff to `MAX_DIFF_LINES` lines. Pure.
--- @param r table a result
--- @return table
function M.bound(r)
  if not r.diff then
    return r
  end
  local lines = vim.split(r.diff, "\n", { plain = true })
  if #lines <= M.MAX_DIFF_LINES then
    return r
  end
  local kept = vim.list_slice(lines, 1, M.MAX_DIFF_LINES)
  kept[#kept + 1] = ("... %d more diff lines not shown"):format(#lines - M.MAX_DIFF_LINES)
  return { diff = table.concat(kept, "\n") }
end

local function remember(key, r)
  if cache[key] == nil then
    order[#order + 1] = key
    if #order > M.MAX_ENTRIES then
      cache[table.remove(order, 1)] = nil
    end
  end
  cache[key] = r
end

--- The note shown instead of a preview for a buffer over the size limit. Pure.
--- @param bytes integer
--- @param limit integer
--- @return string
function M.too_big(bytes, limit)
  return (
    "Preview skipped: the buffer is %d KB, over the %d KB limit (config `preview_max_bytes`). "
    .. "The formatter still runs when you pick it."
  ):format(math.ceil(bytes / 1024), math.ceil(limit / 1024))
end

--- Run `formatter` on the buffer's lines. `cb(result)` gets what `result` returns, later and at
--- most once; a formatter that is not installed answers with an error line. The same
--- (buffer, text, formatter) asked again while the picker is open is answered from the cache,
--- or joins the run already going. Only one formatter runs at a time: a request that waits
--- while another runs is dropped (answered with an error) when a newer one arrives.
--- @param bufnr integer
--- @param formatter string
--- @param cb fun(r: table)
function M.run(bufnr, formatter, cb)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return cb { error = "the buffer is gone" }
  end
  local bytes = vim.api.nvim_buf_get_offset(bufnr, vim.api.nvim_buf_line_count(bufnr))
  local limit = require("formatter-picker.config").get().preview_max_bytes
  if limit > 0 and bytes > limit then
    return cb { message = M.too_big(bytes, limit) }
  end
  local key = ("%d:%d:%s"):format(bufnr, vim.api.nvim_buf_get_changedtick(bufnr), formatter)
  if cache[key] then
    local r = cache[key]
    return vim.schedule(function()
      cb(r)
    end)
  end
  if inflight[key] then
    table.insert(inflight[key], cb)
    return
  end
  local waiting = { cb }
  inflight[key] = waiting
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local path = vim.api.nvim_buf_get_name(bufnr)
  local name = path ~= "" and vim.fs.basename(path) or nil

  local function answer(r)
    if inflight[key] ~= waiting then
      return -- cleared while it waited or ran: the picker is gone
    end
    inflight[key] = nil
    if not r.error then
      r = M.bound(r)
      remember(key, r)
    end
    for _, f in ipairs(waiting) do
      f(r)
    end
  end

  local function start()
    running = true
    local done = false
    local timer = vim.uv.new_timer()
    local function finish(r)
      if done then
        return
      end
      done = true
      if timer and not timer:is_closing() then
        timer:stop()
        timer:close()
      end
      vim.schedule(function()
        running = false
        answer(r)
        local next_job = pending
        pending = nil
        if next_job then
          next_job.start()
        end
      end)
    end
    timer:start(
      M.TIMEOUT_MS,
      0,
      vim.schedule_wrap(function()
        finish { error = "the formatter did not answer in time" }
      end)
    )
    local ok, conform = pcall(require, "conform")
    if not ok then
      return finish { error = "conform.nvim is not installed" }
    end
    local run_as = formatter
    if formatter == "prettierd" then
      run_as = M.oneshot(conform, bufnr, path ~= "" and vim.fs.dirname(path) or vim.fn.getcwd()) or formatter
    end
    if run_as == formatter then
      -- conform runs the formatter itself: a daemon may start where it runs
      require("formatter-picker.session").note_formatter(bufnr, formatter)
    end
    local capped = run_as == ONESHOT
    caps[bufnr] = capped and M.heap_cap_mb(bytes) or nil
    local function format()
      return pcall(conform.format_lines, { run_as }, lines, {
        bufnr = bufnr,
        async = true,
        quiet = true,
        timeout_ms = 2000,
      }, function(e, new)
        if capped and e and M.is_heap_oom(e) then
          -- the cap was too tight for this text: once more without it
          capped = false
          caps[bufnr] = nil
          local again, why = format()
          if not again then
            finish { error = tostring(why) }
          end
          return
        end
        finish(M.result(e, lines, new, name))
      end)
    end
    local started, err = format()
    if not started then
      finish { error = tostring(err) }
    end
  end

  if running then
    if pending then
      local old = pending
      pending = nil
      vim.schedule(function()
        old.drop()
      end)
    end
    pending = {
      start = start,
      drop = function()
        if inflight[key] == waiting then
          answer { error = "skipped: a newer preview was asked for" }
        end
      end,
    }
    -- `pending.drop` of an older request answers it; the new one is `pending` now
    return
  end
  start()
end

return M
