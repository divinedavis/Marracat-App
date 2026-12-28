#!/usr/bin/env bash
# Sourced by every script that builds, tests or archives the app: picks Xcode
# 27.1 or newer. From April 2027 Apple only takes uploads built with the iOS 27
# SDK, and it warned on every build until then (ITMS-90725); the Mac's default
# Xcode (xcode-select) is still 26.x. Nothing here changes xcode-select; it only
# exports DEVELOPER_DIR for the calling script.
#
#   MARRACAT_XCODE=/Applications/Xcode-27.2.app ./scripts/ship.sh   # pick one by hand
#
# Exits the calling script with a clear message when no suitable Xcode is
# installed. Same script as Crease's and Velo Maps' (2026-12-28).

marracat_xcode_version() {   # prints "27.1" for an Xcode.app, or nothing
  "$1/Contents/Developer/usr/bin/xcodebuild" -version 2>/dev/null | awk '/^Xcode /{print $2; exit}'
}

marracat_xcode_ok() {        # Xcode 27.1 or newer
  local v; v=$(marracat_xcode_version "$1")
  [ -n "$v" ] && awk -v v="$v" 'BEGIN { split(v, p, "."); exit !((p[1] > 27) || (p[1] == 27 && p[2] + 0 >= 1)) }'
}

if [ -z "${MARRACAT_XCODE_READY:-}" ]; then
  _marracat_xcode=""
  if [ -n "${MARRACAT_XCODE:-}" ]; then
    marracat_xcode_ok "$MARRACAT_XCODE" || {
      echo "ERROR: MARRACAT_XCODE=$MARRACAT_XCODE is not Xcode 27.1 or newer (found: $(marracat_xcode_version "$MARRACAT_XCODE" || true))." >&2
      exit 1
    }
    _marracat_xcode="$MARRACAT_XCODE"
  fi
  # MARRACAT_XCODE_SEARCH: where to look (tests of this script point it elsewhere).
  for _x in ${MARRACAT_XCODE_SEARCH:-/Applications/Xcode-27.1*.app /Applications/Xcode-27*.app /Applications/Xcode.app /Applications/Xcode-beta.app}; do
    [ -z "$_marracat_xcode" ] || break
    [ -d "$_x" ] && marracat_xcode_ok "$_x" && _marracat_xcode="$_x"
  done
  if [ -z "$_marracat_xcode" ]; then
    echo "ERROR: Xcode 27.1 (or newer) is not installed. Marracat ships on the iOS 27 SDK, not" >&2
    echo "       with Xcode $(xcodebuild -version 2>/dev/null | awk '/^Xcode /{print $2; exit}'). Install Xcode 27.1 in /Applications," >&2
    echo "       or point MARRACAT_XCODE at it: MARRACAT_XCODE=/path/to/Xcode.app $0 ..." >&2
    exit 1
  fi
  export DEVELOPER_DIR="$_marracat_xcode/Contents/Developer"
  export MARRACAT_XCODE_READY=1
  echo "xcode: $(marracat_xcode_version "$_marracat_xcode") ($_marracat_xcode)" >&2
  unset _x _marracat_xcode
fi
