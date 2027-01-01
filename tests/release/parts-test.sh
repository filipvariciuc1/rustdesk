#!/bin/bash
# Tests single functions of release.sh, each alone, in a scratch git folder. Everything that would build, install, start,
# ask or show something is a stand-in that only writes down that it was called. Quick; release-test.sh tests the whole.
#   bash tests/release/parts-test.sh [path of a release.sh, default: the one of this checkout]
ROOT=$(cygpath -m "$(cd "$(dirname "$0")/../.." && pwd)"); SRC=$(cygpath -m "${1:-$ROOT/release.sh}"); BAD=0
W=$(cygpath -m "$(mktemp -d)"); trap 'cd /; rm -rf "$W"' EXIT
P=$W/repo; G=$P/.git; STATE=$G/release-state; RERUN=$G/release.rerun; CALLS=$W/calls; MODE=--install-pending
REL=$P/flutter/build/windows/x64/runner/Release; PROG=$W/program; DLL=$P/target/release/librustdesk.dll; APK=$W/apk; ADB=$W/no-adb; PKG=none; TS=now
RUST_PATHS="src libs Cargo.toml Cargo.lock build.rs"
take() {  # a function of release.sh by its name; the real folder is not in it
  eval "$(awk -v f="$1() {" 'index($0, f) == 1 { on = 1; print; if (/}$/) exit; next } on { print; if ($0 == "}") exit }' "$SRC" | sed 's#C:\\dev\\#X:\\#g; s#C:/dev/#X:/#g')"
}
for f in get num put dirty retry undo_cut_off off_branch build_owed install_pc_due install_gave_up installs owed held work wait_news wait_tell wait_on \
  edits_text gave_up tell tell_gave_up mend_service install_failed tell_pc_install install_phone_due tell_phone_install install_pc install_phone fp_rust fp_app sig pc_sig mtime moved \
  release_once install_waiting idle stopped; do take $f; done
# The stand-ins
say() { echo "say $*" >> "$CALLS"; }
phone_serial() { echo "ask the phone" >> "$CALLS"; cat "$W/phone_is_here" 2>/dev/null; }
phone_vc() { cat "$W/phone_has" 2>/dev/null || echo 1; }
timeout() { case "$*" in *'install -r'*) echo "install phone" >> "$CALLS"; echo "Failure [INSTALL_FAILED_INSUFFICIENT_STORAGE]";; esac; }
sleep() { echo "sleep $*" >> "$CALLS"; }
SERVICE=Running
ps1() { echo "ps1 $*" >> "$CALLS"; case "$*" in *'Do tell'*) if [ -f "$W/tell_fails" ]; then echo 'not shown: locked'; else echo told; fi;; *busy*) printf "%b" "$BUSY";; *service*) echo "$SERVICE";; esac; }
powershell.exe() {
  echo "install pc" >> "$CALLS"; cp "$STATE" "$W/state_then"  # what a restart in the middle of the install leaves
  if [ -f "$W/install_fails" ]; then echo 'service install did not finish in 180 s'; return; fi
  mkdir -p "$PROG/data"; cp "$REL/data/app.so" "$PROG/data/"; cp "$REL/librustdesk.dll" "$REL/rustdesk.exe" "$PROG/"; [ ! -f "$W/copy_fails" ] || echo old > "$PROG/librustdesk.dll"
  echo 'app.so match=True'; echo 'service: Running'
}
build_pc() {
  echo "build pc" >> "$CALLS"; mkdir -p "$REL/data" "$(dirname "$DLL")"; cp flutter/lib/main.dart "$REL/data/app.so"
  cp src/a "$DLL"; cp src/a "$REL/librustdesk.dll"; echo exe > "$REL/rustdesk.exe"; eval "$DURING"; [ ! -f "$W/build_fails" ]
}
build_phone() { echo "build phone" >> "$CALLS"; [ ! -f "$W/build_fails" ]; }

check() { if eval "$2"; then echo "ok   $1"; else BAD=$((BAD + 1)); echo "FAIL $1   [$2]"; fi; }
calls() { local n; n=$(grep -c -- "$1" "$CALLS" 2>/dev/null); echo "${n:-0}"; }
last() { grep -- "$1" "$CALLS" | tail -1; }
does() { if work; then echo yes; else echo no; fi; }  # what the 15-min task would do now
hours_ago() { date -d "$1 hours ago" +%s; }
A=flutter/android
mkdir -p "$P"/{src,libs,android,docs,flutter/lib,$A/app/src/main}; cd "$P" || exit 9
for f in $A/app/build.gradle $A/gradle.properties $A/app/src/main/AndroidManifest.xml; do cp "$ROOT/$f" "$P/$f"; done
sed "s#C:/dev/rustdesk-power#$P#g" "$ROOT/android/build-phone.sh" > android/build-phone.sh
if grep -v '^#' android/build-phone.sh | grep -n 'C:/dev/rustdesk'; then echo "a real path is left: stopping"; exit 9; fi
echo x | tee src/a libs/x Cargo.toml Cargo.lock build.rs flutter/lib/main.dart flutter/pubspec.lock docs/n > /dev/null
printf 'flutter/build/\ntarget/\n' > .gitignore
git init -q -b power-buttons; git config user.name t; git config user.email t@example.com; git config core.autocrlf false
git add -A; git commit -qm one
reset() {  # back to: everything built and installed, folder clean, on power-buttons
  git checkout -qf power-buttons; git clean -qfd; rm -rf "$STATE" "$RERUN" "$W"/*_fails "$W"/phone_* "$G/phone-build"; : > "$CALLS"
  MODE=--install-pending; WAITS=; PC_WAITS=; BUSY=checked; DURING=; SERVICE=Running; RESULT_PC=; RESULT_PHONE=
  build_pc; put rust "$(fp_rust)"; put app_pc "$(fp_app)"; put app_phone "$(fp_app)"; put rust_sig "$(sig "$DLL")"; put pc_sig "$(pc_sig)"
  put pc_build ok; put phone_build ok; : > "$CALLS"
}

# What a phone build that was cut off leaves behind: its edits, and its note of them (build-phone-test.sh makes it for real)
cut_off() {  # $1 = process of the build
  mkdir "$G/phone-build"; cp $A/app/build.gradle $A/gradle.properties $A/app/src/main/AndroidManifest.xml "$G/phone-build/"; echo "$1" > "$G/phone-build/pid"
  sed -b -i 's/applicationId "com.carriez.flutter_hbb"/applicationId "church.maranatharo.rustdesk"/' $A/app/build.gradle
  sed -b -i 's/-Xmx1024M/-Xmx4g/' $A/gradle.properties
  sed -b -i '0,/label="RustDesk"/s//label="RustDesk Church"/' $A/app/src/main/AndroidManifest.xml
}
reset; cut_off 999999; check '(all three files are edited)' '[ "$(dirty | wc -l)" = 3 ]'
undo_cut_off; check 'a phone build was cut off a moment ago: its edits go' '[ -z "$(dirty)" ] && [ ! -d "$G/phone-build" ]'
reset; cut_off 999999; git checkout -q $A/app/build.gradle; undo_cut_off
check 'cut off while it put the files back, build.gradle was first: the other two go too' '[ -z "$(dirty)" ]'
reset; cut_off 999999; echo '# mine' >> $A/gradle.properties; undo_cut_off
check 'an edit of a person in the same file stays' '[ "$(dirty | wc -l)" = 1 ] && grep -q "^# mine" $A/gradle.properties && grep -q Xmx1024M $A/gradle.properties'
reset; sed -b -i 's/-Xmx1024M/-Xmx4g/' $A/gradle.properties; undo_cut_off; check 'the same edit made by a person stays' '[ "$(dirty | wc -l)" = 1 ]'
reset; cut_off "$(cat /proc/$$/winpid)"; undo_cut_off; check 'a phone build that still runs is left alone' '[ "$(dirty | wc -l)" = 3 ] && [ -d "$G/phone-build" ]'

# Only power-buttons goes live
reset; check 'nothing owed: the 15-min task does nothing' '[ "$(does)" = no ]'
reset; check 'on power-buttons: go' '[ -z "$(off_branch)" ]'
git switch -q -c side; echo side > flutter/lib/main.dart; git commit -qam side; git switch -q power-buttons
git switch -q -c other; echo other > flutter/lib/main.dart; git commit -qam other; git switch -q power-buttons
echo main > flutter/lib/main.dart; git commit -qam main
on_hold() {  # $1 = where the folder is. Nothing may be built or installed there, whatever is owed
  put wait_clean 1; put wait_since "$(date +%s)"; check "$1: a build that was put off is not made" '[ "$(does)" = no ]'
  put pc_pending 1; put phone_pending 1; check "$1: a build that waits is not installed" '[ "$(does)" = no ]'
  install_pc; install_phone; MODE=full; check "$1: a release started by hand stops" 'stopped >> "$CALLS"'; MODE=--with-edits; check "$1: with edits too" 'stopped >> "$CALLS"'
  check "$1: nothing was built or installed" '[ "$(calls "^build\|^install\|ask the phone\|busy")" = 0 ]'
}
reset; git switch -q side; on_hold 'another branch'; git switch -q power-buttons; check 'back on power-buttons: it goes on' '[ "$(does)" = yes ] && ! stopped'
reset; git switch -q --detach HEAD; on_hold 'no branch'
reset; git switch -q side; put wait_clean 0; MODE=full; stopped >> "$CALLS"; check 'the commit is remembered for later' '[ "$(get wait_clean)" = 1 ]'
reset; git merge -q side > /dev/null 2>&1; git checkout -q --ours flutter/lib/main.dart; git add -A; check '(a merge stands half way, no edits)' '[ -z "$(dirty)" ] && [ -e "$G/MERGE_HEAD" ]'
on_hold 'half way through a merge'; git merge --abort
reset; git cherry-pick side other > /dev/null 2>&1; git checkout -q --ours flutter/lib/main.dart; git add -A; on_hold 'half way through a cherry-pick'; git cherry-pick --abort
reset; git rebase -q side > /dev/null 2>&1; git checkout -q HEAD -- flutter/lib/main.dart; check '(a rebase stands half way)' '[ -d "$G/rebase-merge" ]'
on_hold 'half way through a rebase'; git rebase --abort
reset; DURING='git switch -q -c later'; put rust x; put app_phone x; MODE=full; release_once
check 'the branch is changed during the PC build: no phone build there' '[ "$(calls "^build phone")" = 0 ] && [ "$(get wait_clean)" = 1 ]'
git switch -q power-buttons; git branch -q -D later

# A wait is logged once and told after a day
reset; put wait_clean 1; put app_pc x; echo stray > flutter/note.txt; echo stray > android/x.log
check 'a stray file holds a build up: the 15-min task has something to log' '[ "$(does)" = yes ]'
release_once >> "$CALLS"; check 'it builds nothing and logs the files' '[ "$(calls "^build")" = 0 ] && [ "$(calls "^?? flutter/note.txt")" = 1 ]'
: > "$CALLS"; check 'once' '[ "$(does)" = no ]'
put wait_since "$(hours_ago 23)"; check 'after 23 hours: still quiet' '[ "$(does)" = no ]'
put wait_since "$(hours_ago 25)"; check 'after a day: something to tell' '[ "$(does)" = yes ]'
release_once >> "$CALLS"; check 'Filip is told, with a file name' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "since ../../.... ..:.. [AP]M.*2 files.*android/x.log"'
check 'once' '[ "$(does)" = no ]'; release_once >> "$CALLS"; MODE=full; release_once >> "$CALLS"; check 'also when more commits come in' '[ "$(calls "Do tell")" = 1 ]'
MODE=--install-pending; rm flutter/note.txt android/x.log; check 'the files are gone: it goes on' '[ "$(does)" = yes ]'
WAITS=; release_once; check 'and the wait is over' '[ -z "$WAITS" ] && [ "$(get wait_clean)" = 0 ]'
reset; put wait_clean 1; put wait_since "$(hours_ago 25)"; put wait_told 0; git switch -q side
check 'a day on another branch: something to tell' '[ "$(does)" = yes ]'; stopped >> "$CALLS"; check 'Filip is told' 'last "Do tell" | grep -q "is on side, not on power-buttons"'
check 'once' '[ "$(does)" = no ]'
reset; put phone_build failed; put phone_tries 1; echo mine > flutter/lib/main.dart; release_once >> "$CALLS"
check 'a second try that has to wait is not taken for "nothing to build"' '[ "$(get wait_clean)" = 1 ] && [ "$(does)" = no ]'
reset; put wait_clean 1; git() { case "$*" in *status*) return 128;; *) command git "$@";; esac; }
check 'git gives no answer: that is not "no edits"' '[ -n "$(dirty)" ]'; unset -f git
put wait_since 1; put wait_told 0; MODE=full
LONG=$(printf 'flutter/%0200d.dart' 1); wait_on "?? $LONG
?? b" "$(edits_text "?? $LONG
?? b")" >> "$CALLS"
check 'the message fits into a Windows notification (255 characters)' 'M=$(last "Do tell"); M=${M#*-Text }; [ ${#M} -le 255 ] && [ ${#M} -gt 150 ]'

# A build that is given up is told, also when it was cut off and never got to say so
reset; put phone_build failed; put phone_tries 1; check 'cut off once: tried again' '[ "$(does)" = yes ]'
put phone_tries 2; check 'cut off twice: something to tell' '[ "$(does)" = yes ]'; tell_gave_up
check 'Filip is told' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "RustDesk on the phone could not be updated, tried twice. It keeps the version it has."'
check 'once' '[ "$(does)" = no ]'; tell_gave_up; check '(really once)' '[ "$(calls "Do tell")" = 1 ]'
check 'and the result does not say "up to date"' 'idle phone | grep -q FAILED && [ "$(idle pc)" = "up to date" ]'
reset; put app_pc x; put app_phone x; DURING=exit; (release_once); (release_once); DURING=; tell_gave_up
check 'the PC build was cut off twice, the phone build never started: it is still owed' '[ "$(does)" = yes ]'; release_once
check 'it is made, and only it' '[ "$(calls "^build phone")" = 1 ] && [ "$(calls "^build pc")" = 2 ] && [ "$(get phone_pending)" = 1 ]'
reset; touch "$W/build_fails"; put app_pc x; release_once; check 'a build fails once: not told yet' '[ "$(calls "Do tell")" = 0 ] && [ "$(get pc_tries)" = 1 ]'
release_once; check 'twice: told' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "RustDesk on the PC could not"'
release_once; check 'not built a third time' '[ "$(calls "^build pc")" = 2 ] && [ "$(calls "Do tell")" = 1 ]'

# The PC install fails
reset; touch "$W/install_fails"; put pc_pending 1; install_pc; check 'an install fails: tried again, not told yet' '[ "$(does)" = yes ] && [ "$(calls "Do tell")" = 0 ]'
install_pc; install_pc; check 'the third time Filip is told' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "PC could not be updated, tried 3 times. Its service is running."'
check 'and it stops' '[ "$(does)" = no ]'; install_waiting 2>/dev/null; check '(no fourth install)' '[ "$(calls "^install pc")" = 3 ]'
check 'the result says so' 'idle pc | grep -q "install FAILED 3 times"'
put pc_installs 2; install_pc; check 'one more failure of the same build is not told again' '[ "$(calls "Do tell")" = 1 ]'
put app_pc x; MODE=full; release_once; check 'a new build starts from the beginning' '[ "$(get pc_installs)" = 0 ] && [ "$(get pc_install_told)" = 0 ] && [ "$(does)" = yes ]'
rm "$W/install_fails"; install_pc; check 'an install that works ends it' '[ "$(get pc_pending)" = 0 ] && [ "$(get pc_installs)" = 0 ] && [ "$(does)" = no ]'
reset; touch "$W/copy_fails"; put pc_pending 1; install_pc
check 'the Rust dll was in use and is still the old one: that is no good install, whatever install.ps1 says' '[ "$(get pc_pending)" = 1 ] && [ "$(get pc_installs)" = 1 ] && last "^say" | grep -q Running'
rm "$W/copy_fails"; install_pc; check 'all three files are there: it is one' '[ "$(get pc_pending)" = 0 ]'
reset; touch "$W/install_fails"; SERVICE=Stopped; put pc_pending 1; install_pc
check 'the service does not run after it: Filip is told at once' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "service is not running (Stopped)"'
install_pc; install_pc; check 'once per build' '[ "$(calls "Do tell")" = 1 ]'
check 'the install was given up, the service was not' '[ "$(does)" = yes ]'; mend_service; check '(still not running)' '[ "$(does)" = yes ]'
SERVICE=Running; mend_service; check 'it runs again, but the update was given up: something to tell' '[ "$(does)" = yes ]'; tell_pc_install; tell_pc_install
check 'Filip is told, once' '[ "$(calls "Do tell")" = 2 ] && last "Do tell" | grep -q "tried 3 times. Its service is running." && [ "$(does)" = no ]'
# What he knows of an older try must not hide that this one lost the service
SERVICE=missing; put pc_installs 2; install_pc; check 'the next commit tries once more and loses the service: told, although he knew of the failures' '[ "$(calls "Do tell")" = 3 ] && last "Do tell" | grep -q "not running (missing)"'
put pc_installs 2; install_pc; check 'once' '[ "$(calls "Do tell")" = 3 ]'
reset; SERVICE=; touch "$W/install_fails"; put pc_pending 1; install_pc; check 'no answer about the service is not "running"' 'last "Do tell" | grep -q "not running (no answer)"'
# A service that is gone cannot be started: only an install brings it back, so the limit of three does not hold then.
# Every try closes RustDesk, so from the fourth on there are six hours between two.
later() { put pc_install_at $(($(num pc_install_at) - $1 * 3600)); }  # as if the last try was so many hours earlier
reset; SERVICE=missing; touch "$W/install_fails"; put pc_pending 1; for i in 1 2 3 4 5; do install_waiting; done
check 'the service is gone: three installs, then a pause, and the service is still looked at' '[ "$(calls "^install pc")" = 3 ] && [ "$(does)" = yes ]'
check 'and the result says so' 'idle pc | grep -q "install FAILED 3 times.*6 hours"'
later 5; install_waiting; check 'after five hours: still none' '[ "$(calls "^install pc")" = 3 ]'
later 1; install_waiting; install_waiting; check 'after six hours: one more, and only one' '[ "$(calls "^install pc")" = 4 ]'
check 'Filip is told once' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "not running (missing)"'
rm "$W/install_fails"; SERVICE=Running; later 6; install_waiting
check 'what made it fail is over: the install repairs it' '[ "$(calls "^install pc")" = 5 ] && [ "$(get pc_service)" = ok ] && [ "$(does)" = no ]'
reset; put pc_pending 1; put pc_installs 2; put pc_install_told 1; put pc_service ok; install_pc; cp "$W/state_then" "$STATE"; SERVICE=missing
check 'the last install was cut off by a restart, Filip knew already: the service is looked at' '[ "$(does)" = yes ]'
mend_service; : > "$CALLS"; install_waiting; check 'it is gone: installed again' '[ "$(calls "^install pc")" = 1 ]'
reset; SERVICE=missing; put pc_pending 1; put pc_installs 2; put pc_install_at "$(date +%s)"; install_pc; cp "$W/state_then" "$STATE"; : > "$CALLS"; install_waiting
check 'the second try failed a moment ago and the third was cut off: no pause before the next' '[ "$(calls "^install pc")" = 1 ]'
cp "$W/state_then" "$STATE"; : > "$CALLS"; install_waiting; check 'the fourth is cut off too, as when the install takes the PC down: pause' '[ "$(calls "^install pc")" = 0 ]'
reset; put pc_pending 1; put pc_installs 3; check 'the third install was cut off by a restart: something to tell' '[ "$(does)" = yes ]'
install_failed; check 'Filip is told' '[ "$(calls "Do tell")" = 1 ] && [ "$(does)" = no ]'

# The service is gone, a good build waits to bring it back, and a new commit comes in
reset; touch "$W/build_fails"; put pc_pending 1; put pc_installs 1; put pc_service down; put app_pc x; MODE=full; release_once
check 'the good build goes in before the new one is made, so a new one that fails costs nothing' '[ "$(calls "^install pc")" = 1 ] && [ "$(grep -m1 "^install pc\|^build pc" "$CALLS")" = "install pc" ] && [ "$(get pc_service)" = ok ]'
reset; put pc_pending 1; put app_pc x; MODE=full; release_once; check 'the service runs: an older build is not installed first' '[ "$(calls "^install pc")" = 0 ] && [ "$(calls "^build pc")" = 1 ]'
reset; put pc_pending 1; put pc_service down; put app_pc x; BUSY='session: pid 1\nchecked'; MODE=full; release_once
check 'RustDesk in use: not installed first, and the wait of that build ends with it' '[ "$(calls "^install pc")" = 0 ] && [ -z "$PC_WAITS" ]'

# The phone refuses the install: no room, another signature
reset; echo serial > "$W/phone_is_here"; put phone_vc 2; put phone_pending 1; install_waiting >> "$CALLS"; install_waiting >> "$CALLS"
check 'the phone refuses it twice: tried again, not told yet' '[ "$(does)" = yes ] && [ "$(calls "Do tell")" = 0 ]'
install_waiting >> "$CALLS"; check 'the third time Filip is told' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "RustDesk on the phone could not be installed, tried 3 times."'
check 'and it stops' '[ "$(does)" = no ]'; install_waiting >> "$CALLS"; check '(no fourth install)' '[ "$(calls "^install phone")" = 3 ]'
check 'the result says so' 'idle phone | grep -q "install FAILED 3 times"'
put app_phone x; MODE=full; release_once; check 'a new build starts from the beginning' '[ "$(get phone_installs)" = 0 ] && [ "$(get phone_install_told)" = 0 ] && [ "$(does)" = yes ]'
put phone_vc 2; install_waiting >> "$CALLS"; check '(it fails once more)' '[ "$(get phone_installs)" = 1 ]'
echo 2 > "$W/phone_has"; install_waiting; check 'an install that works ends it' '[ "$(get phone_pending)" = 0 ] && [ "$(get phone_installs)" = 0 ] && [ "$(does)" = no ]'
reset; put phone_vc 2; put phone_pending 1; for i in 1 2 3 4; do install_waiting; done; check 'a phone that is not there is no failed install' '[ "$(num phone_installs)" = 0 ] && [ "$(does)" = yes ]'
# The phone gets the app that was built here, not what lies in the build folder by now
reset; echo mine > "$APK"; put app_phone x; MODE=full; release_once; put phone_vc 2; echo serial > "$W/phone_is_here"; echo by-hand > "$APK"; MODE=--install-pending; install_waiting >> "$CALLS"
check 'somebody built a phone app by hand since: it is not installed' '[ "$(calls "^install phone")" = 0 ] && [ "$(get phone_pending)" = 0 ] && [ "$(num phone_installs)" = 0 ]'
check 'and the good one is built again' '[ "$(does)" = yes ]'; : > "$CALLS"; release_once; install_waiting >> "$CALLS"; check '(built and installed)' '[ "$(calls "^build phone")" = 1 ] && [ "$(calls "^install phone")" = 1 ]'
rm "$APK"

# The notification could not be shown (PowerShell did not start): he does not know, so the next run tells him
untold() {  # $1 = what. The state is ready, $TELL tells it
  check "$1: something to tell" '[ "$(does)" = yes ]'; touch "$W/tell_fails"; eval "$TELL" >> "$CALLS"
  check "$1: not shown, so it is tried again" '[ "$(calls "Do tell")" = 1 ] && [ "$(does)" = yes ]'
  rm "$W/tell_fails"; eval "$TELL" >> "$CALLS"; eval "$TELL" >> "$CALLS"; check "$1: shown, and then quiet" '[ "$(calls "Do tell")" = 2 ] && [ "$(does)" = "$THEN" ]'
}
THEN=no
reset; put pc_build failed; put pc_tries 2; TELL=tell_gave_up; untold 'a PC build was given up'
reset; put phone_build failed; put phone_tries 2; untold 'a phone build was given up'
reset; put phone_pending 1; put phone_installs 3; TELL=tell_phone_install; untold 'the phone install was given up'
reset; put pc_pending 1; put pc_installs 3; TELL=install_failed; untold 'the PC install was given up'
reset; put app_pc x; put wait_clean 1; put wait_since "$(hours_ago 25)"; echo stray > flutter/note.txt; TELL=release_once; untold 'a day of waiting'
reset; put pc_installs 1; put pc_service down; SERVICE=Stopped; THEN=yes; TELL=install_failed; untold 'the service does not run'
check 'and the log says why it was not shown' 'last "could NOT tell" | grep -q "(not shown: locked)"'

# An install that waits for RustDesk on the PC: a port that only looks like a session would hold it up for ever
reset; put pc_pending 1; BUSY='session over UDP: pid 11 holds 2 UDP ports, 1 at rest\nchecked'; install_waiting
check 'RustDesk looks in use: the install waits, nobody is told yet' '[ "$(calls "^install pc")" = 0 ] && [ "$(calls "Do tell")" = 0 ] && [ "$(does)" = yes ]'
put pc_wait_since "$(hours_ago 23)"; install_waiting; check 'after 23 hours: still quiet' '[ "$(calls "Do tell")" = 0 ]'
put pc_wait_since "$(hours_ago 25)"; install_waiting
check 'after a day Filip is told, with the reason' '[ "$(calls "Do tell")" = 1 ] && last "Do tell" | grep -q "since ../../.... ..:.. [AP]M, because RustDesk on the PC looks in use (session over UDP: pid 11 holds"'
install_waiting; install_waiting; check 'once' '[ "$(calls "Do tell")" = 1 ]'
BUSY=checked; install_waiting; check 'it is free again: installed' '[ "$(calls "^install pc")" = 1 ] && [ "$(get pc_pending)" = 0 ]'
reset; put pc_pending 1; put wait_since "$(hours_ago 50)"; put wait_told 1; put pc_wait_since "$(hours_ago 25)"; BUSY="session: pid 123456 -> $(printf '%0150d' 1)\nchecked"; install_waiting
check 'told also when he was told of edits before' '[ "$(calls "Do tell")" = 1 ]'
check 'the message fits into a Windows notification (255 characters)' 'M=$(last "Do tell"); M=${M#*-Text }; [ ${#M} -le 255 ] && [ ${#M} -gt 150 ]'
reset; put pc_pending 1; put pc_wait_since "$(hours_ago 25)"; BUSY=; install_waiting; check 'no answer from Windows day after day: told too' 'last "Do tell" | grep -q "the check gave no answer"'

echo; [ $BAD = 0 ] && echo "all passed" || { echo "$BAD FAILED"; exit 1; }
