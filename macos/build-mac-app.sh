#!/bin/bash
# Build Assent.app and a disk image people can download.
# Requires uv (for a relocatable CPython) and Xcode command line tools.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="0.1.0"
BUILD="$ROOT/macos/.build"
APP="$BUILD/Assent.app"
DMG="$ROOT/downloads/Assent-${VERSION}-mac-apple-silicon.dmg"

if ! command -v uv >/dev/null 2>&1; then
  echo "uv is required to bundle Python. Install it from https://docs.astral.sh/uv/" >&2
  exit 1
fi
if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc is required. Install the Xcode command line tools." >&2
  exit 1
fi

echo "Installing CPython 3.12…"
uv python install 3.12 >/dev/null
PYTHON_BIN="$(uv python find 3.12)"
PYTHON_BIN="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$PYTHON_BIN")"
PREFIX="$(cd "$(dirname "$PYTHON_BIN")/.." && pwd)"

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD/AppIcon.iconset" "$ROOT/downloads"

echo "Compiling Assent…"
swiftc -swift-version 5 -O -target arm64-apple-macos13.0 -parse-as-library \
  -framework AppKit -framework WebKit \
  -o "$APP/Contents/MacOS/Assent" \
  "$ROOT/macos/AssentMain.swift"

swiftc -swift-version 5 -O -framework AppKit \
  -o "$BUILD/render-icon" \
  "$ROOT/macos/render_icon.swift"
"$BUILD/render-icon" "$BUILD/icon-1024.png"

render_size() {
  sips -z "$1" "$1" "$BUILD/icon-1024.png" --out "$BUILD/AppIcon.iconset/$2" >/dev/null
}
render_size 16 icon_16x16.png
render_size 32 icon_16x16@2x.png
render_size 32 icon_32x32.png
render_size 64 icon_32x32@2x.png
render_size 128 icon_128x128.png
render_size 256 icon_128x128@2x.png
render_size 256 icon_256x256.png
render_size 512 icon_256x256@2x.png
render_size 512 icon_512x512.png
render_size 1024 icon_512x512@2x.png
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/macos/Info.plist" "$APP/Contents/Info.plist"

echo "Bundling Python…"
mkdir -p "$APP/Contents/Resources/python"
cp -a "$PREFIX/." "$APP/Contents/Resources/python/"
# Drop pieces the control plane never imports. Keep the interpreter layout intact.
rm -rf \
  "$APP/Contents/Resources/python/include" \
  "$APP/Contents/Resources/python/share" \
  "$APP/Contents/Resources/python/lib/itcl4.3.9" \
  "$APP/Contents/Resources/python/lib/tcl9" \
  "$APP/Contents/Resources/python/lib/tcl9.0" \
  "$APP/Contents/Resources/python/lib/thread3.0.7" \
  "$APP/Contents/Resources/python/lib/tk9.0" \
  "$APP/Contents/Resources/python/lib/pkgconfig" \
  "$APP/Contents/Resources/python/lib/libtcl9.0.dylib" \
  "$APP/Contents/Resources/python/lib/libtcl9tk9.0.dylib" \
  "$APP/Contents/Resources/python/lib/libpython3.12.tbd.in" \
  "$APP/Contents/Resources/python/lib/python3.12/site-packages" \
  "$APP/Contents/Resources/python/lib/python3.12/ensurepip" \
  "$APP/Contents/Resources/python/lib/python3.12/idlelib" \
  "$APP/Contents/Resources/python/lib/python3.12/lib2to3" \
  "$APP/Contents/Resources/python/lib/python3.12/tkinter" \
  "$APP/Contents/Resources/python/lib/python3.12/turtledemo" \
  "$APP/Contents/Resources/python/lib/python3.12/pydoc_data" \
  "$APP/Contents/Resources/python/lib/python3.12/config-3.12-darwin"
find "$APP/Contents/Resources/python" -type d -name '__pycache__' -prune -exec rm -rf {} +
find "$APP/Contents/Resources/python/bin" -mindepth 1 -maxdepth 1 ! -name 'python3.12' -exec rm -rf {} +
ln -s python3.12 "$APP/Contents/Resources/python/bin/python3"
ln -s python3.12 "$APP/Contents/Resources/python/bin/python"
# Ship the interpreter under the app's own name. A bare "python" helper makes
# macOS tell people that python wants to run in the background.
cp "$APP/Contents/Resources/python/bin/python3.12" "$APP/Contents/MacOS/AssentServer"

echo "Bundling the control plane…"
mkdir -p "$APP/Contents/Resources/runtime"
cp -R "$ROOT/assent" "$APP/Contents/Resources/runtime/assent"
find "$APP/Contents/Resources/runtime" -type d -name '__pycache__' -prune -exec rm -rf {} +
find "$APP/Contents/Resources/runtime" -name '*.pyc' -delete

PYTHONPATH="$APP/Contents/Resources/runtime" \
  "$APP/Contents/Resources/python/bin/python3" -c 'from assent.app import demo_app; from assent.dashboard import render_mission; html = render_mission(demo_app(), actor="you", profile="cloud"); assert "Threads" in html and "Approvals" in html; print("runtime ok")'

echo "Signing…"
find "$APP" -type f -print0 | while IFS= read -r -d '' file; do
  if file -b "$file" | grep -q 'Mach-O'; then
    codesign --force --sign - --timestamp=none "$file"
  fi
done
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "Packing the disk image…"
STAGE="$BUILD/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Assent.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Assent" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
HASH="$(shasum -a 256 "$DMG" | awk '{print $1}')"
printf '%s  %s\n' "$HASH" "Assent-${VERSION}-mac-apple-silicon.dmg" > "$ROOT/downloads/SHA256SUMS"

echo "Built $DMG"
ls -lh "$DMG" "$APP/Contents/MacOS/Assent"
