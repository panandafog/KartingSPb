"""Generate local configs for temporary FramePilot simulators."""
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
output = root / "Build/FramePilot"
output.mkdir(parents=True, exist_ok=True)
config = json.loads(subprocess.check_output([sys.argv[1], "inspect", str(root / "Karting.xcodeproj"), "Karting"]))
inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "-j"]))
versions = [r for r in inventory["runtimes"] if r["isAvailable"] and ".iOS-" in r["identifier"]
            and r["version"] == os.getenv("FRAMEPILOT_IOS", r["version"])]
models = [("iPhone", "iPhone 17 Pro Max"), ("iPad", "iPad Pro 13-inch (M5)")]
versions = [r for r in versions if all(any(d["name"] == model for d in r["supportedDeviceTypes"])
                                      for _, model in models)]
if not versions:
    sys.exit("Install an iOS simulator runtime or check FRAMEPILOT_IOS.")
runtime = max(versions, key=lambda r: tuple(map(int, r["version"].split("."))))
devices = []
for family, model in models:
    matches = [d for d in runtime["supportedDeviceTypes"] if d["name"] == model]
    if not matches:
        sys.exit(f"{model} unavailable on iOS {runtime['version']}")
    device = matches[0]["identifier"]
    devices.append(dict(id=device, deviceType=device, name=model, family=family, runtime=runtime["identifier"]))
config.update(devices=devices, languages=["en-US", "ru-RU"], scenes=["live", "race", "profile", "rankings"],
              mode="scenes", sceneArgumentPrefix="--screenshot-scene=", settlingSeconds=10)
for theme in ("light", "dark"):
    config.update(appearance=theme, outputPath=str(output / "Runs" / theme))
    (output / f"{theme}.json").write_text(json.dumps(config, indent=2))
print(f"Prepared light and dark scenes for iOS {runtime['version']}")
