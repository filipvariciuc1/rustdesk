#!/bin/bash
# Tests that a phone build that was killed leaves nothing behind, with stand-ins for flutter and the vault.
#   bash tests/release/build-phone-test.sh [path of a build-phone.sh, default: the one of this checkout]
R=$(cd "$(dirname "$0")/../.." && pwd); SRC=${1:-$R/android/build-phone.sh}; BAD=0
W=$(cygpath -m "$(mktemp -d)"); trap 'rm -rf "$W"' EXIT; export W
check() { if eval "$2"; then echo "ok   $1"; else BAD=$((BAD + 1)); echo "FAIL $1"; fi; }
A=flutter/android; FILES="$A/app/build.gradle $A/gradle.properties $A/app/src/main/AndroidManifest.xml"
mkdir -p "$W/repo/$A/app/src/main" "$W/bin"
for f in $FILES; do cp "$R/$f" "$W/repo/$f"; done
sed "s#C:/dev/rustdesk-power#$W/repo#g; s#C:/dev/tools/flutter-rustdesk/bin/flutter#$W/bin/flutter#" "$SRC" > "$W/build-phone.sh"
if grep -v '^#' "$W/build-phone.sh" | grep -n 'dev/rustdesk\|bin/flutter' | grep -v "$W"; then echo "a real path is left: stopping"; exit 9; fi
printf '#!/bin/bash\necho key > "$W/repo/flutter/android/app/church.jks"; echo pass > "$W/repo/flutter/android/key.properties"\n' > "$W/bin/vault"
printf '#!/bin/bash\ngrep -c "church.maranatharo" "$W/repo/flutter/android/app/build.gradle" > "$W/seen"\n[ -f "$W/kill" ] && kill -9 $PPID\nexit 0\n' > "$W/bin/flutter"
chmod +x "$W"/bin/*; export PATH=$(cygpath -u "$W")/bin:$PATH
sums() { ( cd "$1" && cat $FILES | tr -d '\r' | sha1sum ); }
WANT=$(sums "$R")
bash "$W/build-phone.sh" "$W/d1" 1 >/dev/null 2>&1; check 'a normal build puts the files back' '[ "$(sums "$W/repo")" = "$WANT" ] && [ "$(cat "$W/seen")" = 1 ]'
touch "$W/kill"; bash "$W/build-phone.sh" "$W/d2" 2 >/dev/null 2>&1; rm "$W/kill"
check '(a killed build leaves its edits and the key)' '[ "$(sums "$W/repo")" != "$WANT" ] && [ -f "$W/repo/$A/app/church.jks" ]'
bash "$W/build-phone.sh" "$W/d3" 3 >/dev/null 2>&1; check 'the next build puts the real files back' '[ "$(sums "$W/repo")" = "$WANT" ]'
check 'and still builds the church app' '[ "$(cat "$W/seen")" = 1 ]'
touch "$W/kill"; bash "$W/build-phone.sh" "$W/d4" 4 >/dev/null 2>&1; rm "$W/kill" "$W/seen"
bash "$W/build-phone.sh" --undo >/dev/null 2>&1; check '--undo cleans up and builds nothing' '[ "$(sums "$W/repo")" = "$WANT" ] && [ ! -f "$W/seen" ] && [ ! -f "$W/repo/$A/app/church.jks" ] && [ ! -f "$W/repo/$A/key.properties" ]'
echo; [ $BAD = 0 ] && echo "all passed" || { echo "$BAD FAILED"; exit 1; }
