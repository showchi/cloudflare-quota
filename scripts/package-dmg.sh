#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

headless=0
if [[ "${CI:-}" == "true" || "${CI:-}" == "1" || "${HEADLESS:-}" == "1" || "${1:-}" == "--headless" ]]; then
  headless=1
fi

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  active_dev="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$active_dev" != *.app/Contents/Developer || ! -d "$active_dev" ]]; then
    best_dev=""
    best_ver=""
    for candidate in /Applications/Xcode*.app/Contents/Developer(N/); do
      plist="${candidate%/Contents/Developer}/Contents/Info.plist"
      ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null || echo 0)"
      if [[ -z "$best_dev" || "$(printf '%s\n%s\n' "$best_ver" "$ver" | sort -V | tail -1)" == "$ver" ]]; then
        best_dev="$candidate"
        best_ver="$ver"
      fi
    done
    if [[ -n "$best_dev" ]]; then
      export DEVELOPER_DIR="$best_dev"
    fi
  fi
fi

# Check image-generation dependencies before building or replacing existing artifacts.
if [[ "$headless" -eq 0 ]]; then
  if ! python3 -c 'from PIL import Image, ImageDraw, ImageFont' >/dev/null 2>&1; then
    echo "Missing Pillow. Install scripts/requirements.txt in a Python virtual environment before packaging." >&2
    exit 1
  fi
fi

swift build -c release

bin="$(swift build -c release --show-bin-path)/QuotaBar"
resource_bundle="$(swift build -c release --show-bin-path)/cloudflare-quota_QuotaBar.bundle"
stage="$root/dist/stage"
app="$stage/Cloudflare Quota.app"
rm -rf "$stage"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Cloudflare Quota"
chmod +x "$app/Contents/MacOS/Cloudflare Quota"
scripts/generate-info-plist.sh "$app/Contents/Info.plist"
cp "$root/assets/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
if [[ ! -d "$resource_bundle" ]]; then
  echo "Missing resource bundle: $resource_bundle" >&2
  exit 1
fi
cp -R "$resource_bundle" "$app/Contents/Resources/"

codesign --force --sign - "$app"

# The window shows the app on the left and Applications on the right.
ln -sfn /Applications "$stage/Applications"

rm -f "$root/dist/CloudflareQuota.dmg"

if [[ "$headless" -eq 1 ]]; then
  hdiutil create \
    -volname "Cloudflare Quota" \
    -srcfolder "$stage" \
    -fs HFS+ \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    "$root/dist/CloudflareQuota.dmg" >/dev/null
  rm -rf "$stage"
  echo "dist/CloudflareQuota.dmg"
  exit 0
fi

background="$root/assets/dmg-background.png"
python3 "$root/scripts/make-dmg-background.py"

mount="/Volumes/Cloudflare Quota"
if [[ -d "$mount" ]]; then
  hdiutil detach "$mount" >/dev/null || diskutil eject "$mount" >/dev/null
fi

rw="$root/dist/CloudflareQuota-rw.dmg"
rm -f "$rw"
hdiutil create \
  -volname "Cloudflare Quota" \
  -srcfolder "$stage" \
  -fs HFS+ \
  -format UDRW \
  -ov \
  "$rw" >/dev/null

device="$(hdiutil attach -readwrite -noverify -noautoopen "$rw" | awk 'END {print $1}')"
mkdir -p "$mount/.background"
cp "$background" "$mount/.background/background.png"
bless --folder "$mount" || true

osascript <<'APPLESCRIPT'
tell application "Finder"
  tell disk "Cloudflare Quota"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 880, 520}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set background picture of viewOptions to file ".background:background.png"
    set position of item "Cloudflare Quota.app" of container window to {160, 180}
    set position of item "Applications" of container window to {500, 180}
    update without registering applications
    delay 2
    close
  end tell
end tell
APPLESCRIPT

sync
hdiutil detach "$device" >/dev/null
hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -o "$root/dist/CloudflareQuota.dmg" >/dev/null
rm -f "$rw"
rm -rf "$stage"
echo "dist/CloudflareQuota.dmg"
