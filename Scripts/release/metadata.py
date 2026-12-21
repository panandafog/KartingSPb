"""Read the same listing, scene order and image sizes locally and in CI."""
import json
from pathlib import Path
import re
import struct
import zlib

ROOT = Path(__file__).resolve().parents[2]
STORE = ROOT / "AppStore"
LOCALES = {"en-US": "en-US", "ru-RU": "ru"}
SCENES = ("live", "race", "profile", "rankings")
THEMES = ("light", "dark")
SIZES = {"iPhone": ("APP_IPHONE_67", [1320, 2868]), "iPad": ("APP_IPAD_PRO_3GEN_129", [2064, 2752])}


class ReleaseError(Exception):
    pass


def asc_locale(locale):
    return LOCALES[locale]


def release_notes(version, locale):
    path = STORE / "release-notes" / version / (locale + ".txt")
    if not path.exists():
        return None
    value = path.read_text().strip()
    if not value or len(value) > 4000:
        raise ReleaseError(f"Check release notes for {locale}.")
    return value


def listing():
    config = json.loads((STORE / "release.json").read_text())
    groups = config["screenshotGroups"]
    if len(groups) != 2 or {g["folder"]: (g["displayType"], g["size"]) for g in groups} != SIZES:
        raise ReleaseError("Check iPhone and iPad screenshot groups.")
    text = (ROOT / config["metadataSource"]).read_text()
    table = {k: v.strip("`") for k, v in re.findall(r"^\| ([^|]+?) \| ([^|]+?) \|$", text, re.M)}
    version, _ = table["Version / Build"].split(" / ")
    bundle = table["Bundle ID"]
    project = (ROOT / "Karting.xcodeproj/project.pbxproj").read_text()
    if (bundle != "com.panandafog.karting" or not re.fullmatch(r"\d+(?:\.\d+){1,2}", version)
            or f"MARKETING_VERSION = {version};" not in project or f"PRODUCT_BUNDLE_IDENTIFIER = {bundle};" not in project):
        raise ReleaseError("Check listing version and bundle ID against Xcode.")
    identity = dict(platform="IOS", version=version, bundleId=bundle)
    first, surname, email = table["App Review contact"].replace(",", "").split()
    review = dict(contactFirstName=first, contactLastName=surname, contactEmail=email,
                  demoAccountRequired=True, demoAccountName=table["Username"], demoAccountPassword=table["Password"])
    fields = {"Name": ("name", 30), "Subtitle": ("subtitle", 30), "Keywords": ("keywords", 100),
              "Description": ("description", 4000), "Promotional Text": ("promotionalText", 170)}
    locales = {}
    for locale in LOCALES:
        section = text.split("## " + locale + "\n", 1)[1].split("\n## ", 1)[0]
        blocks = dict(re.findall(r"^### (.+?)\n\n```text\n([\s\S]*?)\n```", section, re.M))
        privacy = "Privacy Policy URL" + (" (ru)" if locale == "ru-RU" else "")
        attrs = dict(privacyPolicyUrl=table[privacy], supportUrl=table["Support URL"])
        if not all(url.startswith("https://") for url in attrs.values()):
            raise ReleaseError(f"Check {locale} URLs.")
        for title, (key, limit) in fields.items():
            value = blocks[title].strip()
            if not value or len(value.encode() if key == "keywords" else value) > limit:
                raise ReleaseError(f"Check {locale} {title}.")
            attrs[key] = value
        locales[locale] = attrs
        if locale == config["reviewLocale"]:
            review["notes"] = blocks["App Review Notes"].strip()
    if not 0 < len(review.get("notes", "")) <= 4000 or not all(review.values()):
        raise ReleaseError("Check demo and review fields.")
    return config, identity, locales, table["Copyright"], review


def validate_png(path, size):
    data = path.read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n") or len(data) < 33:
        raise ReleaseError(f"Invalid PNG: {path}")
    if struct.unpack(">IIBB", data[16:26]) != (*size, 8, 2):
        raise ReleaseError(f"Expected {size} RGB8 without alpha: {path}")
    # Blank simulator launch screens still contain a status bar. For these
    # specific scenes reject PNGs smaller than the lightest loaded view.
    if len(data) < 120_000:
        raise ReleaseError(f"Possible blank simulator frame: {path}")
    offset = 8
    seen = set()
    while offset + 12 <= len(data):
        length, kind = struct.unpack_from(">I4s", data, offset)
        end = offset + 8 + length
        if end + 4 > len(data) or zlib.crc32(data[offset+4:end]) != struct.unpack_from(">I", data, end)[0]:
            raise ReleaseError(f"Broken PNG chunk: {path}")
        seen.add(kind)
        offset = end + 4
    if offset != len(data) or not {b"IHDR", b"IDAT", b"IEND"} <= seen or b"tRNS" in seen:
        raise ReleaseError(f"Incomplete or transparent image: {path}")


def screenshot_files(group, locale, root=STORE / "screenshots"):
    folder = root / group["folder"] / locale
    files = [folder / theme / f"{index:02}-{scene}.png"
             for theme in THEMES for index, scene in enumerate(SCENES, 1)]
    if set(folder.rglob("*.png")) != set(files) or len(files) > 10:
        raise ReleaseError(f"Expected both themes and all numbered scenes under {folder}.")
    for path in files:
        validate_png(path, group["size"])
    if len({zlib.crc32(path.read_bytes()) for path in files}) != len(files):
        raise ReleaseError(f"Duplicate screenshots in {folder}.")
    return files
