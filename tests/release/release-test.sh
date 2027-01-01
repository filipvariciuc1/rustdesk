#!/bin/bash
# Tests release.sh in a scratch folder with stand-ins for flutter, cargo, adb and PowerShell.
# Nothing real is built, stopped, copied or installed: the copy under test has every real path replaced, and the
# test stops when one is left.
#   bash tests/release/release-test.sh [path of a release.sh, default: the one of this checkout]
HERE=$(cd "$(dirname "$0")" && pwd); SRC=$(cygpath -m "${1:-$HERE/../../release.sh}"); BAD=0
W=$(cygpath -m "$(mktemp -d)"); trap 'cd /; rm -rf "$W"' EXIT
FREE=; grep -q '!= checked' "$SRC" && FREE=checked  # what the helper of that version prints when RustDesk is not in use

check() { if eval "$2"; then echo "ok   $1"; else BAD=$((BAD + 1)); echo "FAIL $1   [$2]"; fi; }
calls() { local n; n=$(grep -c "$1" "$S/calls" 2>/dev/null); echo "${n:-0}"; }
st() { grep -m1 "^$1=" "$S/repo/.git/release-state" 2>/dev/null | cut -d= -f2-; }
run() { bash "$S/release.sh" "$@" > "$S/out" 2>&1 & echo $! > "$S/runpid"; wait $! 2>/dev/null; }
commit() { echo "$2" > "$S/repo/$1"; git -C "$S/repo" add "$1"; git -C "$S/repo" commit -qm "$2" -- "$1"; }
on_pc() { [ "$(cat "$S/on_pc" 2>/dev/null)" = "$1" ]; }      # Dart and Rust that were installed on the PC
on_phone() { [ "$(cat "$S/on_phone" 2>/dev/null)" = "$1" ]; }

stub() { cat > "$S/bin/$1"; chmod +x "$S/bin/$1"; }
sandbox() {  # a new repo with one commit, everything built and installed
  S=$W/$1; mkdir -p "$S/bin" "$S/repo"/{src,libs,flutter/lib,flutter/android/app,android,docs}; echo "$FREE" > "$S/busy"; : > "$S/calls"
  export S
  sed -e "s#C:/dev/rustdesk-power#$S/repo#g; s#C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release#$S/log#g" \
      -e "s#C:/Users/Filip/AppData/.*/adb.exe#$S/bin/adb#; s#/c/Users/Filip/.cargo/bin#$(cygpath -u "$S")/bin#; s#/c/dev/tools/flutter-rustdesk/bin#$(cygpath -u "$S")/bin#" \
      -e 's#C:\\dev\\#X:\\#g' -e "s#C:/Program Files/RustDesk#$S/pc#" "$SRC" > "$S/release.sh"
  if grep -v '^#' "$S/release.sh" | grep -n 'C:/dev\|C:/Program\|/c/dev\|C:\\\|/c/Users\|C:/Users/Filip/\.c\|AppData/Local/Mic'; then echo "a real path is left: stopping"; exit 9; fi
  stub flutter <<'EOF'
#!/bin/bash
echo "flutter $*" >> "$S/calls"; R=$S/repo/flutter/build/windows/x64/runner/Release; mkdir -p "$R/data"
[ -f "$S/during" ] && { mv "$S/during" "$S/during.now"; bash "$S/during.now"; }
cat "$S/repo/flutter/lib/main.dart" > "$R/data/app.so"
if [ -f "$S/flutter_fails" ]; then echo 'Build process failed.'; exit 1; fi
cp "$S/repo/target/release/librustdesk.dll" "$R/"; echo exe > "$R/rustdesk.exe"
echo 'Built build\windows\x64\runner\Release\rustdesk.exe'
EOF
  stub cargo <<'EOF'
#!/bin/bash
echo "cargo $*" >> "$S/calls"; mkdir -p "$S/repo/target/release"; cat "$S/repo/src/lib.rs" > "$S/repo/target/release/librustdesk.dll"
EOF
  stub powershell.exe <<'EOF'
#!/bin/bash
R=$S/repo/flutter/build/windows/x64/runner/Release
case "$*" in
  *'-Do tell'*) echo "ps $*" >> "$S/calls"; [ -f "$S/tell_fails" ] || echo told;;
  *'-Do service'*) cat "$S/service" 2>/dev/null || echo Running;;
  *install.ps1*) echo "install pc" >> "$S/calls"
    [ -f "$S/install_fails" ] && { echo 'service install did not finish in 180 s'; exit 1; }
    mkdir -p "$S/pc/data"; cp "$R/data/app.so" "$S/pc/data/"; cp "$R/rustdesk.exe" "$S/pc/"; [ -f "$S/dll_in_use" ] || cp "$R/librustdesk.dll" "$S/pc/"
    echo "$(cat "$S/pc/data/app.so") $(cat "$S/pc/librustdesk.dll")" > "$S/on_pc"; rm -f "$S/service"  # an install makes the service again
    [ -f "$S/during_install" ] && { mv "$S/during_install" "$S/during.now"; bash "$S/during.now"; }
    echo 'installed: app.so match=True'; echo 'service: Running';;
  *'-Do busy'*) cat "$S/busy";;
  *) echo "ps $*" >> "$S/calls";;
esac
EOF
  stub adb <<'EOF'
#!/bin/bash
case "$*" in
  *get-state*) [ -f "$S/phone_away" ] || echo device;;
  *'dumpsys package'*) echo "    versionCode=$(cat "$S/phone_vc" 2>/dev/null || echo 4092) minSdk=22";;
  *'install -r'*) echo "install phone" >> "$S/calls"; [ -f "$S/phone_full" ] && { echo 'Failure [INSTALL_FAILED_INSUFFICIENT_STORAGE]'; exit 1; }
    A=$S/repo/flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
    head -1 "$A" > "$S/phone_vc"; tail -1 "$A" > "$S/on_phone"; echo Success;;
esac
EOF
  stub tasklist.exe <<'EOF'
#!/bin/bash
if [ -f "$S/pid_alive" ]; then echo 'bash.exe    4242 Console    1    10,780 K'; else echo 'INFO: No tasks are running which match the specified criteria.'; fi
EOF
  stub schtasks.exe <<'EOF'
#!/bin/bash
echo "started a release" >> "$S/calls"
EOF
  cat > "$S/repo/android/build-phone.sh" <<'EOF'
#!/bin/bash
echo "phone build $*" >> "$S/calls"
if [ "$1" = --undo ]; then
  [ -f "$S/phone_runs" ] && exit  # the real one looks at the process in the note
  rm -rf "$S/repo/.git/phone-build"; exec git -C "$S/repo" checkout -q flutter/android/app/build.gradle
fi
A=$S/repo/flutter/build/app/outputs/flutter-apk; mkdir -p "$A"
[ -f "$S/phone_fails" ] && { echo half > "$A/app-arm64-v8a-release.apk"; echo 'FLUTTER EXIT 1'; exit; }
{ echo $((2000 + $2)); cat "$S/repo/flutter/lib/main.dart"; } > "$A/app-arm64-v8a-release.apk"; echo 'FLUTTER EXIT 0'
EOF
  export PATH=$(cygpath -u "$S")/bin:$BASEPATH
  ( cd "$S/repo" && git init -q -b power-buttons && git config user.name t && git config user.email t@example.com && git config core.autocrlf false
    printf 'flutter/build/\ntarget/\n' > .gitignore; echo dart1 > flutter/lib/main.dart; echo rust1 > src/lib.rs
    echo x | tee libs/x Cargo.toml Cargo.lock build.rs flutter/pubspec.lock flutter/android/app/build.gradle docs/notes.md >/dev/null
    git add -A && git commit -qm first )
  run
  if ! on_pc 'dart1 rust1' || ! on_phone dart1; then echo "FAIL $1: the first release did not reach the stand-ins"; cat "$S/out" "$S"/log/*.log; exit 9; fi
  : > "$S/calls"
}
BASEPATH=$PATH

sandbox plain
run; check 'nothing new: nothing built' '[ "$(calls "flutter\|phone build\|install")" = 0 ]'
commit docs/notes.md more; run; check 'notes only: nothing built' '[ "$(calls "flutter\|phone build\|install")" = 0 ]'
commit flutter/lib/main.dart dart2; run
check 'a commit reaches PC and phone' 'on_pc "dart2 rust1" && on_phone dart2 && [ "$(calls cargo)" = 0 ]'
commit src/lib.rs rust2; run; check 'a Rust commit reaches the PC' 'on_pc "dart2 rust2"'
rm -f "$S"/log/*; run --install-pending; check '15-min task with nothing to do leaves no log' '[ -z "$(ls "$S/log")" ]'

sandbox busy  # R5
echo 'session over UDP: pid 1' > "$S/busy"; commit flutter/lib/main.dart dart2; run
check 'RustDesk in use: the PC install waits' 'on_pc "dart1 rust1" && [ "$(st pc_pending)" = 1 ]'
: > "$S/busy"; [ -n "$FREE" ] && { run --install-pending; check 'the check gives no answer: the install waits' 'on_pc "dart1 rust1"'; }
echo 'session over UDP: pid 1' > "$S/busy"; sed -i "s/^pc_wait_since=.*/pc_wait_since=$(date -d '25 hours ago' +%s)/" "$S/repo/.git/release-state"; run --install-pending; run --install-pending
check 'after a day of waiting Filip is told, once' '[ "$(calls "Do tell.*looks in use (session over UDP: pid 1)")" = 1 ]'
echo "$FREE" > "$S/busy"; run --install-pending; check 'free again: the 15-min task installs it' 'on_pc "dart2 rust1" && [ "$(st pc_wait_since)" = 0 ]'

sandbox rerun  # R4
cat > "$S/during_install" <<'EOF'
cd "$S/repo"; echo dart3 > flutter/lib/main.dart; git commit -qam dart3; touch "$S/pid_alive"; bash "$S/release.sh" > "$S/out2" 2>&1; rm "$S/pid_alive"
EOF
commit flutter/lib/main.dart dart2; run
check 'a commit during an install is released too' 'on_pc "dart3 rust1" && on_phone dart3'
commit flutter/lib/main.dart dart4; touch "$S/repo/.git/release.rerun"; run --install-pending
check 'a commit left over from a cut-off run: the 15-min task releases it' 'on_pc "dart4 rust1" && on_phone dart4'
echo half-written > "$S/repo/flutter/lib/main.dart"; echo --with-edits > "$S/repo/.git/release.rerun"; run --install-pending
check '--with-edits left over from a cut-off run does not ship what is being edited hours later' 'on_pc "dart4 rust1" && on_phone dart4'

sandbox fails  # R7
touch "$S/flutter_fails"; commit flutter/lib/main.dart dart2; run
check 'a failed build is not installed' 'on_pc "dart1 rust1"'
rm "$S/flutter_fails"; run --install-pending; check 'a failed build is tried again by the 15-min task' 'on_pc "dart2 rust1"'
touch "$S/flutter_fails"; commit flutter/lib/main.dart dart3; : > "$S/calls"; run; run --install-pending; run --install-pending; run --install-pending
check 'a build that keeps failing is tried twice, not for ever' '[ "$(calls "flutter build windows")" = 2 ]'
check 'and then Filip is told' '[ "$(calls "Do tell")" = 1 ]'
rm "$S/flutter_fails"; commit flutter/lib/main.dart dart4; run; check 'the next commit is built again' 'on_pc "dart4 rust1"'
touch "$S/phone_fails"; commit flutter/lib/main.dart dart5; run; rm "$S/phone_fails"; run --install-pending
check 'a failed phone build is tried again' 'on_phone dart5'

sandbox mixed  # N1
echo busy > "$S/busy"; commit flutter/lib/main.dart dart2; run; echo "$FREE" > "$S/busy"
touch "$S/flutter_fails"; commit flutter/lib/main.dart dart3; : > "$S/calls"; run
check 'an older build waits and the new one fails: nothing is installed' '[ "$(calls "install pc")" = 0 ]'
check 'and the result says so' 'st last_result | grep -q "pc=build FAILED"'

sandbox byhand  # R8
echo busy > "$S/busy"; commit flutter/lib/main.dart dart2; run
echo half-done > "$S/repo/flutter/build/windows/x64/runner/Release/data/app.so"; echo "$FREE" > "$S/busy"; run --install-pending
check 'a build by hand in the same folder is not installed' 'on_pc "dart1 rust1"'
run --install-pending; check 'the commit is built again and installed' 'on_pc "dart2 rust1"'
echo by-hand > "$S/repo/target/release/librustdesk.dll"; commit flutter/lib/main.dart dart3; run
check 'a dll built by hand is not shipped with the next commit' 'on_pc "dart3 rust1"'
touch "$S/phone_away"; commit flutter/lib/main.dart dart4; run; rm "$S/phone_away"
printf '4999\nhand-made\n' > "$S/repo/flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"; run --install-pending
check 'a phone app built by hand while the good one waited for the phone is not installed' 'on_phone dart3 && [ "$(st phone_build)" = failed ]'
run --install-pending; check 'the good one is built again and installed' 'on_phone dart4'

sandbox edits  # R9
echo new > "$S/repo/flutter/lib/other.dart"; echo unfinished > "$S/repo/flutter/lib/main.dart"; commit src/lib.rs rust2; run
check 'unfinished edits of another session are not shipped' 'on_pc "dart1 rust1" && on_phone dart1'
check 'and the build is put off' '[ "$(st wait_clean)" = 1 ]'
rm -f "$S"/log/*; run --install-pending; check 'while edits are there the 15-min task is quiet' '[ -z "$(ls "$S/log")" ]'
git -C "$S/repo" add -A; git -C "$S/repo" commit -qm done; run --install-pending
check 'once they are committed it is released' 'on_pc "unfinished rust2" && on_phone unfinished'
echo try > "$S/repo/flutter/lib/main.dart"; commit docs/notes.md more; : > "$S/calls"; run
check 'a commit of notes with edits around does not wait' '[ "$(st wait_clean)" = 0 ] && [ "$(calls flutter)" = 0 ]'
if grep -q -- --with-edits "$SRC"; then run --with-edits; check '--with-edits ships them on purpose' 'on_pc "try rust2" && on_phone try'; fi
git -C "$S/repo" commit -qam try; run
echo 'echo sneaky > "$S/repo/flutter/lib/main.dart"' > "$S/during"; commit flutter/lib/main.dart dart7; run
check 'edits made during the build are not installed' 'on_pc "try rust2" && [ "$(st pc_pending)" != 1 ]'
git -C "$S/repo" checkout -q flutter/lib/main.dart; run --install-pending; check 'and the commit follows once they are gone' 'on_pc "dart7 rust2"'

sandbox cut  # R4, a run that was cut off
mkdir "$S/repo/.git/release.lock"; echo 4242 > "$S/repo/.git/release.lock/pid"; touch "$S/pid_alive"
commit flutter/lib/main.dart dart2; run; check 'while another release runs, a second one does nothing' 'on_pc "dart1 rust1" && [ -f "$S/repo/.git/release.rerun" ]'
rm "$S/pid_alive"; run --install-pending; check 'the lock of a dead run does not block for 150 minutes' 'on_pc "dart2 rust1"'
echo 'kill -9 $(cat "$S/runpid"); sleep 1' > "$S/during"
commit flutter/lib/main.dart dart3; run; sleep 2; check '(the run was cut off)' '[ -d "$S/repo/.git/release.lock" ]'
run --install-pending; check 'a build that was cut off is done again' 'on_pc "dart3 rust1"'
for i in 1 2; do
  echo 'kill -9 $(cat "$S/runpid"); sleep 1' > "$S/during"
  if [ $i = 1 ]; then commit flutter/lib/main.dart dart4; run; else run --install-pending; fi; sleep 2
done
: > "$S/calls"; run --install-pending; run --install-pending
check 'a build that was cut off twice: not made again, and Filip is told once' '[ "$(calls "flutter build windows")" = 0 ] && [ "$(calls "Do tell")" = 1 ]'
check 'and the phone still gets it' 'on_phone dart4'

sandbox leftover  # N2, F4, F9: the edits of a phone build and its note of them (build-phone-test.sh tests the real script)
leftover() { printf 'applicationId "church.x"\n' > "$S/repo/flutter/android/app/build.gradle"; mkdir -p "$S/repo/.git/phone-build"; }
leftover; commit flutter/lib/main.dart dart2; run; check 'edits that a killed phone build left are taken out' '[ "$(calls "phone build --undo")" = 1 ] && on_phone dart2'
touch "$S/phone_fails"; commit flutter/lib/main.dart dart3; run; rm "$S/phone_fails"  # as when the PC restarts in a phone build
leftover; touch "$S/phone_runs"; run --install-pending; check 'a phone build that still runs is left alone' '[ "$(st phone_build)" = failed ] && ! on_phone dart3'
rm "$S/phone_runs"; run --install-pending; check 'a phone build that was killed is done again by the 15-min task' 'on_phone dart3'

sandbox branch  # F2
echo busy > "$S/busy"; commit flutter/lib/main.dart dart2; run; echo "$FREE" > "$S/busy"  # a good build waits
git -C "$S/repo" switch -q -c side; commit flutter/lib/main.dart side; : > "$S/calls"; run --install-pending; run; run --with-edits
check 'another branch: nothing is built or installed' '[ "$(calls "flutter\|phone build\|cargo\|install")" = 0 ] && on_pc "dart1 rust1"'
git -C "$S/repo" switch -q power-buttons; run --install-pending; check 'back on power-buttons: what waited is installed' 'on_pc "dart2 rust1" && on_phone dart2'

sandbox stray  # F3
echo stray > "$S/repo/flutter/note.txt"; commit flutter/lib/main.dart dart2; run
check 'a stray file holds it up, and the log names it' 'on_pc "dart1 rust1" && grep -q "flutter/note.txt" "$(cat "$S/log/latest.txt")"'
rm -f "$S"/log/*; run --install-pending; check 'then it is quiet' '[ -z "$(ls "$S/log")" ]'
sed -i "s/^wait_since=.*/wait_since=$(date -d '25 hours ago' +%s)/" "$S/repo/.git/release-state"; run --install-pending; run --install-pending
check 'after a day Filip is told, once' '[ "$(calls "Do tell.*flutter/note.txt")" = 1 ]'
rm "$S/repo/flutter/note.txt"; run --install-pending; check 'the file is gone: it is released' 'on_pc "dart2 rust1" && [ "$(st wait_since)" = 0 ]'

sandbox install  # F5
touch "$S/install_fails"; commit flutter/lib/main.dart dart2; run; for i in 1 2 3 4; do run --install-pending; done
check 'an install that keeps failing is tried 3 times, and Filip is told once' '[ "$(calls "install pc")" = 3 ] && [ "$(calls "Do tell")" = 1 ]'
check 'and the result says so' 'st last_result | grep -q "pc=install FAILED"'
echo missing > "$S/service"; commit docs/notes.md again; run; run --install-pending; run --install-pending
check 'the next commit gives one more try, and this one loses the service: Filip is told that too, once' '[ "$(calls "install pc")" = 4 ] && [ "$(calls "Do tell")" = 2 ] && [ "$(calls "Do tell.*not running (missing)")" = 1 ]'
rm "$S/install_fails"; commit docs/notes.md more; run; check 'the next commit tries it again' 'on_pc "dart2 rust1"'
touch "$S/install_fails"; echo missing > "$S/service"; commit flutter/lib/main.dart dart3; : > "$S/calls"; run; for i in 1 2 3 4 5; do run --install-pending; done
check 'an install that left the PC without the service: three tries, then not one every 15 minutes' '[ "$(calls "install pc")" = 3 ] && [ "$(st pc_service)" = down ]'
rm "$S/install_fails"; sed -i "s/^pc_install_at=.*/pc_install_at=$(date -d '6 hours ago' +%s)/" "$S/repo/.git/release-state"; run --install-pending
check 'an install that left the PC without the service goes on until it is repaired, told once' 'on_pc "dart3 rust1" && [ "$(st pc_service)" = ok ] && [ "$(calls "Do tell")" = 1 ]'

sandbox halfcopy
touch "$S/dll_in_use"; commit src/lib.rs rust2; run
check 'only Rust changed and its dll could not be copied: that is not called installed' 'on_pc "dart1 rust1" && st last_result | grep -q "pc=install FAILED"'
rm "$S/dll_in_use"; run --install-pending; check 'the next try copies it' 'on_pc "dart1 rust2" && st last_result | grep -q "pc=installed"'

sandbox repair
touch "$S/install_fails"; echo missing > "$S/service"; commit flutter/lib/main.dart dart2; run
rm "$S/install_fails"; touch "$S/flutter_fails"; commit flutter/lib/main.dart dart3; : > "$S/calls"; run; run --install-pending
check 'the service is missing and the next commit does not build: the good build that waited brings it back' 'on_pc "dart2 rust1" && [ "$(st pc_service)" = ok ] && [ "$(calls "install pc")" = 1 ]'
check '(the result is about the new one)' 'st last_result | grep -q "pc=build FAILED"'

sandbox phonefull
touch "$S/phone_full"; commit flutter/lib/main.dart dart2; run; for i in 1 2 3 4; do run --install-pending; done
check 'a phone that refuses the install gets it 3 times, and Filip is told once' '[ "$(calls "install phone")" = 3 ] && [ "$(calls "Do tell")" = 1 ]'
rm "$S/phone_full"; commit docs/notes.md more; run; check 'the next commit tries it again' 'on_phone dart2'

sandbox untold
touch "$S/install_fails" "$S/tell_fails"; echo Stopped > "$S/service"; commit flutter/lib/main.dart dart2; run; echo 'session: pid 1' > "$S/busy"
: > "$S/calls"; rm "$S/tell_fails"; run --install-pending; run --install-pending
check 'the message about the service could not be shown: the next run shows it, also while the install waits' '[ "$(calls "Do tell.*not running")" = 1 ] && [ "$(calls "install pc")" = 0 ]'

sandbox cutinstall
echo 'echo missing > "$S/service"; echo old > "$S/on_pc"; kill -9 $(cat "$S/runpid"); sleep 1' > "$S/during_install"; commit flutter/lib/main.dart dart2; run; sleep 2
check '(the install was cut off and took the service along)' 'on_pc old && [ "$(st pc_service)" = down ]'
run --install-pending; check 'the next run repairs it, and has nothing to tell' 'on_pc "dart2 rust1" && [ "$(st pc_service)" = ok ] && [ "$(calls "Do tell")" = 0 ]'

sandbox hooks  # R6
run --setup; G="git -C $S/repo"
t() { : > "$S/calls"; "${@:2}" > "$S/out" 2>&1; }
t _ commit docs/notes.md two; check 'commit starts a release' '[ "$(calls started)" = 1 ]'
$G checkout -q -b side; t _ commit docs/side.md side; check 'a commit on another branch does not' '[ "$(calls started)" = 0 ]'
$G checkout -q power-buttons; t _ $G merge -q side; check 'a merge that moves the branch forward does' '[ "$(calls started)" = 1 ]'
$G checkout -q -b side2; commit docs/side.md side2; $G checkout -q power-buttons; commit docs/notes.md three
t _ $G merge -q --no-edit side2; check 'a real merge does' '[ "$(calls started)" = 1 ]'
t _ $G commit -q --amend --allow-empty -m amended; check 'an amend starts one, not two' '[ "$(calls started)" = 1 ]'
git clone -q "$S/repo" "$S/other" 2>/dev/null; ( cd "$S/other"; git config user.name t; git config user.email t@example.com; echo o > docs/other.md; git add -A; git commit -qm other )
$G remote add origin "$S/other"; $G fetch -q origin; $G branch -q -u origin/power-buttons
t _ $G pull -q; check 'a plain pull does' '[ "$(calls started)" = 1 ]'
( cd "$S/other"; echo o2 > docs/other.md; git commit -qam other2 ); commit docs/notes.md four
t _ $G pull -q --rebase; check 'a pull with rebase does' '[ "$(calls started)" = 1 ]'

echo; [ $BAD = 0 ] && echo "all passed" || { echo "$BAD FAILED"; exit 1; }
