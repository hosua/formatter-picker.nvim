# Captures

Made by `vhs docs/tapes/pick.tape` (hermetic: `tests/smoke/init.lua`, fake Mason registry, pass-through formatters, scratch repo in a temp dir).

- `docs/media/formatter-list.png`: the "Pick a formatter" popup for a Lua file with an uneven `hello.lua` behind it: a yellow note "already formats with `stylua`", groups "Don't format", "Matches filetype `lua`" (stylua with a green check), "Other Mason formatters" (prettierd, shfmt), key legend below; keys: `:FormatterPicker`⏎; README section: Usage.
- `docs/media/scope-list.png`: "Use `shfmt` for..." with four scope rows (this file only, all files named, all `*.lua` files in this repo, all `lua` files), the key legend including Backspace back, and the "Change this later" notes; keys: `jjjj`⏎; README section: Usage / Scopes.
- `docs/media/highlight-list.png`: "Highlight as..." with "Keep `lua`" and the filetypes `shfmt` handles; keys: ⏎ on "This file only"; README section: Usage / Highlight.
- `docs/media/confirm.png`: "Change formatter?" question, yellow note that the file already uses `stylua`, No (default) and Yes rows, legend in the border (`j/k move  ⏎ pick  n ...  y ...  q/Esc/C-c cancel`); keys: ⏎; README section: Usage.
- `docs/media/saved.png`: the buffer after answering `y`, with the "Formatter saved ... pick another formatter" toast bottom right. Only shows because the pass-through formatter leaves the text alone; with a real formatter that moves the cursor the toast closes at once (a bug, see the tester report); keys: `y`; README section: Usage.
- `docs/media/second-pick.png`: the list opened again: the note now says "already formats with `shfmt` (picked for this file)", shfmt carries the check, and the legend gains `c clear saved choice`; keys: `:FormatterPicker`⏎; README section: Clearing a choice.
- `docs/media/pick.gif`: the whole flow of the six stills in one recording.
- `docs/tapes/captures/opentui-list.txt`: text capture (vhs cannot run the opentui host hermetically) of the same list and scope menu drawn by opentui.nvim: two columns, a foldable "How to read this window" intro, no `/` search; keys: `<leader>fp`, `G`, `k`x10, ⏎; README section: Renderers.
