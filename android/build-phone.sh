#!/bin/bash
# Phone APK build (church.maranatharo.rustdesk), 4g heap. Usage: android/build-phone.sh <scratch dir> <build number>, or --undo
# Signing key comes from the vault; its edits in build.gradle, gradle.properties, AndroidManifest.xml are taken out on exit.
# Install: adb -s <phone> install -r flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk (never a 4xxx build, never clear data).
P=C:/dev/rustdesk-power; AA=$P/flutter/android
# Here while a build has its edits in the tree: its process and the three files as they were. A build that was killed
# leaves it behind. Its edits must go then, else they pass for someone's work, or end up in a commit.
CUT=$P/.git/phone-build
running() {  # the build noted there still runs (or Windows does not say)
  local pid out; pid=$(cat "$CUT/pid" 2>/dev/null); [ -n "$pid" ] || return 1
  out=$(tasklist.exe //FI "PID eq $pid" //NH 2>/dev/null); [ -z "$out" ] || echo "$out" | grep -qi '^bash\.exe'
}
# Takes back only what the build changed: a line that was different already, or any other edit, is a person's and stays.
# (-b keeps the CRLF.)
back() {  # $1 = file, $2 = the stock text, $3 = the text of the phone build
  ! grep -qF -- "$2" "$CUT/$(basename "$1")" || sed -b -i "0,/$3/s//$2/" "$1"
}
undo() {
  [ -d "$CUT" ] || return 0
  rm -f $AA/key.properties $AA/app/church.jks
  back $AA/gradle.properties org.gradle.jvmargs=-Xmx1024M org.gradle.jvmargs=-Xmx4g &&
    back $AA/app/build.gradle 'applicationId "com.carriez.flutter_hbb"' 'applicationId "church.maranatharo.rustdesk"' &&
    back $AA/app/src/main/AndroidManifest.xml 'android:label="RustDesk"' 'android:label="RustDesk Church"' ||
    { echo "could not take the edits out (a file is locked): the next run tries again"; return 1; }
  rm -rf "$CUT"; echo "RESTORED $(date +%T)"
}
if running; then
  echo "a phone build is running (process $(cat "$CUT/pid")): left alone"; [ "$1" = --undo ]; exit
fi
undo || exit 1; [ "$1" = --undo ] && exit 0
D="$1"; N="${2:?build number}"; mkdir -p "$D/orig"
cp $AA/app/build.gradle $AA/gradle.properties $AA/app/src/main/AndroidManifest.xml "$D/orig/" || exit 1
rm -rf "$CUT.new"; cp -r "$D/orig" "$CUT.new" && cat /proc/$$/winpid > "$CUT.new/pid" && mv "$CUT.new" "$CUT" || exit 1
trap undo EXIT
sed -b -i 's/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx4g/' $AA/gradle.properties
sed -b -i 's/applicationId "com.carriez.flutter_hbb"/applicationId "church.maranatharo.rustdesk"/' $AA/app/build.gradle
sed -b -i '0,/android:label="RustDesk"/s//android:label="RustDesk Church"/' $AA/app/src/main/AndroidManifest.xml
grep jvmargs $AA/gradle.properties; grep applicationId $AA/app/build.gradle; grep -m1 'label="RustDesk Church"' $AA/app/src/main/AndroidManifest.xml
vault run rustdesk-android-signing -- bash -c 'printf "%s" "$RUSTDESK_ANDROID_SIGNING_KEYSTORE_B64" | base64 -d > C:/dev/rustdesk-power/flutter/android/app/church.jks && printf "storePassword=%s\nkeyPassword=%s\nkeyAlias=church\nstoreFile=church.jks\n" "$RUSTDESK_ANDROID_SIGNING_PASSWORD" "$RUSTDESK_ANDROID_SIGNING_PASSWORD" > C:/dev/rustdesk-power/flutter/android/key.properties'
ls -la $AA/key.properties $AA/app/church.jks | awk '{print $5, $NF}'
export JAVA_HOME="C:/Program Files/Microsoft/jdk-17.0.20.8-hotspot" ANDROID_HOME=C:/dev/tools/android-sdk
export PATH="$JAVA_HOME/bin:$PATH"
cd $P/flutter && echo "BUILD START $(date +%T)" && C:/dev/tools/flutter-rustdesk/bin/flutter build apk --release --target-platform android-arm64 --split-per-abi --build-number "$N"
echo "FLUTTER EXIT $? $(date +%T)"
