#!/bin/bash
# Tests that a phone build leaves nothing of itself behind, also when it was killed, and never touches a person's edits.
# With stand-ins for flutter and the vault.
#   bash tests/release/build-phone-test.sh [path of a build-phone.sh, default: the one of this checkout]
R=$(cd "$(dirname "$0")/../.." && pwd); SRC=${1:-$R/android/build-phone.sh}; BAD=0
W=$(cygpath -m "$(mktemp -d)"); trap 'rm -rf "$W"' EXIT; export W
check() { if eval "$2"; then echo "ok   $1"; else BAD=$((BAD + 1)); echo "FAIL $1"; fi; }
A=flutter/android; FILES="$A/app/build.gradle $A/gradle.properties $A/app/src/main/AndroidManifest.xml"
PROPS=$W/repo/$A/gradle.properties; GRADLE=$W/repo/$A/app/build.gradle
mkdir -p "$W/repo/$A/app/src/main" "$W/repo/.git" "$W/bin"
fresh() { for f in $FILES; do cp "$R/$f" "$W/repo/$f"; done; }; fresh
sed "s#C:/dev/rustdesk-power#$W/repo#g; s#C:/dev/tools/flutter-rustdesk/bin/flutter#$W/bin/flutter#" "$SRC" > "$W/build-phone.sh"
if grep -v '^#' "$W/build-phone.sh" | grep -n 'dev/rustdesk\|bin/flutter' | grep -v "$W"; then echo "a real path is left: stopping"; exit 9; fi
printf '#!/bin/bash\necho key > "$W/repo/flutter/android/app/church.jks"; echo pass > "$W/repo/flutter/android/key.properties"\n' > "$W/bin/vault"
cat > "$W/bin/flutter" <<'EOF'
#!/bin/bash
grep -c "church.maranatharo" "$W/repo/flutter/android/app/build.gradle" > "$W/seen"
[ -f "$W/during" ] && bash "$W/during" > "$W/during.out" 2>&1
[ -f "$W/kill" ] && kill -9 $PPID
exit 0
EOF
chmod +x "$W"/bin/*; export PATH=$(cygpath -u "$W")/bin:$PATH
sums() { ( cd "$1" && cat $FILES | sha1sum ); }
build() { bash "$W/build-phone.sh" "$@" > "$W/out" 2>&1; }
killed() { touch "$W/kill"; build "$@" 2>/dev/null; rm "$W/kill"; }
WANT=$(sums "$R")
build "$W/d1" 1; check 'a normal build puts the files back' '[ "$(sums "$W/repo")" = "$WANT" ] && [ "$(cat "$W/seen")" = 1 ]'
killed "$W/d2" 2
check '(a killed build leaves its edits and the key)' '[ "$(sums "$W/repo")" != "$WANT" ] && [ -f "$W/repo/$A/app/church.jks" ]'
build "$W/d3" 3; check 'the next build puts the real files back' '[ "$(sums "$W/repo")" = "$WANT" ]'
check 'and still builds the church app' '[ "$(cat "$W/seen")" = 1 ]'
killed "$W/d4" 4; rm "$W/seen"
build --undo; check '--undo cleans up and builds nothing' '[ "$(sums "$W/repo")" = "$WANT" ] && [ ! -f "$W/seen" ] && [ ! -f "$W/repo/$A/app/church.jks" ] && [ ! -f "$W/repo/$A/key.properties" ]'

# A person's edits
sed -b -i 's/-Xmx1024M/-Xmx4g/' "$PROPS"; MINE=$(sums "$W/repo")
build --undo; check 'the same edit made by a person stays when no build was cut off' '[ "$(sums "$W/repo")" = "$MINE" ]'
build "$W/d5" 5; check 'and after a normal build' '[ "$(sums "$W/repo")" = "$MINE" ]'
killed "$W/d6" 6; build --undo; check 'and after a killed one' '[ "$(sums "$W/repo")" = "$MINE" ]'
fresh; echo 'echo "# mine" >> "$W/repo/flutter/android/gradle.properties"' > "$W/during"
build "$W/d7" 7; check 'an edit made during a build stays' 'grep -q "^# mine" "$PROPS" && grep -q "Xmx1024M" "$PROPS"'
fresh; killed "$W/d8" 8; build --undo; check 'an edit made before the clean-up stays' 'grep -q "^# mine" "$PROPS" && grep -q "Xmx1024M" "$PROPS" && ! grep -q church.maranatharo "$GRADLE"'

# The build still runs
fresh; echo 'bash "$W/build-phone.sh" --undo; grep -c church.maranatharo "$W/repo/flutter/android/app/build.gradle"; ls "$W/repo/flutter/android/app/church.jks"' > "$W/during"
build "$W/d9" 9; check '--undo leaves a build alone that still runs' 'grep -qx 1 "$W/during.out" && grep -q "app/church.jks$" "$W/during.out" && [ "$(sums "$W/repo")" = "$WANT" ]'
echo 'rm "$W/during"; rm "$W/seen"; bash "$W/build-phone.sh" "$W/d11" 11; [ -f "$W/seen" ] && echo "a second build ran"; grep -c church.maranatharo "$W/repo/flutter/android/app/build.gradle"' > "$W/during"
build "$W/d10" 10; check 'a second build does not start next to it' '! grep -q "a second build ran" "$W/during.out" && grep -qx 1 "$W/during.out" && [ "$(sums "$W/repo")" = "$WANT" ]'
echo; [ $BAD = 0 ] && echo "all passed" || { echo "$BAD FAILED"; exit 1; }
