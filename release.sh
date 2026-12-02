#!/bin/zsh
# Compila Dicta y deja build/Dicta.zip listo para subir a una release de GitHub:
#   gh release create v2.1 build/Dicta.zip --title "Dicta 2.1"
# (el instalador descarga releases/latest/download/Dicta.zip)
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
ditto -c -k --norsrc --keepParent build/Dicta.app build/Dicta.zip
V=$(defaults read "$PWD/build/Dicta.app/Contents/Info" CFBundleShortVersionString)
echo ""
echo "Listo: build/Dicta.zip (versión $V, $(du -h build/Dicta.zip | cut -f1))"
echo "SHA-256: $(shasum -a 256 build/Dicta.zip | cut -d' ' -f1)"
echo "Súbelo con:  gh release create v$V build/Dicta.zip --title \"Dicta $V\""
