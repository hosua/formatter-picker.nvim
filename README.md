# formatter-picker.nvim

Pick the conform formatter (and filetype) for a file, name, extension or filetype

## Install

Private repo: lazy.nvim loads the local checkout, and only clones from
GitHub (which needs `gh auth setup-git`) when the checkout is missing.

```lua
-- lua/configs/lazy.lua
dev = { path = "~/dev", fallback = true },

-- lua/plugins/formatter-picker.lua
return { { "hosua/formatter-picker.nvim", dev = true, cmd = { "FormatterPicker" }, opts = {} } }
```

## Commands

| Command | What it does |
|---|---|

## Default keymaps

None are installed unless `keymaps = true`. Suggested:

| Key | Command |
|---|---|

## Configuration

Every option, with its default:

```lua
require("formatter-picker").setup {
  notify = true,
}
```

## Health

`:checkhealth formatter-picker`

## Development

```bash
make test         # headless unit tests, no dependencies
make integration  # against a throwaway XDG tree
make check        # stylua --check
```
