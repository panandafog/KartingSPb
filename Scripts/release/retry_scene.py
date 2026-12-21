"""Generate a single-scene retry without modifying the prepared configs."""
import json
import sys

from .metadata import ROOT, THEMES, SIZES, LOCALES, SCENES

if len(sys.argv) != 5:
    sys.exit("Usage: retry light|dark iPhone|iPad en-US|ru-RU live|race|profile|rankings")
theme, device, locale, scene = sys.argv[1:]
if theme not in THEMES or device not in SIZES or locale not in LOCALES or scene not in SCENES:
    sys.exit("Unknown theme, device, locale or scene.")
folder = ROOT / "Build/FramePilot"
config = json.loads((folder / f"{theme}.json").read_text())
config.update(scenes=[scene], languages=[locale], settlingSeconds=25,
              devices=[d for d in config["devices"] if d["family"] == device],
              outputPath=str(folder / "Runs/retry"))
if len(config["devices"]) != 1:
    sys.exit("Run prepare first.")
(folder / "retry.json").write_text(json.dumps(config, indent=2))
