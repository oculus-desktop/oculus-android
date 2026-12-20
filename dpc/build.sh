#!/bin/sh
# Builds the device manager APK. Needs a JDK, the Android build tools and android.jar (API 33), and a signing key:
#   build.sh BUILD_TOOLS_DIR ANDROID_JAR KEYSTORE_P12 OUTPUT_APK   (the keystore password comes from $KEYSTORE_PASS)
set -eu
[ $# -eq 4 ] || { echo "usage: $0 BUILD_TOOLS_DIR ANDROID_JAR KEYSTORE_P12 OUTPUT_APK" >&2; exit 2; }
: "${KEYSTORE_PASS:?}"
tools=$(realpath "$1") jar=$(realpath "$2") key=$(realpath "$3") output=$(realpath -m "$4")
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$tools/aapt2" compile --dir res -o "$work/res.zip"
"$tools/aapt2" link -I "$jar" --manifest AndroidManifest.xml -o "$work/unaligned.apk" "$work/res.zip"
javac --release 11 -classpath "$jar" -d "$work/obj" src/com/oculusdesktop/dpc/*.java
"$tools/d8" --min-api 33 --lib "$jar" --output "$work" "$work"/obj/com/oculusdesktop/dpc/*.class
(cd "$work" && zip -q unaligned.apk classes.dex)
"$tools/zipalign" -f 4 "$work/unaligned.apk" "$work/aligned.apk"
"$tools/apksigner" sign --ks "$key" --ks-pass env:KEYSTORE_PASS --out "$output" "$work/aligned.apk"
