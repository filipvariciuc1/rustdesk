#!/usr/bin/env bash
# The PIN pad of a device tab (flutter/lib/desktop/pages/android_tab.dart).
# A lock screen's PIN pad is FLAG_SECURE: every mirror shows it black. The
# fork draws its own pad and sends each press here as a key event.
#
#   droid-pin.sh show <serial>...     wake the device, swipe up to its PIN pad
#   droid-pin.sh keys <key>... -- <serial>...
#                                     keys: 0-9, del, ok (several in one go)
#   droid-pin.sh secure <serial>...   "OK secure" when the window in front is
#                                     FLAG_SECURE (Disney+, a PIN screen): every
#                                     mirror shows it black
#
# The first serial that `adb devices` lists as "device" is used. The last
# line of output is what the tab shows: "OK [words]" when it worked (conhost
# --headless drops the exit code), else what went wrong. The PIN
# itself is never written anywhere: keys go straight to adb.
set -u
[ -n "${DROID_LOG:-}" ] && exec >"$DROID_LOG" 2>&1
act=${1:?usage: droid-pin.sh show|keys ...}
shift
keys=()
if [ "$act" = keys ]; then
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    case "$1" in
      [0-9]) keys+=("KEYCODE_$1") ;;
      del) keys+=(KEYCODE_DEL) ;;
      ok) keys+=(KEYCODE_ENTER) ;;
      *) echo "Unknown key."; exit 1 ;;
    esac
    shift
  done
  [ "${1:-}" = -- ] && shift
fi
online=$(adb devices 2>/dev/null | tr -d '\r' | awk '$2=="device"{print $1}')
s=
for c in "$@"; do
  if printf '%s\n' "$online" | grep -qxF -- "$c"; then s=$c; break; fi
done
if [ -z "$s" ]; then echo "Not connected. Close the tab and open it again."; exit 1; fi

# True while the lock screen shows.
locked() {
  local n
  n=$(adb -s "$s" shell dumpsys window 2>/dev/null | tr -d '\r' |
    grep -cE 'mDreamingLockscreen=true|isKeyguardShowing=true|mShowingLockscreen=true|KeyguardShowing=true')
  [ "${n:-0}" -gt 0 ]
}

case "$act" in
  show)
    adb -s "$s" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
    sleep 0.6
    if ! locked; then echo "OK It is already unlocked."; exit 0; fi
    # Natural size, last line wins (an override size comes after the physical one).
    read -r w h < <(adb -s "$s" shell wm size 2>/dev/null | tr -d '\r' |
      sed -n 's/.*: *\([0-9]*\)x\([0-9]*\).*/\1 \2/p' | tail -1)
    if [ -z "${w:-}" ] || [ -z "${h:-}" ]; then echo "Could not read the screen size."; exit 1; fi
    adb -s "$s" shell input swipe $((w / 2)) $((h * 88 / 100)) $((w / 2)) $((h * 30 / 100)) 300 ||
      { echo "Could not swipe up."; exit 1; }
    # A device with no PIN unlocks on the swipe itself.
    sleep 0.8
    if ! locked; then echo "OK Unlocked."; exit 0; fi
    echo "OK PIN screen is open. It shows black here: type your PIN."
    ;;
  keys)
    [ ${#keys[@]} -eq 0 ] && { echo OK; exit 0; }
    adb -s "$s" shell input keyevent "${keys[@]}" || { echo "Could not send. Try again."; exit 1; }
    echo "OK"
    ;;
  secure)
    # The focused window's block in `dumpsys window`: its " fl=" line
    # lists SECURE. One adb call, filtered on the device.
    d=$(adb -s "$s" shell "dumpsys window | grep -E 'Window #|mCurrentFocus=| fl='" 2>/dev/null | tr -d '\r')
    f=$(printf '%s\n' "$d" | sed -n 's/.*mCurrentFocus=Window{\([0-9a-f]*\) .*/\1/p' | tail -1)
    [ -z "$f" ] && { echo OK; exit 0; }
    if printf '%s\n' "$d" | awk -v f="Window{$f " '
        index($0, "Window #") { on = index($0, f) > 0; next }
        on && / fl=/ && /SECURE/ { x = 1 }
        END { exit !x }'; then
      echo "OK secure"
    else
      echo OK
    fi
    ;;
  *) echo "Unknown action."; exit 1 ;;
esac
