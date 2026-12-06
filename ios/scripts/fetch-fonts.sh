#!/bin/sh
# Downloads the web app's UI fonts (Bitter for titles, Geist Mono for
# metadata) into the app bundle. Optional: without them the app uses the iOS
# serif (New York) and SF Mono. Both fonts are SIL Open Font License.
set -eu
cd "$(dirname "$0")/../Elephant/Resources/Fonts"
base=https://github.com/google/fonts/raw/main/ofl
curl -fsSL -o Bitter.ttf "$base/bitter/Bitter%5Bwght%5D.ttf"
curl -fsSL -o GeistMono.ttf "$base/geistmono/GeistMono%5Bwght%5D.ttf"
echo "Fonts saved to $(pwd). Run xcodegen again so Xcode picks them up."
