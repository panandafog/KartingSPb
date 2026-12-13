#!/bin/sh
set -eu

cd "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"

destination=${TEST_DESTINATION:-}
if [ -z "$destination" ]; then
    simulators=$(xcrun simctl list devices available --json)
    device_id=$(printf '%s\n' "$simulators" | python3 -c '
import json
import re
import sys

candidates = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)+)", runtime)
    if not version:
        continue
    release = tuple(map(int, version.group(1).split("-")))
    for device in devices:
        if device["isAvailable"] and device["name"].startswith(("iPhone", "iPad")):
            candidates.append((release, device["state"] == "Booted", device["name"].startswith("iPhone"),
                               device["name"], device["udid"]))

if not candidates:
    sys.exit("No iOS simulator is available. Install an iOS runtime in Xcode and add an iPhone or iPad simulator, or set TEST_DESTINATION.")
print(max(candidates)[-1])
')
    destination="platform=iOS Simulator,id=$device_id"
fi

build_directory="DerivedData/Tests"
mkdir -p "$build_directory/TestRuns"
run_directory=$(mktemp -d "$build_directory/TestRuns/run.XXXXXX")
result_bundle="$run_directory/KartingTests.xcresult"

printf 'Test destination: %s\nTest results: %s\n' "$destination" "$result_bundle"
exec xcodebuild -project Karting.xcodeproj -scheme Karting -configuration Debug \
    -destination "$destination" -derivedDataPath "$build_directory" \
    -resultBundlePath "$result_bundle" -parallel-testing-enabled NO \
    -only-testing:KartingTests CODE_SIGNING_ALLOWED=NO test
