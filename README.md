# formatter-picker.nvim

Pick the [conform.nvim](https://github.com/stevearc/conform.nvim) formatter (and the filetype to
highlight as) for one file, every file with its name, its extension or its filetype. Conform
stays the engine; this plugin only decides which formatter it runs for a buffer.

Private repo. Extracted from the author's Neovim config, which keeps `formatter_choices.lua`
(its global choices) as user data and passes the path in.

## Install

```lua
-- lua/plugins/formatter-picker.lua (lazy.nvim)
return {
  {
    "hosua/formatter-picker.nvim",
    dev = true,
    lazy = false, -- setup() feeds the saved filetypes to vim.filetype.add before the first buffer
    dependencies = {
      { "nvim-lua/plenary.nvim", lazy = true },
      { "hosua/popup.nvim", dev = true, lazy = true },
      { "hosua/opentui.nvim", dev = true, lazy = true }, -- optional
    },
    opts = {},
  },
}
```

Needs conform.nvim, popup.nvim, plenary.nvim and Mason (`mason-registry`) for the list of installed
formatters. With opentui.nvim installed the lists are drawn by `opentui.ui.list`; without it,
by `popup.list_menu`.

Wire conform to it:

```lua
local fp = function() return require "formatter-picker" end
require("conform").setup {
  format_on_save = function(bufnr)
    local chosen = fp().override(bufnr)
    if chosen == fp().NONE then return nil end -- "No formatter" was picked: leave the file alone
    if chosen then return { formatters = { chosen }, timeout_ms = 500 } end
    if #require("conform").list_formatters(bufnr) > 0 then return { timeout_ms = 500, lsp_fallback = true } end
    fp().prompt(bufnr) -- nothing formats this buffer: ask once per buffer
  end,
  formatters = {
    prettierd = { append_args = function(_, ctx) return fp().prettier_args(ctx.buf) end },
  },
}
```

## Commands

| Command | What it does |
|---|---|
| `:FormatterPicker` | Pick a formatter for the current buffer |
| `:FormatterPicker forget` | Drop the saved choices (formatter and highlighting) that cover this file |
| `:FormatterPicker ask` | Turn the format-on-save prompt back on after `Ctrl+q` |

## Keys

Default maps (normal mode, `keys.pick`): `<leader>pf` and `<leader>fp`, both `:FormatterPicker`.

In the menus: `⏎` choose, `⌫` back one menu, `q` abort and change nothing, `c` clear the saved
choice (only when one exists), `Ctrl+q` never ask again (the prompt menu).

## How a choice is saved

1. Pick a formatter. "No formatter" saves `none`: format-on-save then skips those files.
2. Pick the scope: this file, its name, its extension (this repo), files without an extension
   (this folder or anywhere), or its filetype. The narrowest saved scope wins.
3. Pick the filetype to highlight as, for scopes that can change it.
4. A `[y/N]` gate when the files already have a formatter or a filetype.

Folder-bound choices go in a managed block of that folder's `.nvim.lua` (Neovim's `'exrc'`; run
`:trust` once). The rest go in `choices_file`. Both are plain Lua you can edit by hand.

## Configuration

```lua
{
  choices_file = vim.fn.stdpath "data" .. "/formatter-picker/choices.lua",
  keys = { pick = { "<leader>pf", "<leader>fp" } },
  ui = "auto",
  notify = true,
  toast_ms = 8000,
  format_timeout_ms = 2000,
  preview_max_bytes = 262144,
  register_filetypes = true,
}
```

- `choices_file`: where the choices that are not tied to a folder are kept. Point it at a tracked
  file to carry them to every machine.
- `keys.pick`: normal-mode lhs list that opens the picker; `false` installs none (`keys = false` too).
- `ui`: `"auto"` (opentui.nvim when installed), `"opentui"` or `"popup"`.
- `notify`: show the info messages; warnings and errors always show.
- `preview_max_bytes`: buffers over this size get no dry-run diff in the preview pane (`0`: no limit).
  The preview runs the formatter once on a copy; prettier needs a few hundred MB on a big file. Picking
  the formatter still formats the file.

## Processes

The preview runs prettier once and the process ends with the answer; nothing is left running. A
prettierd daemon the picker itself starts (a save that formats through prettierd, the filetype guess,
a preview with no prettier at hand) is stopped when the picker closes, but only if it was not running
when the picker opened and it runs in the directory the picker ran the formatter in (the project root
conform resolves, else Neovim's cwd). A daemon another editor started in another directory is never
touched.

## Health and tests

`:checkhealth formatter-picker`. `make test`, `make integration` (throwaway XDG tree), `make smoke`
(tmux), `make live` (needs the author's config, `NVIM_CONFIG_REPO`), `make check` (stylua).
