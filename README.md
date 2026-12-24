# Karting SPb

Karting SPb is an iOS app for karting tracks in Saint Petersburg, Russia. It aggregates data from multiple timing APIs and public race archives so you can follow live races, review lap-by-lap results, and compare drivers and karts in one place.

[iOS on the App Store](https://apps.apple.com/app/id6843827187) · [Download the latest Android APK](https://github.com/panandafog/KartingSPb-Android/releases/latest/download/KartingSPb-arm64-v8a.apk) · [iOS beta on TestFlight](https://testflight.apple.com/join/Ynr6T8mq)

[iOS source](https://github.com/panandafog/KartingSPb) · [Android source](https://github.com/panandafog/KartingSPb-Android) · [Shared Swift package](https://github.com/panandafog/KartingCore)

## Features

- Live standings, lap times, gaps, and estimated lap progress.
- Race archives with lap-time and position charts. Sector times and pit stops are available where the timing source publishes them.
- Driver profiles, favorites, and driver and kart leaderboards.

Supported tracks include Drive, Narvskaya, Premium, Pulkovo, and Revo. Data coverage varies by track. Public sources include the [Kart Chrono archive for Drive](https://rodeodrive.kartchrono.com/archive/) and the [Saint Petersburg karting timing archive](https://timing.batyrshin.name/).

## Development

Use [GitHub Issues](https://github.com/panandafog/KartingSPb/issues) to report bugs, suggest features, and follow planned work.

The app uses Swift 6, SwiftUI, and Swift Charts and requires iOS 17 or later. Open `Karting.xcodeproj` in Xcode and run the `Karting` scheme on an iOS simulator. Select your own development team in Xcode to build for a physical device.

```sh
make build
```

Run the `KartingTests` suite with `make test` or `make ci`. The runner uses an available simulator from the newest installed iOS runtime. Set `TEST_DESTINATION` to choose another simulator.

```sh
make test
make test TEST_DESTINATION='platform=iOS Simulator,name=iPhone 17'
```

Xcode writes a fresh `.xcresult` bundle under `DerivedData/Tests/TestRuns/` for each run. Automatic simulator selection uses Python 3.

[GitHub Actions](.github/workflows/tests.yml) runs `make ci` on a GitHub-hosted `macos-26` runner. It selects a simulator by ID for the active Xcode SDK and installs the runtime or creates a device when needed. It runs on pushes to `main`, `dev`, and `feature/*` branches, and on pull requests into `main` or `dev`. Download the test log and `.xcresult` from the workflow run's artifacts.

The Xcode project is checked into Git. After adding, moving, or removing source files, run `make project` with XcodeGen installed to regenerate it from `project.yml`. Run `make lint` with SwiftLint installed to check code style.

| Directory | Contents |
| --- | --- |
| `Karting/App` | App entry point, tab navigation, and dependency configuration |
| `Karting/Features` | Screens and shared presentation components |
| `Karting/Domain` | Race and driver models and data interfaces |
| `Karting/Data` | Source adapters, parsers, networking, and local storage |
| `Tests` | Tests for parsing, race data, and app behavior |

See the [App Store workflow](AppStore/README.md) for FramePilot captures, offline checks and manual listing updates.
