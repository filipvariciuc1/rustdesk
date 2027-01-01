#!/bin/bash
# release.sh: build what changed in rustdesk-power and install it on Filip's PC and phone.
#   ./release.sh                   build the last commit (only what changed: Rust dll, PC app, phone APK), then install
#   ./release.sh --with-edits      the same, with the edits that are not committed yet: to try them on his devices
#   ./release.sh --install-pending what the 15-min task runs: install builds that wait, finish what was put off
#   ./release.sh --setup           (re)create the git hooks and the two scheduled tasks
# Every commit, merge or pull on power-buttons runs it by itself (git hook -> task RustDeskPowerReleaseNow).
# Never installs over a live remote session on the PC, or over the phone app while it is on screen:
# it marks the install pending and the 15-min task RustDeskPowerRelease retries it.
# Never ships unfinished edits of another session: while files are edited and not committed, it waits.
# Never builds or installs while the folder is on another branch, or half way through a merge, rebase or cherry-pick.
# A build that fails, or is cut off, is tried once more by the 15-min task and never installed. A PC install that fails is
# tried three times in all, and then every six hours while it leaves the PC without its service. A phone install that
# fails is tried three times. What is given up, or has waited for a day, Filip is told once (a Windows notification, when he is at the PC).
# Tests: tests/release/ (nothing real is built or installed).
# Log: C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release/<UTC time>.log (latest.txt names it)
set -u
P=C:/dev/rustdesk-power; G=$P/.git; cd $P || exit 1
MODE=${1:-full}
ADB=C:/Users/Filip/AppData/Local/Microsoft/WinGet/Packages/Google.PlatformTools_Microsoft.Winget.Source_8wekyb3d8bbwe/platform-tools/adb.exe
LOGDIR=C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release
STATE=$G/release-state; LOCK=$G/release.lock; RERUN=$G/release.rerun
REL=$P/flutter/build/windows/x64/runner/Release
DLL=$P/target/release/librustdesk.dll
PROG='C:/Program Files/RustDesk'
APK=$P/flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
PKG=church.maranatharo.rustdesk
HELPER='C:\dev\rustdesk-power\release-helper.ps1'
RUST_PATHS="src libs Cargo.toml Cargo.lock build.rs"

# The state file. For pc and phone: *_pending=1 a good build waits to be installed, *_build=ok|failed the last build
# (failed = also cut off half way), *_tries builds of this commit so far,
# *_told=1 Filip knows that it was given up. pc_sig, rust_sig = the files that were built.
# pc_installs = tries to install the PC build that waits, pc_install_at = when the last one failed, pc_install_told = what
# Filip knows of it: 1 that it was given up, down that it left the PC without its service.
# pc_service=down the service did not run after one, or nobody has looked yet.
# phone_sig = the phone app that was built. phone_installs, phone_install_told = as for the PC, but only tries that failed.
# wait_clean=1 a build is put off. wait_since, wait_told = since when nothing can go out (0 = not now), and if Filip knows.
# pc_wait_since, pc_wait_told = the same for a PC install that waits because RustDesk looks in use.
get() { grep -m1 "^$1=" "$STATE" 2>/dev/null | cut -d= -f2-; }
num() { local n; n=$(get "$1"); echo "${n:-0}"; }
put() { touch "$STATE"; grep -v "^$1=" "$STATE" > "$STATE.tmp"; echo "$1=$2" >> "$STATE.tmp"; mv "$STATE.tmp" "$STATE"; }
say() { echo "[$(date +%T)] $*"; }
ps1() { powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$HELPER" "$@" | tr -d '\r'; }
# Yes only when it was shown while he was at the PC. Nobody may write down that he knows before that: what he does not
# know, the next run tells.
tell() {
  local out; out=$(ps1 -Do tell -Text "$1")
  if echo "$out" | grep -qx told; then say "told Filip: $1"; return 0; fi
  say "could NOT tell Filip (${out:-no answer}), the next run tries again: $1"; return 1
}

write_hook() {  # $1 = hook, $2 = extra line
  printf '#!/bin/sh\n# rustdesk-power: release every commit on power-buttons to the PC and phone (release.sh --setup wrote this)\n%s[ "$(git rev-parse --abbrev-ref HEAD)" = power-buttons ] || exit 0\nMSYS_NO_PATHCONV=1 schtasks.exe /run /tn RustDeskPowerReleaseNow >/dev/null 2>&1\necho "release: started RustDeskPowerReleaseNow (log: C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release/latest.txt)"\nexit 0\n' "${2:-}" > "$G/hooks/$1"
  chmod +x "$G/hooks/$1"
}
if [ "$MODE" = --setup ]; then
  # Git runs post-commit for a commit only: a merge or a plain pull runs post-merge, a pull with rebase post-rewrite
  # (which also runs after "commit --amend", where post-commit already did the work).
  write_hook post-commit; write_hook post-merge; write_hook post-rewrite '[ "${1:-}" = rebase ] || exit 0
'
  ps1 -Do setup; exit $?
fi

# Only power-buttons goes live, and never while git is half way through something. Prints what is wrong, or nothing.
off_branch() {
  local b f; b=$(git symbolic-ref -q --short HEAD)
  [ "$b" = power-buttons ] || { echo "git is on ${b:-no branch}, not on power-buttons"; return; }
  for f in rebase-merge rebase-apply sequencer MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    [ ! -e "$G/$f" ] || { echo "git is half way through a merge, rebase or cherry-pick"; return; }
  done
}
# Edits that are not committed, in what goes into a build (new files included).
dirty() { git --no-optional-locks status --porcelain -- $RUST_PATHS flutter android ':!flutter/pubspec.lock' 2>/dev/null || echo "?? (git status gives no answer)"; }
retry() { [ "$(get "$1_build")" = failed ] && [ "$(num "$1_tries")" -lt 2 ]; }
# Given up, and Filip does not know yet.
gave_up() { [ "$(get "$1_build")" = failed ] && [ "$(num "$1_tries")" -ge 2 ] && [ "$(get "$1_told")" != 1 ]; }
# A phone build that was killed leaves its own edits in the tree, which would look like someone's work, and a note of them
# in .git/phone-build. build-phone.sh takes out what is in that note, and nothing while the build still runs.
undo_cut_off() {
  [ -d "$G/phone-build" ] || return 0
  say "a phone build left its edits: $(bash "$P/android/build-phone.sh" --undo 2>&1 | tail -1)"
}
build_owed() { retry pc || retry phone || [ "$(get wait_clean)" = 1 ]; }
# The limit of three does not hold while the service does not run: a service that is gone cannot be started, only an install
# brings it back. But every try closes RustDesk, and some causes stay ("Stop service" in its settings): one every six hours.
install_pc_due() {
  [ "$(get pc_pending)" = 1 ] || return 1
  [ "$(num pc_installs)" -lt 3 ] || { [ "$(get pc_service)" = down ] && [ $(($(date +%s) - $(num pc_install_at))) -ge 21600 ]; }
}
install_phone_due() { [ "$(get phone_pending)" = 1 ] && [ "$(num phone_installs)" -lt 3 ]; }
install_gave_up() { [ "$(get "$1_pending")" = 1 ] && [ "$(num "$1_installs")" -ge 3 ] && [ "$(get "$1_install_told")" != 1 ]; }  # $1 = pc or phone
installs() { install_pc_due || install_phone_due; }
owed() { installs || build_owed; }
# What stops a release now, or nothing. Edits stop a build, not the install of a good one.
held() {
  local h; h=$(off_branch)
  if [ -z "$h" ] && ! installs && [ ! -f "$RERUN" ]; then h=$(dirty); fi
  echo "$h"
}
# Something to say about the wait: it is new, or it has lasted a day and Filip does not know.
wait_news() {  # $1 = nothing, or pc_ for the PC install
  local since; since=$(num "${1:-}wait_since")
  [ "$since" = 0 ] || { [ "$(get "${1:-}wait_told")" != 1 ] && [ $(($(date +%s) - since)) -ge 86400 ]; }
}
# For the 15-min task: is there something to do now. Only reads, so it needs no lock.
work() {
  if gave_up pc || gave_up phone || install_gave_up pc || install_gave_up phone || [ "$(get pc_service)" = down ]; then return 0; fi
  owed || [ -f "$RERUN" ] || return 1
  [ -z "$(held)" ] || wait_news
}
# Nothing to do: no log, no lock.
if [ "$MODE" = --install-pending ]; then undo_cut_off; work || exit 0; fi

mkdir -p "$LOGDIR"
# The run that holds the lock is gone (PC restart, task ended): its bash.exe does not run any more.
lock_dead() {
  local pid out; pid=$(cat "$LOCK/pid" 2>/dev/null); [ -n "$pid" ] || return 1
  out=$(tasklist.exe //FI "PID eq $pid" //NH 2>/dev/null); [ -n "$out" ] && ! echo "$out" | grep -qi '^bash\.exe'
}
if ! mkdir "$LOCK" 2>/dev/null; then
  if lock_dead || [ -n "$(find "$LOCK" -maxdepth 0 -mmin +150 2>/dev/null)" ]; then rm -rf "$LOCK"; mkdir "$LOCK" || exit 0
  else
    [ "$MODE" != --install-pending ] && [ ! -f "$RERUN" ] && echo "$MODE" > "$RERUN"
    echo "release already running; it will run again when done"; exit 0
  fi
fi
trap 'rm -rf "$LOCK"' EXIT
cat /proc/$$/winpid > "$LOCK/pid"
TS=$(date -u +%Y-%m-%d-%H%M%S); LOG=$LOGDIR/$TS.log
echo "$LOG" > "$LOGDIR/latest.txt"
exec >>"$LOG" 2>&1 </dev/null  # a headless console as stdin makes flutter.bat exit 255
say "release.sh $MODE  HEAD $(git rev-parse --short HEAD)  log $LOG"

# Fingerprints of what goes into a build. "clean" = of the commit alone, as if nothing were edited.
fp_rust() { { git rev-parse $(for p in $RUST_PATHS; do echo HEAD:$p; done); [ "${1:-}" = clean ] || git diff HEAD -- $RUST_PATHS; } | sha1sum | cut -c1-12; }
fp_app() { { git rev-parse HEAD:flutter HEAD:android
             if [ "${1:-}" != clean ]; then
               git diff HEAD -- flutter android ':!flutter/pubspec.lock'
               git ls-files -o --exclude-standard -z flutter/lib android | xargs -0 -r sha1sum
             fi; } | sha1sum | cut -c1-12; }
sig() { cat "$@" 2>/dev/null | sha1sum | cut -c1-12; }
pc_sig() { local d=${1:-$REL}; sig "$d/data/app.so" "$d/librustdesk.dll" "$d/rustdesk.exe"; }  # $1 = folder, default: the build
mtime() { stat -c %Y "$1" 2>/dev/null || echo 0; }

# Phone: LAN first; the relay only when the phone is on Wi-Fi (the 32 MB APK eats mobile data otherwise).
phone_serial() {
  timeout 10 "$ADB" connect 192.168.0.67:5555 >/dev/null 2>&1
  if timeout 10 "$ADB" -s 192.168.0.67:5555 get-state 2>/dev/null | grep -q device; then echo 192.168.0.67:5555; return; fi
  if timeout 10 "$ADB" -s 127.0.0.1:15558 get-state 2>/dev/null | grep -q device &&
     timeout 15 "$ADB" -s 127.0.0.1:15558 shell cmd wifi status 2>/dev/null | grep -qi 'connected to'; then echo 127.0.0.1:15558; fi
}
phone_vc() { timeout 15 "$ADB" -s "$1" shell "dumpsys package $PKG | grep -m1 versionCode" 2>/dev/null | sed -n 's/.*versionCode=\([0-9]*\).*/\1/p'; }

build_pc() {  # $1 = 1 when Rust changed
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
  if ! cmp -s "$DLL" "$REL/librustdesk.dll"; then say "FAIL Release dll != target dll"; return 1; fi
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
  local want why n; want=$(get pc_sig); why=$(off_branch)
  if [ -n "$why" ]; then say "PC install WAITS ($why)"; return 2; fi
  if [ -n "$want" ] && [ "$(pc_sig)" != "$want" ]; then
    say "PC: the Release folder no longer holds the build that was waiting (built by hand since?): not installing it, building again"
    put pc_pending 0; put pc_build failed; put pc_tries 0; return 3
  fi
  local busy; busy=$(ps1 -Do busy)
  # The helper says "checked" and nothing else. A session, "unknown" or no answer at all means: do not install.
  if [ "$busy" != checked ]; then
    why=$(echo "${busy:-unknown: the check gave no answer}" | grep -vx checked)
    say "PC install WAITS ($(echo "$why" | head -3 | tr '\n' ' '))"; PC_WAITS=1
    # What looks like a session may be none, and then only a new start of RustDesk ends the wait.
    wait_tell pc_ "RustDesk on the PC looks in use ($(echo "$why" | head -1 | cut -c1-75)); if it is not, restart the PC"; return 2
  fi
  # An install that is cut off counts too, and may have taken the service along: the next run looks at it.
  # One of the first three that is cut off goes again at once, a later one not: the install itself may take the PC down.
  n=$(($(num pc_installs) + 1)); put pc_installs $n; put pc_service down; put pc_install_at $((n > 3 ? $(date +%s) : 0))
  say "PC: install.ps1 -Force (try $n)"
  local out; out=$(powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\dev\tools\rustdesk-power-app\install.ps1' -Force 2>&1 | tr -d '\r')
  echo "$out" | tail -15
  # install.ps1 looks at the time of app.so only, and that stays the same when only Rust changed.
  why=; [ "$(pc_sig "$PROG")" = "${want:-$(pc_sig)}" ] || why=" (not all files that were built are in $PROG)"
  if [ -z "$why" ] && echo "$out" | grep -q 'match=True' && echo "$out" | grep -q 'service: Running'; then put pc_pending 0; put pc_installs 0; put pc_service ok; say "PC install OK"; return 0; fi
  say "FAIL PC install$why"; put pc_install_at "$(date +%s)"; install_failed; return 1
}
# The service is the way into this PC from outside. Starts it when it stands still; the 15-min task does that again and
# again while it does not run, also when the install itself was given up.
mend_service() {
  SVC=$(ps1 -Do service | tail -1); SVC=${SVC:-no answer}; say "service: $SVC"
  if [ "$SVC" = Running ]; then put pc_service ok; else put pc_service down; fi
}
# There are three tries while the service runs. Filip is told at once when it does not run, else when the last try failed.
# Each of the two once per build, and again only when it changes: knowing the one must not hide the other.
install_failed() { mend_service; tell_pc_install; }
tell_pc_install() {
  if [ "$(get pc_service)" = down ]; then
    [ "$(get pc_install_told)" != down ] || return 0
    tell "RustDesk on the PC could not be updated and its service is not running (${SVC:-no answer}), so this PC may not be reachable from outside. To repair it, run C:\dev\tools\rustdesk-power-app\install.ps1 on the PC." && put pc_install_told down
  elif install_gave_up pc; then
    tell "RustDesk on the PC could not be updated, tried 3 times. Its service is running. The next update tries again." && put pc_install_told 1
  fi
  return 0
}

install_phone() {
  local s want got top why; why=$(off_branch)
  if [ -n "$why" ]; then say "phone install WAITS ($why)"; return 2; fi
  want=$(get phone_vc); s=$(phone_serial)
  if [ -z "$s" ]; then say "phone install WAITS (phone not on home LAN or Wi-Fi)"; return 2; fi
  top=$(timeout 15 "$ADB" -s "$s" shell "dumpsys activity activities | grep -m1 topResumedActivity" 2>/dev/null)
  if echo "$top" | grep -q "$PKG"; then say "phone install WAITS (RustDesk Church is open on the phone)"; return 2; fi
  got=$(phone_vc "$s")
  if [ "$got" = "$want" ]; then put phone_pending 0; put phone_installs 0; say "phone already has $want"; return 0; fi
  if [ -n "$(get phone_sig)" ] && [ "$(sig "$APK")" != "$(get phone_sig)" ]; then
    say "phone: the app in the build folder is not the one that was waiting (built by hand since?): not installing it, building again"
    put phone_pending 0; put phone_build failed; put phone_tries 0; return 3
  fi
  say "phone: adb install -r $want via $s (has ${got:-none})"
  timeout 600 "$ADB" -s "$s" install -r "$APK" 2>&1 | tail -2
  got=$(phone_vc "$s")
  if [ "$got" = "$want" ]; then put phone_pending 0; put phone_installs 0; say "phone install OK: versionCode $got"; return 0; fi
  put phone_installs $(($(num phone_installs) + 1))
  say "FAIL phone install (has ${got:-none}, wanted $want; try $(num phone_installs) of 3)"; tell_phone_install; return 1
}
# No room, or another signature: it would fail for ever, and every try sends the whole app to the phone. Told once per build.
tell_phone_install() {
  install_gave_up phone || return 0
  tell "RustDesk on the phone could not be installed, tried 3 times. It keeps the version it has. The next update tries again." && put phone_install_told 1
  return 0
}

# A build that failed twice, or was cut off twice, is given up: Filip is told, once.
tell_gave_up() {
  local d name
  for d in pc phone; do
    gave_up $d || continue
    [ $d = pc ] && name=PC || name=phone
    tell "RustDesk on the $name could not be updated, tried twice. It keeps the version it has." && put "${d}_told" 1
  done
}
# The files changed while they were being built: the build is not of the commit. Not a failed try.
moved() { put "$1_tries" $(($(num "$1_tries") - 1)); put wait_clean 1; say "files changed during the build: not installing it"; }

# Nothing can go out while this lasts. The 15-min task logs it once; after a day Filip gets a notification, once.
# The wait is over when a run ends without coming here (see main).
wait_on() {  # $1 = what stops it, one per line; $2 = the same for Filip
  WAITS=1
  if wait_news || [ "$MODE" != --install-pending ]; then say "release WAITS for:"; echo "$1" | head -20; fi
  wait_tell '' "in C:\dev\rustdesk-power $2"
}
wait_tell() {  # $1 = as for wait_news; $2 = why, for Filip
  if [ "$(num "$1wait_since")" = 0 ]; then put "$1wait_since" "$(date +%s)"; put "$1wait_told" 0
  elif wait_news "$1"; then
    tell "A RustDesk update has been waiting since $(date -d "@$(num "$1wait_since")" '+%m/%d/%Y %I:%M %p'), because $2. It goes out by itself once that is settled." && put "$1wait_told" 1
  fi
  return 0
}
edits_text() {  # $1 = lines of git status
  local n first; n=$(echo "$1" | wc -l); first=$(echo "$1" | head -1 | cut -c4-51)
  if [ "$n" = 1 ]; then echo "$first is new or changed, and not committed"; else echo "$n files are new or changed, and not committed, the first is $first"; fi
}

release_once() {
  local rfp afp rust=0 app_pc=0 app_phone=0 edits
  undo_cut_off
  rfp=$(fp_rust); afp=$(fp_app); edits=$(dirty)
  if [ -n "$edits" ] && [ "$MODE" != --with-edits ]; then
    if [ "$(get rust)$(get app_pc)$(get app_phone)" = "$(fp_rust clean)$(fp_app clean)$(fp_app clean)" ] && ! retry pc && ! retry phone; then
      put wait_clean 0; say "nothing to build in this commit"; return
    fi
    put wait_clean 1; RESULT_PC="waiting for edits to be committed"; RESULT_PHONE=$RESULT_PC
    wait_on "$edits" "$(edits_text "$edits")"; return  # --with-edits builds them anyway
  fi
  put wait_clean 0
  if [ -z "$(get rust)" ]; then  # first run: Rust is stale only if a Rust commit is newer than the built dll
    [ "$(git log -1 --format=%ct -- $RUST_PATHS)" -gt "$(mtime "$DLL")" ] && rust=1 || put rust "$rfp"
  fi
  [ "$(get rust)" != "$rfp" ] && rust=1
  # Someone built the dll by hand since, perhaps from edits that were never committed.
  [ -n "$(get rust_sig)" ] && [ "$(get rust_sig)" != "$(sig "$DLL")" ] && rust=1
  [ "$(get app_pc)" != "$afp" ] && app_pc=1
  [ "$(get app_phone)" != "$afp" ] && app_phone=1
  [ $app_phone = 0 ] || put phone_build failed  # owed from here on, also when the PC build before it is cut off
  say "changed: rust=$rust pc_app=$app_pc phone_app=$app_phone (rust $rfp, app $afp)"
  if [ $rust = 1 ] || [ $app_pc = 1 ] || [ "$(get pc_build)" = failed ]; then
    if [ "$(num pc_tries)" -ge 2 ]; then RESULT_PC="build FAILED twice, waits for the next commit"; else
      # While the service is missing, the older build that waits to bring it back goes in first: the new one may fail.
      if [ "$(get pc_service)" = down ] && install_pc_due; then install_pc; PC_WAITS=; fi
      # Stays like this when the build is cut off. An older build that waited is gone too: the folder can now
      # hold half of the new build and half of the old.
      put pc_pending 0; put pc_build failed; put pc_tries $(($(num pc_tries) + 1))
      if ! build_pc $rust; then RESULT_PC="build FAILED"; tell_gave_up
      elif [ "$MODE" != --with-edits ] && [ "$(fp_rust)$(fp_app)" != "$rfp$afp" ]; then RESULT_PC="files changed during the build"; moved pc
      else put rust "$rfp"; put rust_sig "$(sig "$DLL")"; put app_pc "$afp"; put pc_sig "$(pc_sig)"; put pc_build ok; put pc_pending 1; put pc_installs 0; put pc_install_told 0; fi
    fi
  fi
  if [ $app_phone = 1 ] || [ "$(get phone_build)" = failed ]; then
    if [ "$(num phone_tries)" -ge 2 ]; then RESULT_PHONE="build FAILED twice, waits for the next commit"
    elif [ -n "$(off_branch)" ]; then put wait_clean 1; RESULT_PHONE=waiting; say "phone build WAITS ($(off_branch))"; else
      put phone_pending 0; put phone_build failed; put phone_tries $(($(num phone_tries) + 1))
      if ! build_phone; then RESULT_PHONE="build FAILED"; tell_gave_up
      elif [ "$MODE" != --with-edits ] && [ "$(fp_app)" != "$afp" ]; then RESULT_PHONE="files changed during the build"; moved phone
      else put app_phone "$afp"; put phone_sig "$(sig "$APK")"; put phone_build ok; put phone_pending 1; put phone_installs 0; put phone_install_told 0; fi
    fi
  fi
}

install_waiting() {
  if install_pc_due; then
    install_pc; case $? in 0) RESULT_PC=installed;; 2) RESULT_PC=waiting;; 3) RESULT_PC="build replaced, building again";; *) RESULT_PC="install FAILED";; esac
  fi
  if install_phone_due; then
    install_phone; case $? in 0) RESULT_PHONE="installed $(get phone_vc)";; 2) RESULT_PHONE=waiting;; 3) RESULT_PHONE="build replaced, building again";; *) RESULT_PHONE="install FAILED";; esac
  fi
}

# The result of a half for which this run did nothing.
idle() {
  if [ "$(get "$1_build")" = failed ]; then echo "build FAILED, waits for the next commit"
  elif [ "$(get "$1_pending")" = 1 ]; then
    if [ "$1" = pc ] && [ "$(get pc_service)" = down ]; then echo "install FAILED 3 times or more, tried every 6 hours"; else echo "install FAILED 3 times, waits for the next commit"; fi
  else echo "up to date"; fi
}

# Is everything on hold because of the branch. A commit that comes in then is remembered: it goes out later.
stopped() {
  local why; why=$(off_branch)
  # A pull or a cherry-pick starts its release a moment before git has tidied up.
  if [ -n "$why" ] && [ "$MODE" != --install-pending ]; then sleep 5; why=$(off_branch); fi
  [ -n "$why" ] || return 1
  [ "$MODE" = --install-pending ] || put wait_clean 1
  RESULT_PC="waiting, $why"; RESULT_PHONE=$RESULT_PC; wait_on "$why" "$why"
}

main() {
  [ "$MODE" = --install-pending ] && [ -f "$RERUN" ] && MODE=full  # a commit that a cut-off run never saw.
  # Never --with-edits here, also when that was asked for: by now other edits may lie there, half finished.
  while :; do
    RESULT_PC=; RESULT_PHONE=; WAITS=; PC_WAITS=; rm -f "$RERUN"
    if [ "$MODE" != --install-pending ]; then put pc_tries 0; put phone_tries 0; put pc_told 0; put phone_told 0
      [ "$(num pc_installs)" -lt 3 ] || put pc_installs 2  # a build whose install was given up: one more try per commit
      [ "$(num phone_installs)" -lt 3 ] || put phone_installs 2
    fi
    tell_gave_up; tell_phone_install
    if install_gave_up pc || [ "$(get pc_service)" = down ]; then mend_service; fi
    if [ "$MODE" = --install-pending ] && ! owed; then break; fi  # there was only something to tell
    if stopped; then break; fi
    if [ "$MODE" != --install-pending ] || build_owed; then release_once; fi
    [ -f "$RERUN" ] || install_waiting
    [ -f "$RERUN" ] || break
    MODE=$(cat "$RERUN"); say "a new commit came in meanwhile: again"
  done
  tell_pc_install  # at the end: the install of this run may have repaired it
  [ -n "$WAITS" ] || put wait_since 0
  [ -n "$PC_WAITS" ] || put pc_wait_since 0
  : "${RESULT_PC:=$(idle pc)}" "${RESULT_PHONE:=$(idle phone)}"
  say "RESULT pc=$RESULT_PC phone=$RESULT_PHONE"
  put last_result "$TS pc=$RESULT_PC phone=$RESULT_PHONE"
}
main; exit  # on one line: bash has read all of the file by now, so a commit that changes it cannot break this run
