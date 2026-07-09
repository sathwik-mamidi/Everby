#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Always ship a fresh build.
scripts/build_app_bundle.sh

APP_DIR="$ROOT_DIR/.build/Everby.app"
DMG_PATH="${1:-$HOME/Desktop/Everby.dmg}"

STAGING="$(mktemp -d)/Everby"
mkdir -p "$STAGING"
ditto "$APP_DIR" "$STAGING/Everby.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create -volname "Everby" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH"
rm -rf "$(dirname "$STAGING")"

echo "Created $DMG_PATH"
