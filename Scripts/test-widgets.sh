#!/bin/sh
# Use a dedicated simulator with no ongoing race. Never runs on a physical device.
set -eu
cd "$(dirname "$0")/.."
phone=${1:?Pass an iPhone simulator UDID}
build=DerivedData/Tests
mkdir -p "$build"
out=$(mktemp -d "$build/widgets.XXXXXX")
echo "Widget test results in $out"
xcrun simctl bootstatus "$phone" -b > "$out/boot.log"
# Some Xcode versions launch the host via the simulator's launchd.
# Restore its test flag even if the build fails.
prior=$(xcrun simctl spawn "$phone" launchctl getenv KARTING_ACTIVITY_TEST 2>/dev/null || true)
restore() {
    if [ -n "$prior" ]; then
        xcrun simctl spawn "$phone" launchctl setenv KARTING_ACTIVITY_TEST "$prior"
    else
        xcrun simctl spawn "$phone" launchctl unsetenv KARTING_ACTIVITY_TEST
    fi
}
trap restore EXIT
xcrun simctl spawn "$phone" launchctl setenv KARTING_ACTIVITY_TEST 1
TEST_RUNNER_KARTING_ACTIVITY_TEST=1 xcodebuild -project Karting.xcodeproj -scheme Karting -configuration Debug \
    -onlyUsePackageVersionsFromResolvedFile -destination "platform=iOS Simulator,id=$phone" \
    -derivedDataPath "$build" -resultBundlePath "$out/report.xcresult" -parallel-testing-enabled NO \
    -only-testing:KartingTests/WidgetIntegrationTests CODE_SIGNING_ALLOWED=NO test > "$out/test.log" 2>&1 || {
    tail -40 "$out/test.log" >&2
    exit 1
}
xcrun xcresulttool export attachments --path "$out/report.xcresult" --output-path "$out/screenshots"
for check in testActivityKitFollowsSelectedDriver testActivityKitRenewsSelectedDriversDeadlineOnTheSameLap \
             testActivityKitPauseRecoveryAndOptOut testControlStartsOneWaitAndReusesItsActivity \
             testOpeningPersonalActivityFollowsItsClubWithoutStartingAudio testCompactRaceActivityWithShippedTranslations; do
    if ! grep -q "$check.*passed" "$out/test.log"; then
        echo "$check did not run. Check for an existing activity and inspect $out/test.log." >&2
        exit 1
    fi
done
