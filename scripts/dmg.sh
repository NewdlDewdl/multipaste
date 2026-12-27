#!/usr/bin/env bash
# Build a drag-to-install .dmg for end users. Output: dist/Multipaste.dmg
#
# Resulting DMG has:
#   - Multipaste.app
#   - Applications symlink (so the user drags from one to the other)
#   - A custom volume name "Multipaste"
#
# The DMG is ad-hoc signed via the bundled binary; no extra steps needed.
# We compress with UDZO (the standard "ZIP-ish" DMG format every Mac can mount).
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)"
VOLNAME="Multipaste"
DMG_OUT="dist/Multipaste-${VERSION}.dmg"

echo "==> building app"
bash scripts/build.sh

STAGE="dist/dmg-stage"
rm -rf "$STAGE" "$DMG_OUT"
mkdir -p "$STAGE"

cp -R dist/Multipaste.app "$STAGE/Multipaste.app"
ln -s /Applications "$STAGE/Applications"

# Add a top-level README inside the DMG that the user sees when mounted.
#
# IMPORTANT: this README MUST say how to get past Gatekeeper, NOT just
# "double-click". Multipaste is ad-hoc signed (no Apple Developer ID), so
# macOS refuses the first launch. Since macOS 15 the only way in is System
# Settings, Privacy & Security, "Open Anyway"; Control-click, Open works
# on macOS 13 and 14 only (https://developer.apple.com/news/?id=saqachfa).
# Tests in BuildScriptTests hold both, in that order.
cat > "$STAGE/READ ME FIRST.txt" <<EOF
Multipaste: Win+V for macOS

To install:

  1. Drag Multipaste onto the Applications folder shortcut on the
     right.

  2. Open your Applications folder (Finder → Go → Applications).

  3. Open Multipaste. macOS stops it the first time, because it isn't
     signed with a paid Apple certificate. Click "Done" (not "Move to
     Trash"), then open
     System Settings → Privacy & Security → scroll down to Security
     → click "Open Anyway" next to "Multipaste was blocked..." and
     confirm. The button stays for about an hour after that try.

     On macOS 13 or 14 there is a shorter way: right-click (or
     Control-click) Multipaste, choose Open, then Open again.

     You only do this once.

  4. Multipaste shows a Welcome window. Click "Enable" under
     "Start at login", click "Open System Settings" under
     "Accessibility" and flip the Multipaste toggle ON (authenticate
     with Touch ID), then click "Get Started".

To use:
  - Press ⌘⇧V anywhere to open the clipboard picker.
  - The status-bar icon (📋) has Preferences, snippets, and Quit.

Installed via Homebrew? (\`brew install --cask NewdlDewdl/multipaste/multipaste\`)
Then start at step 3.

Multipaste is source-available under PolyForm Strict 1.0.0
(noncommercial use only; commercial licensing on request).
Source code, full docs, and bug reports:
https://github.com/NewdlDewdl/multipaste
EOF

echo "==> creating $DMG_OUT"
hdiutil create \
    -volname "$VOLNAME" \
    -srcfolder "$STAGE" \
    -ov \
    -format UDZO \
    -fs HFS+ \
    "$DMG_OUT" >/dev/null

rm -rf "$STAGE"

# Verify the resulting DMG mounts and that the embedded app codesign is intact.
hdiutil verify "$DMG_OUT" >/dev/null

SIZE="$(du -h "$DMG_OUT" | awk '{print $1}')"
SHA="$(shasum -a 256 "$DMG_OUT" | awk '{print $1}')"
echo ""
echo "✓ $DMG_OUT ($SIZE)"
echo "  sha256: $SHA"
echo ""
echo "  → Update Homebrew cask formula with this sha256."
