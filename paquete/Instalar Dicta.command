#!/bin/zsh
# Instalador de Dicta: dictado por voz con la tecla Fn, gratis y 100 % en tu Mac.
set -e
cd "$(dirname "$0")"
echo "🎙️  Instalando Dicta…"

# 1) Homebrew
if ! command -v brew >/dev/null; then
  [ -x /opt/homebrew/bin/brew ] && eval "$(/opt/homebrew/bin/brew shellenv)"
  [ -x /usr/local/bin/brew ] && eval "$(/usr/local/bin/brew shellenv)"
fi
if ! command -v brew >/dev/null; then
  echo "→ Instalando Homebrew (te pedirá la contraseña del Mac)…"
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  [ -x /opt/homebrew/bin/brew ] && eval "$(/opt/homebrew/bin/brew shellenv)" || eval "$(/usr/local/bin/brew shellenv)"
fi

# 2) Motor de transcripción
command -v whisper-server >/dev/null || { echo "→ Instalando el motor de voz (whisper-cpp)…"; brew install whisper-cpp; }
command -v whisper-server >/dev/null || { echo "❌ No se pudo instalar whisper-cpp"; exit 1; }

# 3) Modelo de voz (≈570 MB, solo la primera vez)
M=~/.cache/whisper/ggml-large-v3-turbo-q5_0.bin
if [ ! -s "$M" ]; then
  echo "→ Descargando el modelo de voz (≈570 MB)…"
  mkdir -p ~/.cache/whisper
  curl -L --fail --progress-bar -o "$M.part" https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
  mv "$M.part" "$M"
fi

# 4) La app
pkill -x Dicta 2>/dev/null || true
mkdir -p ~/Applications
rm -rf ~/Applications/Dicta.app
cp -R Dicta.app ~/Applications/
xattr -dr com.apple.quarantine ~/Applications/Dicta.app 2>/dev/null || true

# 5) Que la tecla Fn no abra los emojis
defaults write com.apple.HIToolbox AppleFnUsageType -int 0

open ~/Applications/Dicta.app
echo ""
echo "✅ Listo. En la ventana de Dicta da los permisos de Accesibilidad y Micrófono."
echo "   Luego mantén Fn, habla y suelta. Ya puedes cerrar esta ventana."
