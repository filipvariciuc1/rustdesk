#!/bin/bash
# release.sh: build what changed in rustdesk-power and install it on Filip's PC and phone.
#   ./release.sh                   build what changed (Rust dll, PC app, phone APK), then install
#   ./release.sh --install-pending only install builds that are waiting (the 15-min task runs this)
#   ./release.sh --setup           (re)create the post-commit hook and the two scheduled tasks
# Every commit on power-buttons runs it by itself (post-commit hook -> task RustDeskPowerReleaseNow).
# Never installs over a live remote session on the PC, or over the phone app while it is on screen:
# it marks the install pending and the 15-min task RustDeskPowerRelease retries it.
# Log: C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release/<UTC time>.log (latest.txt names it)
set -u
P=C:/dev/rustdesk-power; G=$P/.git; cd $P || exit 1
MODE=${1:-full}
ADB=C:/Users/Filip/AppData/Local/Microsoft/WinGet/Packages/Google.PlatformTools_Microsoft.Winget.Source_8wekyb3d8bbwe/platform-tools/adb.exe
LOGDIR=C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release
STATE=$G/release-state; LOCK=$G/release.lock; RERUN=$G/release.rerun
REL=$P/flutter/build/windows/x64/runner/Release
APK=$P/flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
PKG=church.maranatharo.rustdesk
HELPER='C:\dev\rustdesk-power\release-helper.ps1'
RUST_PATHS="src libs Cargo.toml Cargo.lock build.rs"

get() { grep -m1 "^$1=" "$STATE" 2>/dev/null | cut -d= -f2-; }
put() { touch "$STATE"; grep -v "^$1=" "$STATE" > "$STATE.tmp"; echo "$1=$2" >> "$STATE.tmp"; mv "$STATE.tmp" "$STATE"; }
say() { echo "[$(date +%T)] $*"; }
ps1() { powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$HELPER" "$@" | tr -d '\r'; }

if [ "$MODE" = --setup ]; then
  printf '#!/bin/sh\n# rustdesk-power: release every commit on power-buttons to the PC and phone (release.sh --setup wrote this)\n[ "$(git rev-parse --abbrev-ref HEAD)" = power-buttons ] || exit 0\nMSYS_NO_PATHCONV=1 schtasks.exe /run /tn RustDeskPowerReleaseNow >/dev/null 2>&1\necho "release: started RustDeskPowerReleaseNow (log: C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release/latest.txt)"\nexit 0\n' > "$G/hooks/post-commit"
  chmod +x "$G/hooks/post-commit"
  ps1 -Do setup; exit $?
fi

# Quick no-op for the 15-min task: nothing pending, no log, no lock.
if [ "$MODE" = --install-pending ] && [ "$(get pc_pending)" != 1 ] && [ "$(get phone_pending)" != 1 ]; then exit 0; fi

mkdir -p "$LOGDIR"
if ! mkdir "$LOCK" 2>/dev/null; then
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +150 2>/dev/null)" ]; then rm -rf "$LOCK"; mkdir "$LOCK" || exit 0
  else [ "$MODE" = full ] && touch "$RERUN"; echo "release already running; it will run again when done"; exit 0; fi
fi
trap 'rm -rf "$LOCK"' EXIT
TS=$(date -u +%Y-%m-%d-%H%M%S); LOG=$LOGDIR/$TS.log
echo "$LOG" > "$LOGDIR/latest.txt"
exec >>"$LOG" 2>&1 </dev/null  # a headless console as stdin makes flutter.bat exit 255
say "release.sh $MODE  HEAD $(git rev-parse --short HEAD)  log $LOG"

fp_rust() { { git rev-parse $(for p in $RUST_PATHS; do echo HEAD:$p; done); git diff HEAD -- $RUST_PATHS; } | sha1sum | cut -c1-12; }
fp_app() { { git rev-parse HEAD:flutter HEAD:android; git diff HEAD -- flutter android ':!flutter/pubspec.lock';
             git ls-files -o --exclude-standard -z flutter/lib android | xargs -0 -r sha1sum; } | sha1sum | cut -c1-12; }
mtime() { stat -c %Y "$1" 2>/dev/null || echo 0; }

# Phone: LAN first; the relay only when the phone is on Wi-Fi (the 32 MB APK eats mobile data otherwise).
phone_serial() {
  timeout 10 "$ADB" connect 192.168.0.67:5555 >/dev/null 2>&1
  if timeout 10 "$ADB" -s 192.168.0.67:5555 get-state 2>/dev/null | grep -q device; then echo 192.168.0.67:5555; return; fi
  if timeout 10 "$ADB" -s 127.0.0.1:15558 get-state 2>/dev/null | grep -q device &&
     timeout 15 "$ADB" -s 127.0.0.1:15558 shell cmd wifi status 2>/dev/null | grep -qi 'connected to'; then echo 127.0.0.1:15558; fi
}
phone_vc() { timeout 15 "$ADB" -s "$1" shell "dumpsys package $PKG | grep -m1 versionCode" 2>/dev/null | sed -n 's/.*versionCode=\([0-9]*\).*/\1/p'; }

build_pc() {  # $1 = 1 when Rust changed, $2 = 1 when the app changed
  local t0; t0=$(date +%s)
  if [ "$1" = 1 ]; then
    say "PC: cargo build (Rust changed)"
    ( export VCPKG_ROOT='C:\dev\tools\vcpkg' LIBCLANG_PATH='C:\dev\tools\llvm15\bin' PATH=/c/Users/Filip/.cargo/bin:$PATH
      cargo build --features flutter,hwcodec,vram --lib --release ) || { say "FAIL cargo build"; return 1; }
  fi
  say "PC: flutter build windows"
  local out; out=$(cd flutter && PATH=/c/dev/tools/flutter-rustdesk/bin:$PATH flutter build windows --release 2>&1); local rc=$?
  echo "$out" | tail -25
  if [ $rc != 0 ] || echo "$out" | grep -q 'Build process failed'; then say "FAIL flutter build windows (exit $rc)"; return 1; fi
  # app.so only changes when the Dart did, so the success line is the check, not its time.
  if ! echo "$out" | grep -q 'Built build.windows.x64.runner.Release.rustdesk.exe'; then say "FAIL no 'Built ...rustdesk.exe' line"; return 1; fi
  if ! cmp -s "$P/target/release/librustdesk.dll" "$REL/librustdesk.dll"; then say "FAIL Release dll != target dll"; return 1; fi
  say "PC build OK: app.so $(date -d @"$(mtime "$REL/data/app.so")" +%m/%d-%T), dll $(date -d @"$(mtime "$REL/librustdesk.dll")" +%m/%d-%T)"
}

build_phone() {
  local s vc last next t0; t0=$(date +%s); s=$(phone_serial)
  vc=; [ -n "$s" ] && vc=$(phone_vc "$s"); last=$(get phone_vc)
  next=$(( $( (echo "${vc:-0}"; echo "${last:-0}"; echo 2073) | sort -n | tail -1) + 1 ))
  # The arm64 split APK gets versionCode = 2000 + build number (--build-number 72 -> 2072).
  say "phone: build APK $next (build number $((next - 2000)); installed: ${vc:-unknown})"
  bash "$P/android/build-phone.sh" "$LOGDIR/$TS-phone" "$((next - 2000))" > "$LOGDIR/$TS-phone.log" 2>&1
  tail -6 "$LOGDIR/$TS-phone.log"
  if ! grep -q 'FLUTTER EXIT 0' "$LOGDIR/$TS-phone.log" || [ "$(mtime "$APK")" -lt "$t0" ]; then say "FAIL phone build (see $TS-phone.log)"; return 1; fi
  put phone_vc "$next"; say "phone build OK: $next"
}

install_pc() {
  local busy; busy=$(ps1 -Do busy)
  # The helper ends with "checked". Anything else, no answer at all included, means: do not install.
  if [ "$busy" != checked ]; then
    say "PC install WAITS (RustDesk in use: $(echo "${busy:-the check gave no answer}" | grep -vx checked | head -3 | tr '\n' ' '))"; return 2
  fi
  say "PC: install.ps1 -Force"
  local out; out=$(powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\dev\tools\rustdesk-power-app\install.ps1' -Force 2>&1 | tr -d '\r')
  echo "$out" | tail -15
  if echo "$out" | grep -q 'match=True' && echo "$out" | grep -q 'service: Running'; then put pc_pending 0; say "PC install OK"; return 0; fi
  say "FAIL PC install (stays pending)"; return 1
}

install_phone() {
  local s want got top; want=$(get phone_vc); s=$(phone_serial)
  if [ -z "$s" ]; then say "phone install WAITS (phone not on home LAN or Wi-Fi)"; return 2; fi
  top=$(timeout 15 "$ADB" -s "$s" shell "dumpsys activity activities | grep -m1 topResumedActivity" 2>/dev/null)
  if echo "$top" | grep -q "$PKG"; then say "phone install WAITS (RustDesk Church is open on the phone)"; return 2; fi
  got=$(phone_vc "$s")
  if [ "$got" = "$want" ]; then put phone_pending 0; say "phone already has $want"; return 0; fi
  say "phone: adb install -r $want via $s (has ${got:-none})"
  timeout 600 "$ADB" -s "$s" install -r "$APK" 2>&1 | tail -2
  got=$(phone_vc "$s")
  if [ "$got" = "$want" ]; then put phone_pending 0; say "phone install OK: versionCode $got"; return 0; fi
  say "FAIL phone install (has ${got:-none}, wanted $want; stays pending)"; return 1
}

release_once() {
  local rfp afp rust=0 app_pc=0 app_phone=0
  rfp=$(fp_rust); afp=$(fp_app)
  if [ -z "$(get rust)" ]; then  # first run: Rust is stale only if a Rust commit is newer than the built dll
    [ "$(git log -1 --format=%ct -- $RUST_PATHS)" -gt "$(mtime "$P/target/release/librustdesk.dll")" ] && rust=1 || put rust "$rfp"
  fi
  [ "$(get rust)" != "$rfp" ] && rust=1
  [ "$(get app_pc)" != "$afp" ] && app_pc=1
  [ "$(get app_phone)" != "$afp" ] && app_phone=1
  say "changed: rust=$rust pc_app=$app_pc phone_app=$app_phone (rust $rfp, app $afp)"
  if [ $rust = 1 ] || [ $app_pc = 1 ]; then
    if build_pc $rust $app_pc; then put rust "$rfp"; put app_pc "$afp"; put pc_pending 1; else RESULT_PC="build FAILED"; fi
  fi
  if [ $app_phone = 1 ]; then
    if build_phone; then put app_phone "$afp"; put phone_pending 1; else RESULT_PHONE="build FAILED"; fi
  fi
}

RESULT_PC=; RESULT_PHONE=
if [ "$MODE" = full ]; then
  while :; do rm -f "$RERUN"; release_once; [ -f "$RERUN" ] || break; say "new commit came in while building: again"; done
fi
if [ "$(get pc_pending)" = 1 ]; then install_pc; case $? in 0) RESULT_PC=installed;; 2) RESULT_PC=waiting;; *) RESULT_PC="install FAILED";; esac; fi
if [ "$(get phone_pending)" = 1 ]; then install_phone; case $? in 0) RESULT_PHONE="installed $(get phone_vc)";; 2) RESULT_PHONE=waiting;; *) RESULT_PHONE="install FAILED";; esac; fi
say "RESULT pc=${RESULT_PC:-up to date} phone=${RESULT_PHONE:-up to date}"
put last_result "$TS pc=${RESULT_PC:-up to date} phone=${RESULT_PHONE:-up to date}"
