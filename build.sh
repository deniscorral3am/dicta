#!/bin/zsh
# Compila Dicta.app universal (Apple Silicon + Intel) en build/Dicta.app.
#   ./build.sh            solo compila (no instala ni cierra nada)
#   ./build.sh --install  además cierra Dicta y la instala en ~/Applications
# Firma con el certificado «Dicta Local Signing» si existe (los permisos de macOS
# sobreviven a las actualizaciones); si no, firma ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=0
for a in "$@"; do
  case "$a" in
    --install) INSTALL=1 ;;
    -h|--help) sed -n 2,6p "$0"; exit 0 ;;
    *) echo "Opción desconocida: $a" >&2; exit 2 ;;
  esac
done

APP=build/Dicta.app
rm -rf build && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
FW=(-framework Cocoa -framework AVFoundation -framework SwiftUI -framework CoreAudio -framework AudioToolbox)

pids=()
for A in arm64 x86_64; do
  swiftc -O -target $A-apple-macos13 -o build/Dicta-$A src/*.swift "${FW[@]}" &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || { echo "Error al compilar" >&2; exit 1; }; done

lipo -create build/Dicta-arm64 build/Dicta-x86_64 -output $APP/Contents/MacOS/Dicta
rm -f build/Dicta-arm64 build/Dicta-x86_64
cp Info.plist $APP/Contents/Info.plist
plutil -lint -s $APP/Contents/Info.plist

if [ ! -f build-cache/Dicta.icns ]; then
  mkdir -p build-cache
  swift tools/icon.swift build-cache/Dicta.iconset
  iconutil -c icns build-cache/Dicta.iconset -o build-cache/Dicta.icns
fi
cp build-cache/Dicta.icns $APP/Contents/Resources/Dicta.icns

if security find-certificate -c "Dicta Local Signing" >/dev/null 2>&1; then ID="Dicta Local Signing"; else ID="-"; fi
codesign --force --deep --sign "$ID" --identifier com.nix.dicta $APP
echo "Compilado: $APP ($(lipo -archs $APP/Contents/MacOS/Dicta)) · firma: $([ "$ID" = "-" ] && echo ad-hoc || echo "$ID")"

if [ $INSTALL = 1 ]; then
  mkdir -p ~/Applications
  pkill -x Dicta 2>/dev/null || true; sleep 0.5
  rm -rf ~/Applications/Dicta.app && cp -R $APP ~/Applications/
  echo "Instalado en ~/Applications/Dicta.app"
fi
