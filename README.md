# Karting SPb for iOS

Karting SPb brings together timing APIs and public race archives from karting clubs in Saint Petersburg, Russia. Follow live races, review lap-by-lap results, and compare drivers and karts.

[iOS on the App Store](https://apps.apple.com/app/id6843827187) · [Download the latest Android APK](https://github.com/panandafog/KartingSPb-Android/releases/latest) · [iOS beta on TestFlight](https://testflight.apple.com/join/Ynr6T8mq)

[iOS source](https://github.com/panandafog/KartingSPb) · [Android source](https://github.com/panandafog/KartingSPb-Android) · [Shared Swift package](https://github.com/panandafog/KartingCore)

## Features

- Live standings, lap times, gaps, and estimated lap progress.
- Race archives with lap-time and position charts. Sector times and pit stops are available where the timing source publishes them.
- Driver profiles, favorites, and driver and kart leaderboards.
- Driver-adjusted kart rankings offer **Balanced**, **Recent form** and **Classic**. Balanced reduces the effect of large time gaps and sparse comparisons. Recent form also halves the weight of older comparisons every two days. Classic preserves the original fit. Enable **3+ drivers** to hide karts with fewer than three distinct drivers contributing comparisons. Compare estimates within one group only.
- Open a kart from the adjusted ranking to compare it directly with another kart. The opponent with the most shared drivers is selected first. Each driver contributes a single vote across matching days. The median time gap and the two driving orders describe observed results independently of the ranking method.
- Enable **Kart trends** in **Experimental features** to see recurring opponents and relative lap time changes in driver-adjusted kart cards. One week compares two three-day windows and two weeks compares two six-day windows. Only completed days count. Shared races do not establish an official class. This option is off by default and leaves rankings unchanged.
- Small and medium **My statistics** Home Screen widgets follow the last club selected in the app. Open the app to refresh results. Primo shows the best lap from the latest race.
- **My pace** shows the latest time, change from the previous result, and a chart with the average of up to eight results. Faster times appear higher. **Driver overview** adds club totals and the three most recent results. Each point represents a race best, or an individual lap from the latest race at Primo. The charts appear once two results are available.
- **Latest result** shows the newest time with its race date or lap number. **Consistency** shows the gap between the fastest and slowest of up to eight recent results. Taller bars indicate faster times. **Personal top 3** ranks your three fastest times from the same series.

The iOS app supports Drive, Narvskaya, Premium, Pulkovo, Revo, and Primo Karting. Data coverage varies by track. Public sources include the [Kart Chrono archive for Drive](https://rodeodrive.kartchrono.com/archive/) and the [Saint Petersburg karting timing archive](https://timing.batyrshin.name/).

## Repositories

| Repository | Responsibility |
| --- | --- |
| **KartingSPb** (this repository) | SwiftUI screens, iOS services, Live Activities, and session storage |
| [KartingSPb-Android](https://github.com/panandafog/KartingSPb-Android) | Kotlin and Compose screens, Android services, and the JNI bridge |
| [KartingCore](https://github.com/panandafog/KartingCore) | Shared race and profile models, timing parsers, Primo profiles, history, progress and Best Times, pilot matching, and lap calculations |

Use [GitHub Issues](https://github.com/panandafog/KartingSPb/issues) to report bugs, suggest features, and follow planned work.

## Build on macOS

Xcode fetches the exact KartingCore version in [project.yml](project.yml). [Package.resolved](Karting.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) locks the Git revision. No sibling repository is required.

The app uses Swift 6, SwiftUI, and Swift Charts and requires iOS 17 or later. Open `Karting.xcodeproj` in Xcode and run the `Karting` scheme on an iOS simulator. Select your own development team in Xcode to build for a physical device.

```sh
make build
```

### Home Screen widget

For device builds, enable the same App Group for `Karting` and `RaceWidget`. If you use another team, register a group for your team and set its identifier in both [ClubStats.entitlements](ClubStats.entitlements) and [ClubWidgetStats.swift](Shared/ClubWidgetStats.swift). Only the selected club and display statistics are shared with the extension. The app handles profile requests.

### Race engineer voices

On iPhone, choose Russian in **Race engineer → Voice** to try five speaking styles. By default, the engineer announces the position and lap time rounded to tenths of a second. Each language remembers its own voice. The two optional Russian voices use clips generated offline with [GigaEdge TTS](https://huggingface.co/ai-sage/GigaEdge-Models/tree/d73a095e41605a0c943b3058d37b63e62c77fb5f/tts/model) ([component notices](https://huggingface.co/ai-sage/GigaEdge-Models/blob/d73a095e41605a0c943b3058d37b63e62c77fb5f/tts/model/NOTICE)). The app bundles the recordings and their indexes. It assembles announcements locally without downloading a model or sending timing data to a speech service.

Each [voice file](Karting/Resources/Engineer) is a 24 kHz mono AAC recording. Its matching JSON maps each phrase to a starting frame and a frame count in decoded audio. Keep both voices in sync when changing the vocabulary. `RussianEngineerTests` checks phrase coverage and compares the preview with the audio assembled for a race.

### Apple Watch companion

The `Karting` scheme embeds a watchOS 10+ companion. Install the iPhone app first, then run `KartingWatch` on its paired watch. Choose a club and sign in on iPhone. The watch can start or stop the race engineer and display personal timing. Audio, account data and voice settings stay on iPhone. Commands require a live connection. If a command goes unconfirmed, check the refreshed status before tapping again. Reconnecting never replays a command. After a confirmed finish, the watch shows the result for up to five minutes. Tap **Next race** to start waiting for another heat.

Before a race starts, the watch follows the club selected on iPhone. A wait started from the watch moves to the new club if a signed-in profile is available there. Otherwise the wait ends. A race already in progress stays with its original club. Changing clubs does not redirect a wait started on the phone.

**Start** on the watch uses your own profile. To follow another driver, select them in Live on iPhone. The watch then shows their name, kart, lap times and audio status. **Stop** ends that session on iPhone. In Debug builds, the watch also follows a test driver or a wait for a random driver in the next race. These selections stay separate from your personal results and start alerts.

With automatic Live Activities enabled, a detected race can appear in the Smart Stack on watchOS 11 and later. The compact card shows the kart, position and best lap when available. Starting with watchOS 11.1, tap the card to open the installed watch app. The tap only refreshes the dashboard. It never issues a voice command.

When the watch app is open, it requests a single haptic for a newly detected personal race. Otherwise iPhone requests a Live Activity alert for the paired watch. System settings and Focus determine how the alert is delivered. A waiting card, a driver selected for observation and reconnections to the same race do not trigger another start alert.

The four indicators before a start show the iPhone connection, club sign-in, audio output and timing feed. You can start waiting while the board connects. If the status is at least ten seconds old, the watch refreshes it first. Check the club and tap again when the button becomes available.

For starts after iOS has closed the phone app, open the selected club on iPhone while unlocked and let the profile and timing board load. With a remembered login, iPhone keeps a separate device-only Keychain record for up to 12 hours after refresh. It contains the pilot ID and either the validated board settings or the Primo nickname used to find a candidate. Primo still requires a matching member ID from timing. The record is available after the first unlock following a restart and is cleared on sign-out or account replacement. Passwords, login codes and session tokens keep their existing unlock requirement. If the watch requests an unlock, open the club again on iPhone.

To start both the engineer and a new Live Activity with iPhone locked, add **Start race engineer** to Control Center on Apple Watch (watchOS 26+) or iPhone (iOS 18+). The system runs this control on iPhone. Tapping again keeps the same session. Direct starts in the watch app can update an existing Live Activity while iPhone is locked. If there is no card yet, use the control or bring the iPhone app to the foreground.

To test a race offline on a physical pair, use Debug builds and disconnect the Xcode debugger before locking the phone.

1. Enable the race engineer and **Show debug options** on iPhone. Open **Test race detection**, leave **Background audio only** enabled and choose **Apple Watch test**.
2. Connect headphones to the iPhone, lock it, then tap **Start** on the watch. Repeat with **Start race engineer** in Control Center to verify the waiting Live Activity on the locked iPhone. The countdown waits for that command even when automatic start is enabled.
3. Listen for the waiting announcement, the start after 15 seconds and the two laps of 29 and 31 seconds. Lower your wrist during the race. Check the finish on the watch and stop the test on the phone.

For the same fixture on paired simulators, launch the Debug phone app with `--watch-test -raceTrack premium`. The longer `--simulate-grid -raceTrack premium` fixture starts a race after one minute. Adding `--watch-start` to that fixture skips the initial wait command but still respects the automatic start setting at race time. Add `--watch-silent` to either fixture to skip audio output.

## Tests and contributions

### Watch and widget integration tests

Use a dedicated pair from `xcrun simctl list pairs`. The scripts install Debug builds on the simulators and save logs and screenshots under `DerivedData/Tests`. Run the widget test while the phone has no active race. Run the scripts one at a time.

```sh
sh Scripts/test-widgets.sh "$PHONE_UDID"
sh Scripts/test-watch.sh "$PHONE_UDID" "$WATCH_UDID"
```

The widget suite renders the small, medium and large layouts and compact race cards in Russian and English. Its opt-in ActivityKit tests cover the transition from waiting to racing, club selection and recovery after an interruption. The watch script runs silently. It checks the paired iPhone response, one start command, one race detection haptic request, both laps and the finish. On a physical pair, also check Smart Stack placement, tap-to-open and haptics with the dashboard both open and closed. Locking the phone, Bluetooth routing and audible speech require the physical test above.

### Main suite

Run the `KartingTests` suite with `make test` or `make ci`. The runner uses an available simulator from the newest installed iOS runtime. The shared package runs its own offline tests separately.

```sh
make test
```

Xcode writes a fresh `.xcresult` bundle under `DerivedData/Tests/TestRuns/` for each run. Automatic simulator selection uses Python 3. To choose another simulator, run `make test TEST_DESTINATION='platform=iOS Simulator,name=iPhone 17'`.

[GitHub Actions](.github/workflows/tests.yml) runs `make ci` on a GitHub-hosted `macos-26` runner. It selects a simulator by ID for the active Xcode SDK and installs the runtime or creates a device when needed. It runs on pushes to `main`, `dev`, and `feature/**` branches, and on pull requests into `main` or `dev`. Download the test log and `.xcresult` from the workflow run's artifacts.

Start iOS feature branches from `dev` and target `dev` in pull requests.

### Updating KartingCore

Select a [published version](https://github.com/panandafog/KartingCore/tags) and change `packages.KartingCore.exactVersion` in `project.yml`. Run `make resolve-core` to regenerate the Xcode project, resolve the new revision and copy its venue configuration. Run `make ci` to check the app and confirm that the bundled configuration matches the pinned package. Review and commit the project, lockfile, manifest and any configuration changes together. Android updates independently.

The Xcode project is checked into Git. After adding, moving, or removing iOS source files, run `make project` with XcodeGen installed to regenerate it from `project.yml`. Run `make lint` with SwiftLint installed to check code style.

## Project layout

| Directory | Contents |
| --- | --- |
| `Karting/App` | App entry point, tab navigation, and dependency configuration |
| `Karting/Features` | Screens and shared presentation components |
| `Shared` and `RaceWidget` | Shared types, Live Activity and Home Screen statistics widget |
| `KartingWatch` and `WatchLink` | Watch interface and the command and status messages shared with iPhone |
| `Karting/Domain` | iOS data interfaces, domain extensions and source-specific logic |
| `Karting/Data` | Source adapters, networking, local storage, and iOS-specific parsers |
| `Tests` | Tests for parsing, race data, and app behavior |

See the [App Store workflow](AppStore/README.md) for FramePilot captures, offline checks and manual listing updates.
