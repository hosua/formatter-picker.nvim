#!/usr/bin/env bash
# What the tapes run: the plugin alone (tests/smoke/init.lua: a fake Mason registry and pass-through
# formatters on PATH, no user config) on a scratch repo in a temp dir. Nothing of the user's is read
# or written; the saved choice lands in the scratch repo's .nvim.lua.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/proj" "$tmp/bin" "$tmp/data" "$tmp/state" "$tmp/cache" "$tmp/config"
git -C "$tmp/proj" init -q
for f in stylua shfmt prettierd; do printf '#!/bin/sh\ncat\n' >"$tmp/bin/$f"; chmod +x "$tmp/bin/$f"; done
printf 'local   greeting   =   "hello"\nprint( greeting )\n' >"$tmp/proj/hello.lua"
cd "$tmp/proj"
PATH="$tmp/bin:$PATH" XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" \
  XDG_CONFIG_HOME="$tmp/config" FP_SMOKE_CHOICES="$tmp/choices.lua" \
  nvim -u "$root/tests/smoke/init.lua" hello.lua
