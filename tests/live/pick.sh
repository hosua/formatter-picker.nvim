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
# The config's submodules, with this checkout standing in for formatter-picker.nvim (and any
# LIVE_SUBMODULE_OVERRIDES="opentui.nvim=/path popup.nvim=/path", e.g. a newer core).
subs="$C/submodules"
[ -d "$subs/lazy.nvim/lua" ] || subs="$HOME/.config/nvim/submodules"
mkdir -p "$cfg/submodules"
for entry in "$subs"/*; do [ -e "$entry" ] && ln -s "$entry" "$cfg/submodules/$(basename "$entry")"; done
ln -sfn "$root" "$cfg/submodules/formatter-picker.nvim"
for ov in ${LIVE_SUBMODULE_OVERRIDES:-}; do ln -sfn "${ov#*=}" "$cfg/submodules/${ov%%=*}"; done
[ "$renderer" = popup ] && sed -i 's|^    opts = {|    opts = {\n      ui = "popup",|' "$cfg/lua/plugins/formatter-picker.lua"

choices_before=$(md5sum <"$C/lua/configs/formatter_choices.lua")
cd "$LIVE_PROJ" || exit 1
printf '{"a":1,"b":[1,2]}\n' >demo.fpdemo
smoke_start 140 36 env XDG_CONFIG_HOME="$LIVE_TMP/cfg" XDG_DATA_HOME="$LIVE_TMP/data" XDG_STATE_HOME="$LIVE_TMP/state" \
  nvim demo.fpdemo
sleep 3

echo "== $renderer: open the picker with <leader>pf"
smoke_type ' pf'
sleep 1
chk smoke_expect 'Pick a formatter'
chk smoke_expect 'prettierd'
chk smoke_reject 'E[0-9]+:'

if [ "$renderer" = opentui ]; then
  # One window: scope row, the three sections, a legend with every key, a preview pane.
  chk smoke_expect 'Apply to'
  chk smoke_expect 'This file only'
  chk smoke_expect 'Available'
  chk smoke_expect 'Installable through Mason'
  chk smoke_expect 'Not applicable'
  chk smoke_expect 'i install'
  chk smoke_expect 'x clear'
  chk smoke_expect 'f format-on-save'
  chk smoke_expect 's scope|⇥ scope'
  echo "== search prettierd: the preview shows its diff against the buffer"
  smoke_keys / ; smoke_type 'prettierd'; smoke_keys Enter
  sleep 2
  chk smoke_expect '\+\{ "a": 1, "b": \[1, 2\] \}'
  echo "== s cycles the scope row"
  smoke_type s
  sleep 1
  chk smoke_expect '2/3'
  chk smoke_expect 'named'
  smoke_type s
  smoke_type s
  sleep 1
  chk smoke_expect 'This file only  \(1/3\)'
  echo "== Enter uses prettierd for this file, highlight as jsonc"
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
  echo "== reopen: x clears the choice for this scope after a danger confirm"
  sleep 6
  smoke_type ' pf'
  sleep 2
  smoke_type x
  sleep 1
  chk smoke_expect 'Clear saved choice'
  smoke_type y
  sleep 2
  chk smoke_reject 'E[0-9]+:'
  smoke_keys Escape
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
