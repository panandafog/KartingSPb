"""Promote two complete, explicitly selected FramePilot runs after visual review."""
import json
from pathlib import Path
import shutil
import sys
import tempfile

from .metadata import ROOT, STORE, THEMES, SCENES, LOCALES, SIZES, ReleaseError, listing, screenshot_files, validate_png


def collect(run, theme, destination):
    manifest = json.loads((run / "run.json").read_text())
    config = manifest["configuration"]
    if (manifest.get("errors") or manifest.get("cancelled") or not manifest.get("finishedAt")
            or config["appearance"] != theme or config["scheme"] != "Karting"
            or Path(config["projectPath"]).resolve() != ROOT / "Karting.xcodeproj"):
        raise ReleaseError(f"Check project, appearance and completion of {run}")
    for item in manifest["artifacts"]:
        source = Path(item["filePath"]).resolve()
        name, locale = item["name"], item["language"]
        device = item["device"].split()[0]
        if (not source.is_relative_to(run) or item.get("validation") or name not in SCENES
                or locale not in LOCALES or device not in SIZES or source.name.startswith("raw-")):
            raise ReleaseError(f"Unexpected FramePilot output {source}")
        target = destination / device / locale / theme / f"{SCENES.index(name)+1:02}-{name}.png"
        if target.exists():
            raise ReleaseError(f"Duplicate scene {source}")
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)


def replace_one(run):
    with tempfile.TemporaryDirectory() as temp:
        stage = Path(temp)
        path = Path(run).resolve()
        theme = json.loads((path / "run.json").read_text())["configuration"]["appearance"]
        if theme not in THEMES:
            raise ReleaseError("Expected light or dark appearance.")
        collect(path, theme, stage)
        files = list(stage.rglob("*.png"))
        if len(files) != 1:
            raise ReleaseError("Expected a single-scene retry.")
        file = files[0]
        relative = file.relative_to(stage)
        validate_png(file, SIZES[relative.parts[0]][1])
        target = STORE / "screenshots" / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, target)


def promote(light, dark):
    with tempfile.TemporaryDirectory() as temp:
        stage = Path(temp)
        for theme, run in zip(THEMES, (light, dark)):
            collect(Path(run).resolve(), theme, stage)
        for group in listing()[0]["screenshotGroups"]:
            for locale in LOCALES:
                screenshot_files(group, locale, stage)
        shutil.copytree(stage, STORE / "screenshots", dirs_exist_ok=True)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--retry":
        replace_one(sys.argv[2])
        sys.exit(0)
    if len(sys.argv) != 3:
        sys.exit("Pass the light and dark FramePilot run directories.")
    promote(*sys.argv[1:])
