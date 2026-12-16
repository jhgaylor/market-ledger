#!/usr/bin/env bash
# Checks the addon the way WoW will load it, from the TOC out:
#   1. every file MarketLedger.toc lists must exist (a listed-but-missing file fails; an unlisted file
#      is never loaded by WoW, so it isn't checked either);
#   2. each listed .lua file must parse with luac 5.1 (`luac -p`), WoW's Lua: a syntax error, or
#      5.2+ syntax such as `goto` or `//`, fails here before a player sees "error loading AddOn";
#   3. luacheck over the same files, with the repo root's .luacheckrc (WoW's and Auctionator's
#      globals, the addon's saved variables): a stray global, an unused variable, a shadowed one.
#
# Run from anywhere: .github/scripts/addon-check.sh
# Needs luac 5.1 (`luac5.1`, or `luac` if it reports 5.1) and luacheck on PATH; LUAC= and LUACHECK=
# override. CI.md says how to install them.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
ADDON="$ROOT/addon/MarketLedger"
TOC="$ADDON/MarketLedger.toc"

# Written by the companion app at run time (the guild's merged prices) and excluded from the public
# mirror by app/publish-source.sh: the only TOC entry allowed to be absent. Checked when present.
GENERATED=("Data/Feed.lua")

LUAC=${LUAC:-$(command -v luac5.1 || command -v luac || true)}
LUACHECK=${LUACHECK:-$(command -v luacheck || true)}
[ -n "$LUAC" ] || { echo "addon-check: no luac5.1 (or luac) on PATH; set LUAC=" >&2; exit 2; }
[ -n "$LUACHECK" ] || { echo "addon-check: no luacheck on PATH; set LUACHECK=" >&2; exit 2; }
case "$("$LUAC" -v 2>&1)" in
  *"Lua 5.1"*) ;;
  *) echo "addon-check: $LUAC is not Lua 5.1 ($("$LUAC" -v 2>&1)); WoW's Lua is 5.1" >&2; exit 2 ;;
esac

is_generated() { local f; for f in "${GENERATED[@]}"; do [ "$f" = "$1" ] && return 0; done; return 1; }

listed=()   # every file the TOC names, with WoW's backslashes turned into slashes
lua=()      # the .lua files among them that exist
fail=0
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}                               # a TOC may be CRLF
  line=${line#$'\xEF\xBB\xBF'}                     # or start with a BOM
  case "$line" in ''|'#'*) continue ;; esac        # blank, "## Key: value" or "# comment"
  line=$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's|\\|/|g')
  [ -n "$line" ] || continue
  listed+=("$line")
  if [ ! -f "$ADDON/$line" ]; then
    if is_generated "$line"; then
      echo "skip   $line (written by the app; not in this checkout)"
    else
      echo "MISSING $line (listed in MarketLedger.toc, not in addon/MarketLedger)" >&2
      fail=1
    fi
    continue
  fi
  case "$line" in
    *.lua) lua+=("$line") ;;
    *) echo "listed $line (not Lua; existence checked only)" ;;
  esac
done < "$TOC"

[ ${#listed[@]} -gt 0 ] || { echo "addon-check: $TOC lists no files" >&2; exit 1; }
echo "TOC lists ${#listed[@]} files; ${#lua[@]} Lua files to check"

for f in "${lua[@]}"; do
  if "$LUAC" -p "$ADDON/$f"; then
    echo "parse  $f"
  else
    echo "PARSE FAILED $f (luac 5.1)" >&2
    fail=1
  fi
done
[ $fail -eq 0 ] || exit 1

# From the repo root, with repo-relative paths, so the per-file entries in .luacheckrc match.
echo "luacheck ${#lua[@]} files with .luacheckrc"
cd "$ROOT"
"$LUACHECK" --config .luacheckrc --codes "${lua[@]/#/addon/MarketLedger/}"
