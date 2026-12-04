#!/bin/bash
# Phone APK build (church.maranatharo.rustdesk), 4g heap. Usage: android/build-phone.sh <scratch dir> <build number>
# Signing key comes from the vault; build.gradle, gradle.properties, AndroidManifest.xml are restored on exit.
# Install: adb -s <phone> install -r flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk (never a 4xxx build, never clear data).
D="$1"; N="${2:?build number}"; mkdir -p "$D/orig"; P=C:/dev/rustdesk-power; AA=$P/flutter/android
cp $AA/app/build.gradle $AA/gradle.properties $AA/app/src/main/AndroidManifest.xml "$D/orig/"
restore() {
  rm -f $AA/key.properties $AA/app/church.jks
  cp "$D/orig/build.gradle" $AA/app/build.gradle
  cp "$D/orig/gradle.properties" $AA/gradle.properties
  cp "$D/orig/AndroidManifest.xml" $AA/app/src/main/AndroidManifest.xml
  echo "RESTORED $(date +%T)"
}
trap restore EXIT
sed -i 's/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx4g/' $AA/gradle.properties
sed -i 's/applicationId "com.carriez.flutter_hbb"/applicationId "church.maranatharo.rustdesk"/' $AA/app/build.gradle
sed -i '0,/android:label="RustDesk"/s//android:label="RustDesk Church"/' $AA/app/src/main/AndroidManifest.xml
grep jvmargs $AA/gradle.properties; grep applicationId $AA/app/build.gradle; grep -m1 'label="RustDesk Church"' $AA/app/src/main/AndroidManifest.xml
vault run rustdesk-android-signing -- bash -c 'printf "%s" "$RUSTDESK_ANDROID_SIGNING_KEYSTORE_B64" | base64 -d > C:/dev/rustdesk-power/flutter/android/app/church.jks && printf "storePassword=%s\nkeyPassword=%s\nkeyAlias=church\nstoreFile=church.jks\n" "$RUSTDESK_ANDROID_SIGNING_PASSWORD" "$RUSTDESK_ANDROID_SIGNING_PASSWORD" > C:/dev/rustdesk-power/flutter/android/key.properties'
ls -la $AA/key.properties $AA/app/church.jks | awk '{print $5, $NF}'
export JAVA_HOME="C:/Program Files/Microsoft/jdk-17.0.20.8-hotspot" ANDROID_HOME=C:/dev/tools/android-sdk
export PATH="$JAVA_HOME/bin:$PATH"
cd $P/flutter && echo "BUILD START $(date +%T)" && C:/dev/tools/flutter-rustdesk/bin/flutter build apk --release --target-platform android-arm64 --split-per-abi --build-number "$N"
echo "FLUTTER EXIT $? $(date +%T)"
