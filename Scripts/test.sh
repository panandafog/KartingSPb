#!/bin/sh
set -eu

cd "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"

destination=${TEST_DESTINATION:-}
if [ -z "$destination" ]; then
    destination=$(python3 Scripts/test-simulator.py)
fi

build_directory="DerivedData/Tests"
mkdir -p "$build_directory/TestRuns"
run_directory=$(mktemp -d "$build_directory/TestRuns/run.XXXXXX")
result_bundle="$run_directory/KartingTests.xcresult"

printf 'Test destination: %s\nTest results: %s\n' "$destination" "$result_bundle"
exec xcodebuild -project Karting.xcodeproj -scheme Karting -configuration Debug \
    -onlyUsePackageVersionsFromResolvedFile -destination "$destination" -derivedDataPath "$build_directory" \
    -resultBundlePath "$result_bundle" -parallel-testing-enabled NO \
    -only-testing:KartingTests CODE_SIGNING_ALLOWED=NO test
