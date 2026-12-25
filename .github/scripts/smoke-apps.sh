#!/usr/bin/env bash
# No hardware access, account or credentials. Connected previews use only
# explicitly labelled synthetic data from the Simulator-only fixture.
set -euo pipefail
: "${RUNNER_TEMP:?GitHub runner required}"
bundle=io.github.tinyredphoenix.HeyM
work="$(mktemp -d "$RUNNER_TEMP/heym-smoke.XXXXXX")"
mkdir -p "$work/sim" .ci/screenshots
ditto -x -k .ci/packages/simulator/HeyM-iOS-Simulator.app.zip "$work/sim"

# Prefer the newest installed iOS runtime with a standard iPhone device.
# Only choose available devices, never download a runtime on demand.
device="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
pairs=[]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m=re.search(r"[.]iOS-(\d+(?:-\d+)*)$", runtime)
    if not m: continue
    version=tuple(map(int, m.group(1).split("-")))
    if version < (17,): continue
    for d in devices:
        if d.get("isAvailable") and d["name"].startswith("iPhone"):
            pairs.append((version, "Pro" not in d["name"] and "Plus" not in d["name"], d["name"], d["udid"]))
if not pairs: sys.exit("No installed compatible iPhone Simulator runtime.")
print(max(pairs)[-1])')"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$work/sim/HeyM.app"
xcrun simctl get_app_container "$device" "$bundle" app >/dev/null
# Return failure if HeyM crashed before we could capture its first screen.
launch_and_capture() {
  local name="$1" launched pid
  shift
  launched="$(xcrun simctl launch --terminate-running-process "$device" "$bundle" "$@")"
  pid="${launched##*: }"
  [[ "$pid" =~ ^[0-9]+$ ]]
  sleep 3
  kill -0 "$pid"
  xcrun simctl io "$device" screenshot ".ci/screenshots/$name.png"
  kill -0 "$pid"
  test -s ".ci/screenshots/$name.png"
}
xcrun simctl ui "$device" appearance light
launch_and_capture iPhone-light
xcrun simctl ui "$device" appearance dark
launch_and_capture iPhone-dark
xcrun simctl ui "$device" content_size accessibility-extra-large
launch_and_capture iPhone-dark-large-type

# Capture the connected UI for visual review as well as its real disconnected
# launch above. These arguments exist only in the Simulator target; the fixture
# must display a synthetic-data banner and provides no real earbud writes.
xcrun simctl ui "$device" content_size large
xcrun simctl ui "$device" appearance light
launch_and_capture iPhone-fixture-dashboard-light --heym-ui-fixture
for page in features customEqualizer curve spatialAudio dynamicAudio gestures fitTest gameMode \
            dualConnection wearDetection bassEnhancement smartVolume adaptiveVolume \
            microphoneDiagnostics locator deviceInformation; do
  launch_and_capture "iPhone-fixture-$page-light" --heym-ui-fixture "--heym-ui-page=$page"
done
xcrun simctl ui "$device" appearance dark
launch_and_capture iPhone-fixture-dashboard-dark --heym-ui-fixture
launch_and_capture iPhone-fixture-curve-dark --heym-ui-fixture --heym-ui-page=curve
xcrun simctl ui "$device" content_size accessibility-extra-large
launch_and_capture iPhone-fixture-dashboard-dark-large-type --heym-ui-fixture
launch_and_capture iPhone-fixture-fitTest-dark-large-type --heym-ui-fixture --heym-ui-page=fitTest
xcrun simctl terminate "$device" "$bundle"
echo 'Packaged Simulator app launched in light, dark and larger text modes. Captured disconnected and labelled synthetic connected feature previews; no hardware compatibility asserted.'
