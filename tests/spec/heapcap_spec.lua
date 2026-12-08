local dryrun = require "formatter-picker.dryrun"
local conform = require "conform"

describe("heap cap of the one-shot prettier", function()
  it("heap_cap_mb: 48 MB floor, half a MB per KB above that", function()
    eq(48, dryrun.heap_cap_mb(0))
    eq(48, dryrun.heap_cap_mb(20000))
    eq(60, dryrun.heap_cap_mb(122708))
    eq(120, dryrun.heap_cap_mb(245416))
  end)

  it("is_heap_oom: V8's out-of-memory abort, not an ordinary error", function()
    ok(dryrun.is_heap_oom { message = "Formatter 'x' error: FATAL ERROR: Reached heap limit Allocation failed" })
    ok(dryrun.is_heap_oom "JavaScript heap out of memory")
    ok(not dryrun.is_heap_oom { message = "SyntaxError: Unexpected token" })
    ok(not dryrun.is_heap_oom(nil))
  end)

  it("the run is capped by size and retried once without the cap when node runs out of heap", function()
    if vim.fn.exepath "node" == "" then
      return
    end
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. "/node_modules/prettier/bin", "p")
    vim.fn.writefile({ "" }, dir .. "/node_modules/prettier/bin/prettier.cjs")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, dir .. "/a.md")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# a", "b" })
    local seen = {}
    local real = conform.format_lines
    conform.format_lines = function(names, lines, _, cb)
      local cfg = conform.formatters[names[1]](buf)
      local args = cfg.args(nil, { buf = buf, filename = dir .. "/a.md" })
      seen[#seen + 1] = args
      if #seen == 1 then
        cb { code = 1, message = "Formatter error: FATAL ERROR: Reached heap limit" }
      else
        cb(nil, lines)
      end
    end
    local got
    dryrun.run(buf, "prettierd", function(r)
      got = r
    end)
    vim.wait(1000, function()
      return got ~= nil
    end, 10)
    conform.format_lines = real
    dryrun.clear()
    vim.fn.delete(dir, "rf")
    ok(got and got.message, "the retry did not answer")
    eq(2, #seen)
    eq("--max-semi-space-size=1", seen[1][1])
    eq("--max-old-space-size=48", seen[1][2])
    eq("--max-semi-space-size=1", seen[2][1])
    ok(not vim.tbl_contains(seen[2], "--max-old-space-size=48"), "the retry kept the cap")
  end)
end)
