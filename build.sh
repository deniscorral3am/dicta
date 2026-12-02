#!/bin/zsh
# Compila Dicta.app (Apple Silicon + Intel) y lo instala en ~/Applications
set -e
cd "$(dirname "$0")"
APP=build/Dicta.app
rm -rf build && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
FW=(-framework Cocoa -framework AVFoundation -framework SwiftUI -framework CoreAudio -framework AudioToolbox)
for A in arm64 x86_64; do
  swiftc -O -target $A-apple-macos13 -o build/Dicta-$A src/*.swift $FW &
done; wait
lipo -create build/Dicta-arm64 build/Dicta-x86_64 -output $APP/Contents/MacOS/Dicta
cp Info.plist $APP/Contents/Info.plist
if [ ! -f build-cache/Dicta.icns ]; then
  mkdir -p build-cache && swift tools/icon.swift build-cache/Dicta.iconset && iconutil -c icns build-cache/Dicta.iconset -o build-cache/Dicta.icns
fi
cp build-cache/Dicta.icns $APP/Contents/Resources/Dicta.icns
if security find-certificate -c "Dicta Local Signing" >/dev/null 2>&1; then ID="Dicta Local Signing"; else ID="-"; fi
codesign --force --deep --sign "$ID" --identifier com.nix.dicta $APP
mkdir -p ~/Applications
pkill -x Dicta 2>/dev/null || true; sleep 0.5
rm -rf ~/Applications/Dicta.app && cp -R $APP ~/Applications/
echo "Instalado en ~/Applications/Dicta.app"
