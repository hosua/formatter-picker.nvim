#!/usr/bin/env bash
# Live check in the owner's config (the rewrite checkout that wires this plugin): pick prettierd
# for a scratch .fpdemo file through the real menus, see it saved in the scratch folder's .nvim.lua
# and the file formatted, then save an ugly edit and see format-on-save use the choice.
#
#   NVIM_CONFIG_REPO=<config checkout with lua/plugins/formatter-picker.lua> tests/live/pick.sh [popup|opentui]   (popup drives the whole flow, opentui checks the window opens and closes)
#
# Never touches real data: the config's lua/ is COPIED into a throwaway XDG_CONFIG_HOME (so the
# tracked formatter_choices.lua cannot be written), the data dir is a set of symlinks to the
# real one (lazy, mason) plus nothing the picker writes, and the picker only saves "this file",
# which lands in the scratch folder.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
[ $# -eq 0 ] && { bash "$0" popup && bash "$0" opentui; exit $?; }
C=${NVIM_CONFIG_REPO:-$HOME/.config/nvim}
[ -f "$C/lua/plugins/formatter-picker.lua" ] || { echo "live pick: $C does not wire formatter-picker, skipping"; exit 0; }
[ -x "$HOME/.local/share/nvim/mason/bin/prettierd" ] || { echo "live pick: prettierd not installed in Mason, skipping"; exit 0; }
renderer=${1:-popup}
LIVE_ISOLATE="formatter-picker"
# shellcheck source=/dev/null
source "$C/scripts/live_lib.sh"

fail=0
chk() { if "$@"; then echo "  ok   $*" | cut -c1-110; else echo "  FAIL $*"; fail=1; smoke_screen | sed 's/^/        |/'; fi; }

live_setup
cfg="$LIVE_TMP/cfg/nvim"
mkdir -p "$cfg"
for entry in "$C"/* "$C"/.[!.]*; do
  case $(basename "$entry") in
    lua | submodules | .git | .memory) continue ;;
    lazy-lock.json) cp "$entry" "$cfg/" ;;
    *) ln -s "$entry" "$cfg/$(basename "$entry")" ;;
  esac
done
cp -r "$C/lua" "$cfg/lua"
# A submodule checkout when the config has one; the plugin checkout under test otherwise.
if [ -d "$C/submodules/lazy.nvim/lua" ]; then ln -s "$C/submodules" "$cfg/submodules"; else ln -s "$HOME/.config/nvim/submodules" "$cfg/submodules"; fi
# This checkout is the plugin under test (the config's dev path falls back to ~/dev/hosua).
[ -e "$cfg/submodules/formatter-picker.nvim" ] || [ "$root" = "$HOME/dev/hosua/formatter-picker.nvim" ] \
  || { mkdir -p "$LIVE_TMP/dev/hosua"; ln -s "$root" "$LIVE_TMP/dev/hosua/formatter-picker.nvim"; }
[ "$renderer" = popup ] && sed -i 's|^    opts = {|    opts = {\n      ui = "popup",|' "$cfg/lua/plugins/formatter-picker.lua"

choices_before=$(md5sum <"$C/lua/configs/formatter_choices.lua")
cd "$LIVE_PROJ" || exit 1
printf '{"a":1,"b":[1,2]}\n' >demo.fpdemo
smoke_start 140 36 env XDG_CONFIG_HOME="$LIVE_TMP/cfg" XDG_DATA_HOME="$LIVE_TMP/data" XDG_STATE_HOME="$LIVE_TMP/state" \
  nvim demo.fpdemo
sleep 3

echo "== $renderer: open the picker with <leader>fp"
smoke_type ' fp'
sleep 1
chk smoke_expect 'Pick a formatter'
chk smoke_expect 'prettierd'
chk smoke_reject 'E[0-9]+:'

if [ "$renderer" = opentui ]; then
  # opentui's window is a terminal job with its own search and keys; the pick flow is driven in
  # the popup renderer. Here: it draws the sections, the legend, the intro, and q closes it.
  chk smoke_expect 'How to read this window'
  chk smoke_expect "Don't format"
  chk smoke_expect 'Installed Mason formatters'
  chk smoke_expect 'q close'
  smoke_type q
  sleep 1
  chk smoke_reject 'Pick a formatter'
  smoke_type ':q!'
  smoke_keys Enter
  live_teardown
  exit $fail
fi

echo "== choose prettierd (search the list), this file only, highlight as jsonc"
smoke_keys / ; smoke_type 'prettierd'; smoke_keys Enter
smoke_keys Enter
sleep 1
chk smoke_expect 'Use .prettierd. for'
chk smoke_expect 'This file only'
smoke_keys Enter
sleep 1
chk smoke_expect 'Highlight as'
smoke_keys / ; smoke_type 'jsonc'; smoke_keys Enter
smoke_keys Enter
sleep 3
chk smoke_expect 'Formatter saved|saved in'
chk smoke_expect '"a": 1, "b": \[1, 2\]'
chk smoke_reject 'E[0-9]+:'
chk grep -q prettierd "$LIVE_PROJ/.nvim.lua"
chk grep -q jsonc "$LIVE_PROJ/.nvim.lua"
chk test "$(md5sum <"$C/lua/configs/formatter_choices.lua")" = "$choices_before"

echo "== format-on-save uses the saved choice"
smoke_keys Escape
sleep 6 # let the toast go
smoke_type 'ggdG'
smoke_type 'i{"z":[1,2],"y":{"k":3}}'
smoke_keys Escape
smoke_type ':w'
smoke_keys Enter
sleep 2
chk smoke_expect '"z": \[1, 2\]'
chk smoke_expect '"y": \{ "k": 3 \}'
chk smoke_reject 'E[0-9]+:'
smoke_type ':q!'
smoke_keys Enter
live_teardown
exit $fail
