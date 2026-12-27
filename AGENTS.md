# Contributing to Karting SPb

This repository contains the SwiftUI app for iOS 17 and later. [KartingSPb-Android](https://github.com/panandafog/KartingSPb-Android) is the Kotlin client. Both consume [KartingCore](https://github.com/panandafog/KartingCore), a separate Swift package.

## Workflow

- Base contributions on `dev` and open pull requests against `dev`. Changes reach `main` through a pull request.
- Keep each pull request focused. Describe what changed for users and how you verified it.
- Follow the existing Swift and SwiftUI conventions. Reuse shared components and models where they fit.

## Working across repositories

- Check `git status -sb` in each repository you intend to change. Read its own `AGENTS.md` before editing. Keep commits separate and link dependent pull requests.
- Use the exact release in `project.yml` and the checked-in Xcode `Package.resolved`. A separate checkout is only required when working on the package itself.
- Put shared account and race models, Activity Box request construction, response parsing, pilot matching, live feed state, and lap calculations in KartingCore. Keep SwiftUI, Keychain, network transport, and iOS lifecycle handling here. `Shared/` is for the iOS app and widget.
- Run `swift test` in the KartingCore repository for shared changes. After publication, [update the package manually](README.md#updating-kartingcore) and run `make ci`. Keep the resolved commit, generated Xcode project and bundled venue configuration in sync. Android has an independent version pin.

## Issue tracking

- Use [GitHub Issues](https://github.com/panandafog/KartingSPb/issues) for bugs, feature requests, research questions, and longer-term plans. Keep the backlog there.
- Search existing issues first. Update a matching issue or link related work to avoid duplicates.
- Write new issues in English. Use a short title, describe the problem or question, and state what would resolve it. Include reproduction steps for bugs when available.
- Apply a type label such as `bug` or `enhancement` and a relevant `area: …` label when available. Keep credentials and personal data out of reports.
- Reference related issues in pull requests. Use closing keywords only when the change fully resolves the issue.

## Project structure

- `Karting/App` contains the app entry point, tab navigation, and dependency configuration in `AppServices`.
- `Karting/Features` contains screens. Reuse the race, driver, and kart presentation models in `Features/Shared` so they behave consistently across screens.
- `RaceWidget` renders Live Activities using the types in `Shared`.
- `Karting/Domain` contains data models, source interfaces such as `RaceArchive`, `PilotCatalog`, and `LiveTimingSource`, and logic shared across sources.
- `Karting/Data` implements those interfaces and handles provider requests, parsing, and local storage. Keep HTTP and WebSocket transport in `Data/Transport`.

## Timing data

- Choose data sources and fallbacks according to each track's capabilities. Apply shared parsing and matching rules to every track where the underlying data supports them.
- Treat provider IDs as scoped to their source and track. Link driver profiles only when the available evidence identifies one match. A matching name or nickname alone is insufficient.
- Preserve the actual data source in presentation models so source labels remain accurate when a fallback is used or results are combined. Count a race once when it can be matched across sources.

## App Store

- Write public listing text and future release notes in terms of features and clubs. Keep timing provider names and API details out of both localizations.

## Build and verification

- Open `Karting.xcodeproj` and use the `Karting` scheme. Run `make build` for a simulator build and `make lint` for SwiftLint.
- When source files are added, moved, or removed, run `make project` with XcodeGen and review the generated changes before committing.
- Run `make test` for the `KartingTests` simulator suite. Run the relevant tests for changes to parsing, matching, or ranking calculations. Use fixtures for timing data so checks can run without a live feed.
- Keep new or changed user-facing strings available in Russian and English in `Karting/Resources/Localizable.xcstrings`.
