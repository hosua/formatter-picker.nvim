--- :checkhealth formatter-picker
local M = {}

function M.check()
  local h = vim.health
  h.start "formatter-picker"
  if vim.fn.has "nvim-0.11" == 1 then
    h.ok("Neovim " .. tostring(vim.version()))
  else
    h.error "Neovim >= 0.11 is required"
  end
  -- Which copy is loaded matters when a dev checkout and a lazy clone coexist.
  local src = debug.getinfo(require("formatter-picker").setup, "S").source:gsub("^@", "")
  h.info("loaded from " .. vim.fn.fnamemodify(src, ":~"))

  for _, dep in ipairs { { "conform", true }, { "popup", true }, { "plenary", false }, { "mason-registry", false } } do
    local ok = pcall(require, dep[1])
    if ok then
      h.ok(dep[1] .. " found")
    elseif dep[2] then
      h.error(dep[1] .. " not found (required)")
    else
      h.warn(
        dep[1]
          .. " not found: "
          .. (
            dep[1] == "plenary" and "the filetype guess for files without an extension loses its last stage"
            or "the picker lists no formatters without Mason"
          )
      )
    end
  end
  local ui = require "formatter-picker.ui"
  h.info(
    "list renderer: "
      .. ui.renderer()
      .. (ui.renderer() == "popup" and ' (opentui.nvim not installed or ui = "popup")' or "")
  )

  local file = require("formatter-picker.state").global_file()
  local dir = vim.fs.dirname(file)
  if vim.uv.fs_stat(file) then
    h.ok("choices file " .. vim.fn.fnamemodify(file, ":~"))
  else
    h.info(
      "choices file " .. vim.fn.fnamemodify(file, ":~") .. " does not exist yet (written on the first saved choice)"
    )
  end
  if vim.uv.fs_stat(dir) and vim.uv.fs_access(dir, "W") == false then
    h.error("the choices file's folder is not writable: " .. dir)
  end
  if not vim.o.exrc then
    h.warn "'exrc' is off: folder choices in .nvim.lua are still read once trusted, but are not run at startup"
  end
end

return M
