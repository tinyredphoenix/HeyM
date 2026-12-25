#!/usr/bin/env bash
# Run only on the GitHub-hosted macOS builder, after both iOS Release builds.
set -euo pipefail
: "${RUNNER_TEMP:?GitHub runner required}"
src=.ci/DerivedData/Build/Products
out=.ci/packages
mkdir -p "$out"/{simulator,device}
validate() {
  local plist="$1" platform="$2"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == io.github.tinyredphoenix.HeyM ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms:0' "$plist")" == "$platform" ]]
  [[ -n "$(/usr/libexec/PlistBuddy -c 'Print :NSBluetoothAlwaysUsageDescription' "$plist")" ]]
}
sim="$src/Release-iphonesimulator/HeyM.app"
ios="$src/Release-iphoneos/HeyM.app"
validate "$sim/Info.plist" iPhoneSimulator
validate "$ios/Info.plist" iPhoneOS
lipo "$ios/HeyM" -verify_arch arm64
# Ship attribution both inside every app bundle and beside each download.
notice=THIRD_PARTY_NOTICES.md
test -s "$notice"
cp "$notice" "$sim/$notice"
cp "$notice" "$ios/$notice"
cp "$notice" "$out/simulator/$notice"
cp "$notice" "$out/device/$notice"
# Simulator packages never go on a physical phone.
ditto -c -k --keepParent "$sim" "$out/simulator/HeyM-iOS-Simulator.app.zip"
ditto -c -k --keepParent "$ios" "$out/device/HeyM-iPhone-UNSIGNED.app.zip"
test ! -e "$ios/embedded.mobileprovision"
stage="$(mktemp -d "$RUNNER_TEMP/heym-ipa.XXXXXX")"
mkdir "$stage/Payload"
ditto "$ios" "$stage/Payload/HeyM.app"
# Package the standard IPA layout without adding any certificates or profiles.
ditto -c -k --keepParent --norsrc "$stage/Payload" "$out/device/HeyM-iPhone-UNSIGNED.ipa"
unzip -p "$out/device/HeyM-iPhone-UNSIGNED.ipa" Payload/HeyM.app/Info.plist | plutil -lint -- -
# Fail packaging if any app archive dropped or changed the notice.
unzip -p "$out/simulator/HeyM-iOS-Simulator.app.zip" "HeyM.app/$notice" | cmp - "$notice"
unzip -p "$out/device/HeyM-iPhone-UNSIGNED.app.zip" "HeyM.app/$notice" | cmp - "$notice"
unzip -p "$out/device/HeyM-iPhone-UNSIGNED.ipa" "Payload/HeyM.app/$notice" | cmp - "$notice"
for dir in "$out/simulator" "$out/device"; do
  ( cd "$dir"; {
    for archive in *.zip *.ipa; do
      [[ -f "$archive" ]] || continue
      unzip -tq "$archive" >/dev/null
      shasum -a 256 "$archive"
    done
    shasum -a 256 "$notice"
  } > SHA256SUMS.txt )
  ( cd "$dir"; shasum -a 256 -c SHA256SUMS.txt )
done
