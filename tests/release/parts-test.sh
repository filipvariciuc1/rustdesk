#!/bin/bash
# Tests single functions of release.sh, each alone, in a scratch git folder. Everything that would build, install, start,
# ask or show something is a stand-in that only writes down that it was called. Quick; release-test.sh tests the whole.
#   bash tests/release/parts-test.sh [path of a release.sh, default: the one of this checkout]
ROOT=$(cygpath -m "$(cd "$(dirname "$0")/../.." && pwd)"); SRC=$(cygpath -m "${1:-$ROOT/release.sh}"); BAD=0
W=$(cygpath -m "$(mktemp -d)"); trap 'cd /; rm -rf "$W"' EXIT
P=$W/repo; G=$P/.git; STATE=$G/release-state; RERUN=$G/release.rerun; CALLS=$W/calls; MODE=--install-pending
REL=$P/flutter/build/windows/x64/runner/Release; DLL=$P/target/release/librustdesk.dll; APK=$W/apk; ADB=$W/no-adb; PKG=none; TS=now
RUST_PATHS="src libs Cargo.toml Cargo.lock build.rs"
take() {  # a function of release.sh by its name; the real folder is not in it
  eval "$(awk -v f="$1() {" 'index($0, f) == 1 { on = 1; print; if (/}$/) exit; next } on { print; if ($0 == "}") exit }' "$SRC" | sed 's#C:\\dev\\#X:\\#g; s#C:/dev/#X:/#g')"
}
for f in get num put dirty retry undo_cut_off off_branch build_owed install_pc_due install_gave_up installs owed held work wait_news wait_on \
  edits_text gave_up tell tell_gave_up mend_service install_failed install_pc install_phone fp_rust fp_app sig pc_sig mtime moved \
  release_once install_waiting idle stopped; do take $f; done
# The stand-ins
say() { echo "say $*" >> "$CALLS"; }
phone_serial() { echo "ask the phone" >> "$CALLS"; }
phone_vc() { echo 1; }
sleep() { echo "sleep $*" >> "$CALLS"; }
SERVICE=Running
ps1() { echo "ps1 $*" >> "$CALLS"; case "$*" in *busy*) echo checked;; *service*) echo "$SERVICE";; esac; }
powershell.exe() {
  echo "install pc" >> "$CALLS"
  if [ -f "$W/install_fails" ]; then echo 'service install did not finish in 180 s'; else echo 'app.so match=True'; echo 'service: Running'; fi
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
  git checkout -qf power-buttons; git clean -qfd; rm -rf "$STATE" "$RERUN" "$W"/*_fails "$G/phone-build"; : > "$CALLS"
  MODE=--install-pending; WAITS=; DURING=; SERVICE=Running; RESULT_PC=; RESULT_PHONE=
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

echo; [ $BAD = 0 ] && echo "all passed" || { echo "$BAD FAILED"; exit 1; }
