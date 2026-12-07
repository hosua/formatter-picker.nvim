#!/usr/bin/env bash
# Live check in the owner's config (the rewrite checkout that wires this plugin): the WHOLE picker
# flow in a real TUI, once per renderer, plus the key-legend rule (every legend key works, an
# unlisted key does nothing).
#
#   NVIM_CONFIG_REPO=<config checkout with lua/plugins/formatter-picker.lua> [POPUP=<popup.nvim checkout>] tests/live/flow.sh [popup|opentui]
#
# Flows: pick a formatter for "all *.fpdemo files in this repo" (saved in the repo's .nvim.lua, file
# formatted), back one menu with Backspace, abort with q, a second pick shows the saved choice and
# `c` clears it, the no-extension guess, and the format-on-save prompt with Ctrl+q.
#
# Never touches real data: the config's lua/ is COPIED into a throwaway XDG_CONFIG_HOME (so the
# tracked formatter_choices.lua cannot be written, and `never_ask` is stripped from the copy so the
# prompt can show), the data dir is symlinks to the real one minus the picker's and base46's, and
# every project is a scratch git repo in the throwaway folder.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# The opentui renderer's one-window flow is checked by pick.sh; this script drives the chained
# popup menus (the fallback and ui = "popup").
[ $# -eq 0 ] && { bash "$0" popup; exit $?; }
C=${NVIM_CONFIG_REPO:-$HOME/.config/nvim}
[ -f "$C/lua/plugins/formatter-picker.lua" ] || { echo "live flow: $C does not wire formatter-picker, skipping"; exit 0; }
for bin in prettierd shfmt; do
  [ -x "$HOME/.local/share/nvim/mason/bin/$bin" ] || { echo "live flow: $bin not installed in Mason, skipping"; exit 0; }
done
renderer=${1:-popup}
# shellcheck disable=SC2034 # read by live_lib.sh
LIVE_ISOLATE="formatter-picker base46"
# shellcheck source=/dev/null
source "$C/scripts/live_lib.sh"

fail=0
chk() { if "$@"; then echo "  ok   $*" | cut -c1-110; else echo "  FAIL $*"; fail=1; smoke_screen | sed 's/^/        |/'; fi; }
NVIM_COMPLAINT='E21: Cannot make changes|Already at (oldest|newest) change'
# An unlisted key must leave the screen exactly as it was. popup.nvim's read-only list buffer
# answers edit keys (x, d, ...) with Neovim's own "E21: Cannot make changes" line, as the config's
# old list_menu did; that is reported as a WARN against popup.nvim, not a failure of the picker.
# The last row is the command line, where Neovim's own messages land: judged apart.
strip_screen() { smoke_screen | sed '$d'; }
chk_inert() {
  local k before after
  for k in "$@"; do
    before=$(strip_screen)
    smoke_type "$k"
    after=$(strip_screen)
    if echo "$after" | grep -q "E21: Cannot make changes"; then
      # popup.nvim's read-only buffer; the opentui core now draws that Neovim error as a modal
      echo "  WARN unlisted key '$k' gets Neovim's E21 (read-only list buffer), shown in the core's error modal"
      smoke_keys Enter
    elif [ "$before" != "$after" ]; then
      echo "  FAIL unlisted key '$k' changed the screen:"; fail=1
      diff <(echo "$before") <(echo "$after") | sed 's/^/        /' | head -20
    elif smoke_screen | grep -qE "$NVIM_COMPLAINT"; then
      echo "  WARN unlisted key '$k' gets a Neovim message (popup.nvim's read-only buffer; the old list_menu did too)"
    else
      echo "  ok   unlisted key '$k' does nothing"
    fi
  done
  # clear the message line again (the opentui window is a terminal: Esc there closes the list)
  [ "$renderer" = popup ] && { smoke_type ':'; smoke_keys Escape; }
}
# Pick a row: popup renderer searches (/ name Enter Enter); opentui has no search, so it is
# reached with G (last row) and k.
pick_row() { # <search text> <k presses up from the last row>
  if [ "$renderer" = popup ]; then
    smoke_keys /; smoke_type "$1"; smoke_keys Enter; smoke_keys Enter
  else
    smoke_type G
    if [ "$2" -gt 0 ]; then smoke_type "$(printf 'k%.0s' $(seq 1 "$2"))"; fi
    smoke_keys Enter
  fi
  sleep 1
}

live_setup
cfg="$LIVE_TMP/cfg/nvim"
mkdir -p "$cfg"
cp -r "$HOME/.local/share/nvim/base46" "$LIVE_TMP/data/nvim/base46"
for entry in "$C"/* "$C"/.[!.]*; do
  case $(basename "$entry") in
    lua | submodules | .git | .memory) continue ;;
    lazy-lock.json) cp "$entry" "$cfg/" ;;
    *) ln -s "$entry" "$cfg/$(basename "$entry")" ;;
  esac
done
cp -r "$C/lua" "$cfg/lua"
sed -i '/^  never_ask = true,$/d' "$cfg/lua/configs/formatter_choices.lua"
subs="$C/submodules"
[ -d "$subs/lazy.nvim/lua" ] || subs="${FP_SUBMODULES:-$HOME/.config/nvim/submodules}"
mkdir -p "$cfg/submodules"
for entry in "$subs"/*; do [ -e "$entry" ] && ln -s "$entry" "$cfg/submodules/$(basename "$entry")"; done
# This checkout is the plugin under test; POPUP=<popup.nvim checkout> and
# LIVE_SUBMODULE_OVERRIDES="opentui.nvim=/path ..." swap single plugins.
ln -sfn "$root" "$cfg/submodules/formatter-picker.nvim"
[ -n "${POPUP:-}" ] && ln -sfn "$POPUP" "$cfg/submodules/popup.nvim"
for ov in ${LIVE_SUBMODULE_OVERRIDES:-}; do ln -sfn "${ov#*=}" "$cfg/submodules/${ov%%=*}"; done
[ "$renderer" = popup ] && sed -i 's|^    opts = {|    opts = {\n      ui = "popup",|' "$cfg/lua/plugins/formatter-picker.lua"

choices_before=$(md5sum <"$C/lua/configs/formatter_choices.lua")
cd "$LIVE_PROJ" || exit 1
git init -q
printf '{"a":1,"b":[1,2]}\n' >demo.fpdemo
printf '#!/bin/sh\nif true;then\necho   hi\nfi\n' >tool
printf 'foo=1\nbar="two"\n' >rc
launch() {
  smoke_stop
  sleep 2
  smoke_start 140 60 env XDG_CONFIG_HOME="$LIVE_TMP/cfg" XDG_DATA_HOME="$LIVE_TMP/data" XDG_STATE_HOME="$LIVE_TMP/state" nvim "$@"
  sleep 3
}
launch demo.fpdemo

echo "== $renderer: the formatter list and its legend"
smoke_type ' pf'
sleep 1.5
chk smoke_expect 'Pick a formatter'
chk smoke_expect 'prettierd'
chk smoke_expect "Don't format"
chk smoke_reject 'E[0-9]+:'
if [ "$renderer" = opentui ]; then
  chk smoke_expect '⏎ select'
  chk smoke_expect 'q(/Esc)? close'
  chk smoke_reject '<CR>|<BS>|<C-q>'
else
  chk smoke_expect 'j/k'
fi
echo "-- keys outside the legend do nothing"
if [ "$renderer" = opentui ]; then chk_inert x D p s a i C u; else chk_inert x D s a C u; fi
chk smoke_expect 'Pick a formatter'

echo "== $renderer: Backspace goes back one menu, q aborts and saves nothing"
pick_row prettierd 10
chk smoke_expect 'Use .prettierd. for'
chk smoke_expect 'This file only'
chk smoke_expect '(⌫|Backspace|BS) +back'
smoke_keys BSpace
sleep 1
chk smoke_expect 'Pick a formatter'
pick_row prettierd 10
chk smoke_expect 'Use .prettierd. for'
smoke_type G # the last scope row: all *.fpdemo files in this repo
smoke_keys Enter
sleep 1
chk smoke_expect 'Highlight as'
chk smoke_expect 'jsonc'
smoke_keys BSpace
sleep 1
chk smoke_expect 'Use .prettierd. for'
smoke_type q
sleep 1
chk smoke_reject 'Use .prettierd. for|Highlight as'
chk smoke_expect 'aborted, nothing saved'
chk test ! -e "$LIVE_PROJ/.nvim.lua"

echo "== $renderer: the whole flow, this repo's *.fpdemo files, highlight as jsonc"
smoke_type ' pf'
sleep 1.5
pick_row prettierd 10
smoke_type G # the last scope row: all *.fpdemo files in this repo
smoke_keys Enter
sleep 1
chk smoke_expect 'Highlight as'
if [ "$renderer" = popup ]; then
  smoke_keys /; smoke_type jsonc; smoke_keys Enter; smoke_keys Enter
else
  smoke_type G; smoke_type kkkkkkk; smoke_keys Enter # jsonc is the 10th of 17 filetypes
fi
sleep 1
# The "Formatter saved ... pick again with <leader>fp" toast stays 8 s, whatever the cursor does.
chk smoke_expect 'Formatter saved'
chk smoke_expect 'Detected filetype incorrect'
# the command-line message survives the opentui window's teardown (it is printed after it)
chk smoke_expect 'saved in .*\.nvim\.lua'
chk smoke_expect '"a": 1, "b": \[1, 2\]'
chk smoke_reject 'E[0-9]+:'
chk grep -q 'formatter = "prettierd"' "$LIVE_PROJ/.nvim.lua"
chk grep -q 'filetype = "jsonc"' "$LIVE_PROJ/.nvim.lua"
chk grep -q 'fpdemo = {' "$LIVE_PROJ/.nvim.lua"
chk grep -q 'require("formatter-picker.state")' "$LIVE_PROJ/.nvim.lua"
chk test "$(md5sum <"$C/lua/configs/formatter_choices.lua")" = "$choices_before"

echo "== $renderer: a second pick shows the saved choice; c clears it after a confirm"
sleep 6 # let the toast go
smoke_type ' pf'
sleep 1.5
chk smoke_expect 'already formats with .prettierd.'
chk smoke_expect 'picked for .\*\.fpdemo. files'
chk smoke_expect 'clear saved choice'
smoke_type c
sleep 1
chk smoke_expect 'Clear saved choice'
chk smoke_expect 'Clear them'
chk smoke_expect 'No, keep them'
echo "-- confirm: keys outside its legend do nothing"
chk_inert x D s a
smoke_type n
sleep 1
chk smoke_expect 'Pick a formatter'
smoke_type c
sleep 1
chk smoke_expect 'Clear saved choice'
smoke_type y
sleep 1.5
chk smoke_expect 'Pick a formatter'
chk smoke_reject 'clear saved choice'
chk smoke_reject 'E[0-9]+:'
chk test ! -s "$LIVE_PROJ/.nvim.lua"
smoke_type q
sleep 1

echo "== $renderer: a choice that changes nothing is refused with a notice"
smoke_keys Escape
smoke_type ':e tool'
smoke_keys Enter
sleep 1
smoke_type ' pf'
sleep 1.5
pick_row shfmt 6
chk smoke_expect 'Use .shfmt. for'
smoke_type G # the last row: all `sh` files
smoke_keys Enter
sleep 3
chk smoke_expect 'Already set'
chk smoke_expect 'Nothing to change: .shfmt. for .sh. is already in use'
smoke_keys Enter
sleep 1
chk smoke_reject 'Already set'
chk test ! -e "$LIVE_PROJ/.nvim.lua" -o ! -s "$LIVE_PROJ/.nvim.lua"

echo "== $renderer: no extension (a shell script): the guess comes first, Enter accepts it"
smoke_type ':e rc'
smoke_keys Enter
sleep 1
smoke_type ' pf'
sleep 1.5
pick_row shfmt 6
chk smoke_expect 'Use .shfmt. for'
chk smoke_expect 'without an extension'
smoke_type G
smoke_type k # all files without an extension in this folder (the last row is "anywhere")
smoke_keys Enter
sleep 3
chk smoke_expect 'Highlight as'
chk smoke_expect 'Could not tell this file.s type|Press Enter if this is correct|most likely ones'
smoke_type G
# Keep, zsh, sh counted from the end; opentui's Keep section also has a header row to pass.
if [ "$renderer" = opentui ]; then smoke_type kkk; else smoke_type kk; fi
smoke_keys Enter
sleep 1
chk smoke_expect 'Formatter saved'
chk smoke_reject 'E[0-9]+:'
chk grep -q 'noext = {' "$LIVE_PROJ/.nvim.lua"
chk grep -q 'formatter = "shfmt"' "$LIVE_PROJ/.nvim.lua"
chk grep -q 'filetype = "sh"' "$LIVE_PROJ/.nvim.lua"
smoke_keys Escape
smoke_type ':q!'
smoke_keys Enter
sleep 1

echo "== $renderer: format-on-save with nothing picked asks; Ctrl+q turns the prompt off"
printf 'x = 1\n' >plain.fpnone
launch plain.fpnone
smoke_type 'ix=2'
smoke_keys Escape
smoke_type ':w'
smoke_keys Enter
sleep 2
chk smoke_expect 'No formatter'
chk smoke_expect 'Choose a Mason-installed formatter now'
chk smoke_expect '(Ctrl\+q|C-q|<C-q>).*never ask|never ask again'
chk smoke_reject 'E[0-9]+:'
smoke_keys C-q
sleep 1.5
chk smoke_reject 'Choose a Mason-installed formatter now'
chk smoke_expect "won't ask again"
chk grep -q 'never_ask = true' "$LIVE_TMP/cfg/nvim/lua/configs/formatter_choices.lua"
smoke_keys Escape
smoke_type ':q!'
smoke_keys Enter

live_teardown
exit $fail
