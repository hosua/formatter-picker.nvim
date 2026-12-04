#!/usr/bin/env bash
# The picker in a real TUI: the formatter list opens with its legend, survives a resize, the
# whole flow saves a choice into the scratch folder's .nvim.lua, and Esc/q abort leaves nothing.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=lib.sh
source tests/smoke/lib.sh

tmp=$(mktemp -d)
trap 'smoke_stop; rm -rf "$tmp"' EXIT
mkdir -p "$tmp/proj" "$tmp/data" "$tmp/state" "$tmp/cache" "$tmp/config"
echo 'print("hi")' >"$tmp/proj/a.lua"
export FP_SMOKE_CHOICES="$tmp/choices.lua"
# Formatters that pass the text through, so the format run after a save has something to call.
mkdir -p "$tmp/bin"
for f in stylua shfmt prettierd; do printf '#!/bin/sh\ncat\n' >"$tmp/bin/$f"; chmod +x "$tmp/bin/$f"; done
launch() {
  smoke_start "$1" "$2" env PATH="$tmp/bin:$PATH" XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" \
    XDG_CONFIG_HOME="$tmp/config" FP_SMOKE_CHOICES="$FP_SMOKE_CHOICES" \
    nvim -u tests/smoke/init.lua "$tmp/proj/a.lua"
  sleep 1
}

echo "== list opens at 120x40"
launch 120 40
smoke_keys ':FormatterPicker' Enter
smoke_expect 'Pick a formatter'
smoke_expect 'Matches filetype .lua.'
smoke_expect 'No formatter'
smoke_expect 'already formats with .stylua.'
smoke_expect 'j/k'
smoke_expect 'q/(<Esc>|Esc)'
smoke_reject 'E[0-9]+:'

echo "== resize to 80x24"
smoke_resize 80 24
smoke_expect 'Pick a formatter'
smoke_reject 'E[0-9]+:'

echo "== q aborts, nothing saved"
smoke_keys q
smoke_reject 'Pick a formatter'
[ ! -e "$tmp/proj/.nvim.lua" ] || { echo "  FAIL .nvim.lua written by an abort"; exit 1; }

echo "== the flow: shfmt for this file"
smoke_resize 120 40
smoke_keys ':FormatterPicker' Enter
# rows: No formatter, stylua (current, matches lua), then Other: prettierd, shfmt
smoke_keys j j j j
smoke_keys Enter
smoke_expect 'Use .shfmt. for'
smoke_expect 'This file only'
smoke_expect 'All files named'
smoke_keys Enter
smoke_expect 'Highlight as'
smoke_expect 'Keep .lua.'
smoke_keys Enter
smoke_expect 'Change formatter'
smoke_expect 'already using .stylua.'
smoke_expect 'Yes, use .shfmt.'
smoke_keys y
smoke_expect 'Formatter saved'
smoke_reject 'E[0-9]+:'
grep -q 'shfmt' "$tmp/proj/.nvim.lua" || { echo "  FAIL shfmt not in .nvim.lua"; exit 1; }
echo "  ok    saved in .nvim.lua"

echo "== a second pick marks the saved formatter and offers c to clear it"
sleep 1
smoke_keys ':FormatterPicker' Enter
smoke_expect 'already formats with .shfmt.'
smoke_expect 'c +clear saved choice'
smoke_keys q
smoke_stop
echo "ok smoke picker"
