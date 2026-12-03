#!/usr/bin/env bash
# Opens one Android device's screen with scrcpy, for the fork's Android tabs
# (flutter/lib/desktop/pages/android_tab.dart finds the window by its title
# and places it inside the tab).
#
#   droid-open.sh <finder.sh> <window title> [extra scrcpy args...]
#
# <finder.sh> prints "SERIAL=<adb serial>" as its last line (the check-phone
# finders: USB, then home LAN, then the relay), or is "tcp:<host:port>" for a
# device that always sits at one address. When no serial comes back, the
# finder's last words go to stdout (the tab shows them) and this exits 1.
set -u
finder=${1:?usage: droid-open.sh <finder.sh> <title> [scrcpy args]}
title=${2:?usage: droid-open.sh <finder.sh> <title> [scrcpy args]}
shift 2
# The tab reads this file's last lines when the device cannot be reached.
[ -n "${DROID_LOG:-}" ] && exec >"$DROID_LOG" 2>&1
case "$finder" in
  tcp:*) # a device at a fixed address (a TV): "tcp:<host:port>" needs no finder script
    addr=${finder#tcp:}
    out=$(adb connect "$addr" 2>&1)
    [ "$(adb -s "$addr" get-state 2>/dev/null | tr -d '\r')" = device ] && out="SERIAL=$addr" ;;
  *) out=$(bash "$finder" 2>&1) ;;
esac
serial=$(printf '%s\n' "$out" | grep '^SERIAL=' | tail -1 | cut -d= -f2 | tr -d '\r')
if [ -z "$serial" ]; then
  printf '%s\n' "$out" | grep -v '^SERIAL=' | tail -2
  exit 1
fi
# scrcpy ships its own, different adb; that one would restart the shared adb
# server and drop the relay forwards. Hand it the adb on PATH instead.
adb_path=$(command -v adb)
ADB=$(cygpath -w "$adb_path" 2>/dev/null || echo "$adb_path")
export ADB
echo "opening $serial"
exec scrcpy -s "$serial" --window-title "$title" "$@"
