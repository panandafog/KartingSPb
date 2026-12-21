"""Offline checks by default. Only explicit upload modes write to Apple."""
import argparse
import os
import sys

from .asc import Client, Store, screenshots
from .metadata import ReleaseError, listing, screenshot_files


def run(mode, review=False):
    config, identity, locales, copyright, details = listing()
    images = {(locale, group["folder"]): screenshot_files(group, locale)
              for locale in locales for group in config["screenshotGroups"]}
    print(f"{identity['bundleId']} iOS {identity['version']} · {len(locales)} locales · "
          f"{sum(map(len, images.values()))} screenshots")
    if mode == "check":
        return
    if review and mode in ("metadata", "upload") and not os.getenv("ASC_REVIEW_CONTACT_PHONE", "").strip():
        raise ReleaseError("Set ASC_REVIEW_CONTACT_PHONE to include review details.")
    store = Store(Client(), identity, config, {})
    version = store.prepare_version(dry_run=mode == "status")
    if mode == "status":
        return
    print("Editable version confirmed.")
    if mode == "prepare":
        return
    results = store.metadata(version, locales, copyright)
    if review:
        store.configure_review(version, details)
    if mode == "upload":
        for locale, result in results.items():
            for group in config["screenshotGroups"]:
                screenshots(store, result, group, images[locale, group["folder"]])
    print("Draft updated. No review submitted.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["check", "status", "prepare", "metadata", "upload"], nargs="?", default="check")
    parser.add_argument("--review-details", action="store_true")
    args = parser.parse_args()
    try:
        run(args.mode, args.review_details)
    except (ReleaseError, KeyError, IndexError, OSError) as exc:
        sys.exit(f"Store preparation failed: {exc}")
