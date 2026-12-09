#!/usr/bin/env bash
# Builds Perch.app, a compiled Mac app that needs nothing from this folder to run.
#
#   ./build.sh              fast incremental single-arch release build -> dist/Perch.app
#   ./build.sh --universal  universal (arm64 + x86_64) build + dist/Perch.zip
#   ./build.sh install      also put it in ~/Applications and start it
#   ./build.sh dev          the development loop: build, install and start a build marked "-dev" that never
#                           updates itself. Same app id, so settings, sign-ins and permissions stay as they are.
#
# Needs the Xcode Command Line Tools (xcode-select --install). No Xcode.
set -euo pipefail
# One build at a time. Several agents build this folder at once; two compilers writing the same incremental
# objects link a Perch made of two versions of the code, which crashes on launch with random bad memory.
if [[ -z "${PERCH_BUILD_LOCKED:-}" ]]; then
  mkdir -p "$(dirname "$0")/.build"
  export PERCH_BUILD_LOCKED=1
  exec /usr/bin/lockf -k "$(dirname "$0")/.build/perch-build.lock" "$0" "$@"
fi
cd "$(dirname "$0")"
VERSION="${VERSION:-2.4.3}"
APP="dist/Perch.app"

UNIVERSAL=0
INSTALL=0
DEV=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    install) INSTALL=1 ;;
    dev) INSTALL=1; DEV=1 ;;
  esac
done

if [[ "$UNIVERSAL" -eq 1 ]]; then
  BIN_ARM="$("./scripts/fast_build.sh" --release --arch arm64 | tail -n 1)"
  BIN_X86="$("./scripts/fast_build.sh" --release --arch x86_64 | tail -n 1)"
  mkdir -p .build/fast-universal
  BIN=".build/fast-universal/Perch"
  lipo -create "$BIN_ARM" "$BIN_X86" -output "$BIN"
else
  BIN="$("./scripts/fast_build.sh" --release | tail -n 1)"
fi
[[ -x "$BIN" ]] || { echo "Build failed" >&2; exit 1; }
DEV_KEY=""
if [[ "$DEV" -eq 1 ]]; then
  VERSION="$VERSION-dev"
  # Read by Updater: a development build must not be swapped for the published one behind your back.
  DEV_KEY="<key>PerchDev</key><true/>"
fi

rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Perch"
cp AppIcon.icns "$APP/Contents/Resources/"
# The type of the Slack mission cards (SIL Open Font License, see Resources/Fonts/OFL.txt).
cp -R Resources/Fonts "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Perch</string>
  <key>CFBundleDisplayName</key><string>Perch</string>
  <key>CFBundleIdentifier</key><string>dev.perch.Perch</string>
  <key>CFBundleExecutable</key><string>Perch</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSUIElement</key><true/>
  <!-- macOS asks before an app reads these folders. Without a reason here, it asks with no explanation at all. -->
  <key>NSDesktopFolderUsageDescription</key><string>Your projects are in your Desktop folder. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Your projects are in your Documents folder. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Your projects are in your Downloads folder. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Your projects are in a removable disk. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Your projects are in a network disk. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  $DEV_KEY
</dict></plist>
PLIST

# macOS ties permissions (Accessibility, folders) to the signature. A fixed local certificate keeps them
# across rebuilds: put KEYCHAIN, KEYCHAIN_PASSWORD and IDENTITY in signing/config. Without it the app is
# signed ad hoc, which works but asks for the permissions again after each rebuild.
if [[ -f signing/config ]]; then
  source signing/config
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  codesign --force --keychain "$KEYCHAIN" -s "$IDENTITY" "$APP"
else
  codesign --force -s - "$APP"
fi
if [[ "$UNIVERSAL" -eq 1 ]]; then
  ditto -c -k --keepParent "$APP" dist/Perch.zip
fi
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Perch"))"

if [[ "$INSTALL" -eq 1 ]]; then
  LABEL="dev.perch.Perch"
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  pkill -x Perch 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Perch.app"
  cp -R "$APP" "$HOME/Applications/Perch.app"
  # Started by its login agent when there is one, so it also comes back after a crash.
  if [[ -f "$HOME/Library/LaunchAgents/$LABEL.plist" ]]; then
    launchctl bootstrap "gui/$UID" "$HOME/Library/LaunchAgents/$LABEL.plist"
  else
    open "$HOME/Applications/Perch.app"
  fi
  echo "Installed and started ~/Applications/Perch.app ($VERSION)"
fi
