-- Puts the plugin's dependencies on the runtimepath for the tests: popup.nvim, conform.nvim and
-- plenary.nvim, from the first place that has them:
--   $FORMATTER_PICKER_DEPS/<name>   (a directory holding the checkouts)
--   a sibling checkout (<repo>/../<name>)
--   ~/.config/nvim/submodules/<name>
--   ~/.local/share/nvim/lazy/<name>
-- Returns the list of directories it added.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h")

local added = {}
for _, dep in ipairs { "popup.nvim", "conform.nvim", "plenary.nvim" } do
  local candidates = {
    (os.getenv "FORMATTER_PICKER_DEPS" or "/nonexistent") .. "/" .. dep,
    root .. "/../" .. dep,
    vim.fn.expand("~/.config/nvim/submodules/" .. dep),
    vim.fn.expand("~/.local/share/nvim/lazy/" .. dep),
  }
  for _, dir in ipairs(candidates) do
    if vim.uv.fs_stat(dir) then
      local full = vim.fn.fnamemodify(dir, ":p"):gsub("/$", "")
      vim.opt.runtimepath:append(full)
      added[#added + 1] = full
      break
    end
  end
end
return added
