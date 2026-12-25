# App Store workflow

[Listing and review notes](app-store-metadata.md) · [Submission checklist](release-checklist.md)

## Local checks

Run `make store-check` with Python 3.12 or later. This checks both languages, the project version, the bundle identifier and the ordered RGB screenshots. The offline tests exercise the API client with fake responses. The same checks run on GitHub alongside the existing iOS test job. They use no Apple credentials.

## Capture

Screenshot capture builds the iOS app. Set up the [sibling KartingCore checkout](../README.md#build-on-macos) first. The metadata-only checks above can run without Xcode or KartingCore.

On a Mac with Xcode, install an iOS runtime supporting iPhone 17 Pro Max and iPad Pro 13-inch (M5). Put [FramePilot](https://github.com/panandafog/FramePilot) next to this checkout, or set `FRAMEPILOT_ROOT` to a checkout or `FRAMEPILOT_CLI` to the built executable.

```sh
make store-capture
```

By default the newest installed compatible runtime is used. To select a version, run e.g. `FRAMEPILOT_IOS=27.0 make store-capture`. To retry one theme after preparation, run `sh Scripts/framepilot.sh capture dark` or `sh Scripts/framepilot.sh capture light`.

FramePilot runs Debug on disposable simulators. Its `--screenshot-scene=` argument selects an offline sample club and opens live timing, race results, the profile or rankings. Only this simulator capture mode freezes the replay clock. Each theme has four scenes in English and Russian for each device.

Review the PNGs visually, including the language, selected tab and loaded content. Then pass the two specific run directories containing `run.json` in light, dark order.

```sh
python3 -m Scripts.release.import_screenshots "Build/FramePilot/Runs/light/<light-run>" "Build/FramePilot/Runs/dark/<dark-run>"
make store-check
```

Replace the placeholders before running. Import validates both runs before copying into `AppStore/screenshots/<device>/<locale>/<theme>`. Keep only reviewed exports in Git. Build products and raw runs stay under ignored `Build/`.

For one missing or blank shot, run e.g. `sh Scripts/framepilot.sh retry light iPad en-US race`. Check the image, then use `python3 -m Scripts.release.import_screenshots --retry PATH_TO_RETRY_RUN` and `make store-check`. This replaces just the requested scene in its original upload position.

## Manual GitHub Action

After the workflow reaches the default branch, open **Actions → Prepare App Store listing** and select `main` or `dev`. Both point at the same Apple app. Run **status** first. The target iOS version comes from the listing and must match Xcode.

Configure the **app-store** environment with deployment branches limited to `main` and `dev`. Use a team API key with permission to edit this app's listing. Add these environment secrets through GitHub settings.

| Name | Value |
| --- | --- |
| ASC_KEY_ID | Key ID |
| ASC_ISSUER_ID | Team issuer ID |
| ASC_PRIVATE_KEY_P8_BASE64 | Base64 of the entire .p8 file on one line |
| ASC_REVIEW_CONTACT_PHONE | Review phone, required only when including review details |

On macOS, `base64 -i /path/to/key.p8 | tr -d '\n' | pbcopy` copies the encoded value. Keep the key outside the checkout. Never put secrets in workflow inputs.

| Mode | Effect |
| --- | --- |
| status | Read-only preview of the current versions and planned action. Default. |
| prepare | Find or prepare the version only. No listing or review changes. |
| metadata | Prepare the version and update category, name, subtitle, URLs, promotional text, description, keywords and copyright. Include release notes for updates. |
| upload | Same changes plus eight screenshots per device and locale, light first. |

If the matching draft is editable, it is reused. For a new release, the workflow creates a version with manual release. For the first release, Apple may already have a single 1.0 or 1.0.0 placeholder. The workflow can change just that number when the draft is empty, has no build or submission history, and a valid App Store build exists for the requested version. Conflicting drafts, active reviews and older target versions stop the run. The workflow never deletes a version.

Select **Include review contact, demo credentials and notes** only when ready to update those fields. This uses the demo in the listing and the private phone secret. The Russian folder maps to Apple's `ru`. Existing matching screenshots are reused. Unrelated manual images block replacement in that set. A partial failure may leave earlier changes in the draft. Inspect the error, resolve it and rerun the same mode.

The workflow does not upload binaries, select a build, answer the age or privacy questionnaires, change price, submit for review or publish. Complete those steps separately.
