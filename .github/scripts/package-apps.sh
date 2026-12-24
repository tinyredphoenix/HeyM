#!/usr/bin/env bash
# Run only on the GitHub-hosted macOS builder, after all three Release builds.
set -euo pipefail
: "${RUNNER_TEMP:?GitHub runner required}"
src=.ci/DerivedData/Build/Products
out=.ci/packages
mkdir -p "$out"/{mac,simulator,device}
validate() {
  local plist="$1" platform="$2"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == io.github.tinyredphoenix.HeyM ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms:0' "$plist")" == "$platform" ]]
  [[ -n "$(/usr/libexec/PlistBuddy -c 'Print :NSBluetoothAlwaysUsageDescription' "$plist")" ]]
}
mac="$src/Release/HeyM.app"
sim="$src/Release-iphonesimulator/HeyM.app"
ios="$src/Release-iphoneos/HeyM.app"
validate "$mac/Contents/Info.plist" MacOSX
validate "$sim/Info.plist" iPhoneSimulator
validate "$ios/Info.plist" iPhoneOS
lipo -verify_arch arm64 x86_64 "$mac/Contents/MacOS/HeyM"
lipo -verify_arch arm64 "$ios/HeyM"
# The app embeds no dynamic frameworks. An ad-hoc signature checks bundle
# integrity on the runner; it is not a Developer ID signature or notarization.
codesign --force --sign - --timestamp=none "$mac"
codesign --verify --deep --strict --all-architectures "$mac"
ditto -c -k --keepParent "$mac" "$out/mac/HeyM-macOS-universal-development.app.zip"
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
for dir in "$out"/*; do
  ( cd "$dir"; for archive in *.zip *.ipa; do
      [[ -f "$archive" ]] || continue
      unzip -tq "$archive" >/dev/null
      shasum -a 256 "$archive"
    done > SHA256SUMS.txt )
  ( cd "$dir"; shasum -a 256 -c SHA256SUMS.txt )
done
