#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
root=$PWD/Build/FramePilot
cli=${FRAMEPILOT_CLI:-"$root/Tool/debug/framepilot"}
case "${1:-prepare}" in
  prepare)
    if [ -z "${FRAMEPILOT_CLI:-}" ]; then
      swift build --package-path "${FRAMEPILOT_ROOT:-../FramePilot}" --scratch-path "$root/Tool" --product framepilot
    fi
    python3 Scripts/prepare-framepilot.py "$cli" ;;
  retry)
    shift
    python3 -m Scripts.release.retry_scene "$@"
    exec "$cli" capture "$root/retry.json" ;;
  capture)
    case "${2:-}" in
      light|dark) exec "$cli" capture "$root/$2.json" ;;
      *) echo "Choose light or dark" >&2; exit 2 ;;
    esac ;;
  *) echo "Usage: sh Scripts/framepilot.sh prepare | capture light|dark | retry THEME DEVICE LOCALE SCENE" >&2; exit 2 ;;
esac
