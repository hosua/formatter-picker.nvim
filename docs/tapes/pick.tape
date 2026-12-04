# The whole pick: formatter list, scope, highlight, the "Change formatter?" question, saved.
# Run from the repo root: vhs docs/tapes/pick.tape
Output docs/media/pick.gif
Set Shell "bash"
Set FontSize 14
Set Width 1400
Set Height 800
Set Padding 12
Set TypingSpeed 60ms

Type "bash docs/tapes/demo.sh"
Enter
Sleep 2s
Type ":FormatterPicker"
Enter
Sleep 1s
Screenshot docs/media/formatter-list.png
# rows: No formatter, stylua (current, matches lua), then Other: prettierd, shfmt
Type "jjjj"
Sleep 400ms
Enter
Sleep 1s
Screenshot docs/media/scope-list.png
Enter
Sleep 2s
Screenshot docs/media/highlight-list.png
Sleep 500ms
Enter
Sleep 2s
Screenshot docs/media/confirm.png
Type "y"
Sleep 1500ms
Screenshot docs/media/saved.png
Type ":FormatterPicker"
Enter
Sleep 1s
Screenshot docs/media/second-pick.png
Type "q"
Sleep 500ms
Type ":q!"
Enter
Sleep 500ms
