# Karting SPb for iOS

Karting SPb brings together timing APIs and public race archives from karting clubs in Saint Petersburg, Russia. Follow live races, review lap-by-lap results, and compare drivers and karts.

[Join the iOS beta on TestFlight](https://testflight.apple.com/join/Ynr6T8mq) · [Android app](https://github.com/panandafog/KartingSPb-Android) · [Shared Swift package](https://github.com/panandafog/KartingCore)

## Features

- Live standings, lap times, gaps, and estimated lap progress.
- Race archives with lap-time and position charts. Sector times and pit stops are available where the timing source publishes them.
- Driver profiles, favorites, and driver and kart leaderboards.

The iOS app supports Drive, Narvskaya, Premium, Pulkovo, Revo, and Primo Karting. Data coverage varies by track. Public sources include the [Kart Chrono archive for Drive](https://rodeodrive.kartchrono.com/archive/) and the [Saint Petersburg karting timing archive](https://timing.batyrshin.name/).

## Repositories

| Repository | Responsibility |
| --- | --- |
| **KartingSPb** (this repository) | SwiftUI screens, iOS services, Live Activities, and session storage |
| [KartingSPb-Android](https://github.com/panandafog/KartingSPb-Android) | Kotlin and Compose screens, Android services, and the JNI bridge |
| [KartingCore](https://github.com/panandafog/KartingCore) | Shared race and profile models, timing parsers, Primo profiles, history, progress and Best Times, pilot matching, and lap calculations |

Use [GitHub Issues](https://github.com/panandafog/KartingSPb/issues) to report bugs, suggest features, and follow planned work.

## Build on macOS

You need the iOS checkout and [KartingCore 0.11.0](https://github.com/panandafog/KartingCore/tree/0.11.0). Run this command from the iOS repository root if you don't already have a sibling `KartingCore` checkout.

```sh
git clone --branch 0.11.0 --depth 1 https://github.com/panandafog/KartingCore.git ../KartingCore
```

Xcode loads the package from `../KartingCore` and bundles its `Resources/ActivityBoxVenues.json` file. If you also work on Android, both apps can use the same checkout. Local changes to that checkout affect both builds.

The app uses Swift 6, SwiftUI, and Swift Charts and requires iOS 17 or later. Open `Karting.xcodeproj` in Xcode and run the `Karting` scheme on an iOS simulator. Select your own development team in Xcode to build for a physical device.

```sh
make build
```

## Tests and contributions

Run the `KartingTests` suite with `make test` or `make ci`. The runner uses an available simulator from the newest installed iOS runtime. The shared package has its own offline tests.

```sh
make test
swift test --package-path ../KartingCore
```

Xcode writes a fresh `.xcresult` bundle under `DerivedData/Tests/TestRuns/` for each run. Automatic simulator selection uses Python 3. To choose another simulator, run `make test TEST_DESTINATION='platform=iOS Simulator,name=iPhone 17'`.

[GitHub Actions](.github/workflows/tests.yml) runs `make ci` on a GitHub-hosted `macos-26` runner. It selects a simulator by ID for the active Xcode SDK and installs the runtime or creates a device when needed. It runs on pushes to `main`, `dev`, and `feature/**` branches, and on pull requests into `main` or `dev`. Download the test log and `.xcresult` from the workflow run's artifacts.

Start iOS feature branches from `dev` and target `dev` in pull requests. If a change depends on a new KartingCore revision, publish that revision first and update the commit in [the test workflow](.github/workflows/tests.yml). CI fetches that exact commit, so local changes in the sibling directory are invisible to the runner.

The Xcode project is checked into Git. After adding, moving, or removing iOS source files, run `make project` with XcodeGen installed to regenerate it from `project.yml`. Run `make lint` with SwiftLint installed to check code style.

## Project layout

| Directory | Contents |
| --- | --- |
| `Karting/App` | App entry point, tab navigation, and dependency configuration |
| `Karting/Features` | Screens and shared presentation components |
| `Shared` and `RaceWidget` | Types shared by the iOS targets and the Live Activity widget |
| `Karting/Domain` | iOS data interfaces, domain extensions and source-specific logic |
| `Karting/Data` | Source adapters, networking, local storage, and iOS-specific parsers |
| `Tests` | Tests for parsing, race data, and app behavior |

See the [App Store workflow](AppStore/README.md) for FramePilot captures, offline checks and manual listing updates.
