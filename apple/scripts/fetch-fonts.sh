#!/bin/sh
# Refreshes the bundled UI fonts (Bitter for titles, Geist Mono for
# metadata) from google/fonts. They are committed and registered at launch
# by iOS/Shared/Fonts.swift and the Mac app's Theme.swift; both are SIL Open Font License (see the *-OFL.txt
# files beside them).
set -eu
cd "$(dirname "$0")/../Shared/Fonts"
base=https://github.com/google/fonts/raw/main/ofl
curl -fsSL -o Bitter.ttf "$base/bitter/Bitter%5Bwght%5D.ttf"
curl -fsSL -o GeistMono.ttf "$base/geistmono/GeistMono%5Bwght%5D.ttf"
echo "Fonts saved to $(pwd). Run xcodegen again so Xcode picks them up."
