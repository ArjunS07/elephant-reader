#!/bin/sh
# Builds the Mac app in Release, puts it in /Applications and relaunches it.
#
#   apple/scripts/install-mac.sh
#
# The build goes under build.noindex, which Spotlight skips, and is removed
# afterwards, so Spotlight and launchers like Alfred find only the copy in
# /Applications.
set -eu
cd "$(dirname "$0")/.."

derived=build.noindex/DerivedData
xcodegen --quiet
xcodebuild -project Elephant.xcodeproj -scheme 'Elephant Mac' -configuration Release \
  -derivedDataPath "$derived" -quiet build

built="$derived/Build/Products/Release/elephant.app"
installed=/Applications/Elephant.app

# Quit the running copy and wait for it to exit, or open just brings the
# quitting one forward and the new copy never starts.
osascript -e 'quit app id "'"$(defaults read "$PWD/$built/Contents/Info" CFBundleIdentifier)"'"' 2>/dev/null || true
while pgrep -qf "$installed/Contents/MacOS/"; do sleep 0.2; done
rm -rf "$installed"
ditto "$built" "$installed"
rm -rf build.noindex
open "$installed"
echo "Installed $installed"
