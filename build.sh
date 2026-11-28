#!/bin/sh
# Builds MiPrinter.app into build/. Needs Xcode or its command-line tools.
#   ./build.sh            build the app
#   ./build.sh install    also copy it to /Applications
set -eu
cd "$(dirname "$0")"

swift build -c release
bin="$(swift build -c release --show-bin-path)/MiPrinter"

app=build/MiPrinter.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/MiPrinter"
cp Resources/Info.plist "$app/Contents/Info.plist"

if [ ! -f build/AppIcon.icns ] || [ scripts/make-icon.swift -nt build/AppIcon.icns ]; then
  rm -rf build/AppIcon.iconset
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

# ad-hoc signature: enough to run on this Mac
codesign --force --sign - "$app"
echo "Built $app"

if [ "${1:-}" = "install" ]; then
  rm -rf /Applications/MiPrinter.app
  cp -R "$app" /Applications/
  echo "Installed /Applications/MiPrinter.app"
fi
