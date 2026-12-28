#!/bin/sh
# A dedicated pair only. No account, phone, simulator taps or release credentials.
set -eu
cd "$(dirname "$0")/.."
phone=${1:?Pass the paired iPhone and watch simulator UDIDs}
watch=${2:?Pass the paired watch simulator UDID}
app=com.panandafog.karting
companion=$app.watchkitapp
build=DerivedData/Tests
mkdir -p "$build"
out=$(mktemp -d "$build/watch.XXXXXX")
echo "Screenshots and test log in $out"
xcrun simctl list pairs -j | python3 -c '
import json,sys
phone,watch=sys.argv[1:]
if not any(p["phone"]["udid"]==phone and p["watch"]["udid"]==watch
           for p in json.load(sys.stdin)["pairs"].values()):
    sys.exit("These simulators are not paired")
' "$phone" "$watch"
for sim in "$phone" "$watch"; do
    xcrun simctl bootstatus "$sim" -b > "$out/$sim.log"
done
xcodebuild -project Karting.xcodeproj -scheme Karting -configuration Debug \
    -onlyUsePackageVersionsFromResolvedFile -destination "platform=iOS Simulator,id=$phone" \
    -derivedDataPath "$build" CODE_SIGNING_ALLOWED=NO build > "$out/build.log"
stop() {
    xcrun simctl terminate "$watch" "$companion" 2>/dev/null || true
    xcrun simctl terminate "$phone" "$app" 2>/dev/null || true
}
stop
trap stop EXIT
products="$build/Build/Products"
watchInfo="$products/Debug-iphonesimulator/Karting.app/Watch/KartingWatch.app/Info.plist"
test "$(plutil -extract WKSupportsLiveActivityLaunchAttributeTypes.0 raw "$watchInfo")" = RaceActivityAttributes
xcrun simctl install "$phone" "$products/Debug-iphonesimulator/Karting.app"
xcrun simctl install "$watch" "$products/Debug-watchsimulator/KartingWatch.app"
xcrun simctl launch --terminate-running-process "$phone" "$app" -raceTrack premium --watch-test --watch-silent
sleep 5
xcrun simctl launch --console --terminate-running-process "$watch" "$companion" --watch-round-trip > "$out/messages" 2>&1 &
console=$!
deadline=$(($(date +%s) + 145))
expect() {
    while ! grep -q "^fixture $1" "$out/messages"; do
        if [ "$(date +%s)" -gt "$deadline" ] || ! kill -0 "$console" 2>/dev/null; then
            echo "Missing watch event: $1" >&2
            grep '^fixture ' "$out/messages" >&2 || true
            xcrun simctl io "$watch" screenshot "$out/failure.png"
            exit 1
        fi
        sleep 1
    done
    sleep 1
    xcrun simctl io "$watch" screenshot "$out/$2.png" 2>/dev/null
    echo "$2 passed"
}
expect "poll off grid 0" readiness
expect "start waiting grid 0" start
expect "poll waiting grid 0" waiting
expect "poll running racing 0" grid
expect "poll running racing 1" first-lap
expect "poll off finished 2" finish
test "$(grep -c '^fixture start ' "$out/messages")" -eq 1
test "$(grep -c '^fixture detected$' "$out/messages")" -eq 1
echo "One race detection haptic passed"
xcrun swift Scripts/test-watch-layout.swift "$out"/*.png
