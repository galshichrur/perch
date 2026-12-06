#!/usr/bin/env bash
# Builds Perch.app, a compiled Mac app that needs nothing from this folder to run.
#
#   ./build.sh            build dist/Perch.app and dist/Perch.zip
#   ./build.sh install    also put it in ~/Applications and start it
#
# Needs the Xcode Command Line Tools (xcode-select --install). No Xcode.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-2.2.3}"
APP="dist/Perch.app"

# One binary for Apple silicon and Intel. If this Mac cannot build both, build for this Mac only.
if swift build -c release --arch arm64 --arch x86_64 2>&1 | grep -q "Build complete"; then
  BIN=".build/out/Products/Release/Perch"
else
  # A failed build must stop here: an older binary from an earlier build would still be on disk.
  swift build -c release 2>&1 | tee /tmp/perch-build.log | grep -E "error|Build complete" || true
  grep -q "Build complete" /tmp/perch-build.log || { echo "Build failed" >&2; exit 1; }
  BIN="$(swift build -c release --show-bin-path)/Perch"
fi
[[ -x "$BIN" ]] || { echo "Build failed" >&2; exit 1; }

rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Perch"
cp AppIcon.icns "$APP/Contents/Resources/"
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
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>Web links</string>
    <key>CFBundleURLSchemes</key><array><string>https</string><string>http</string></array>
    <key>CFBundleTypeRole</key><string>Viewer</string>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Web page</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.html</string><string>public.xhtml</string></array>
  </dict></array>
  <!-- macOS asks before an app reads these folders. Without a reason here, it asks with no explanation at all. -->
  <key>NSDesktopFolderUsageDescription</key><string>Your projects are in your Desktop folder. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Your projects are in your Documents folder. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Your projects are in your Downloads folder. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Your projects are in a removable disk. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Your projects are in a network disk. Perch reads their git branch and runs their dev servers there. It touches nothing else.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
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
ditto -c -k --keepParent "$APP" dist/Perch.zip
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Perch"))"

if [[ "${1:-}" == "install" ]]; then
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
  echo "Installed and started ~/Applications/Perch.app"
fi
