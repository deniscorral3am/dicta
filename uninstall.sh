#!/bin/zsh
# Desinstala Dicta.
#
#   curl -fsSL https://raw.githubusercontent.com/deniscorral3am/dicta/main/uninstall.sh | zsh
#
# Funciona con zsh y con bash. Pregunta antes de borrar tus datos y el modelo.
# Variables opcionales:
#   DICTA_DRY_RUN=1   enseña lo que haría sin tocar nada
#   DICTA_PURGE=1     borra también datos y modelo sin preguntar

BUNDLE_ID="com.nix.dicta"
PORT=8178

if [ -t 1 ]; then
  C_B=$(printf '\033[1m'); C_G=$(printf '\033[32m'); C_Y=$(printf '\033[33m'); C_0=$(printf '\033[0m')
else
  C_B=""; C_G=""; C_Y=""; C_0=""
fi
ok()    { printf '  %s✓%s %s\n' "$C_G" "$C_0" "$1"; }
aviso() { printf '  %s!%s %s\n' "$C_Y" "$C_0" "$1"; }
# ¿Hay un teclado al que preguntar? (con «curl | zsh» la entrada es el script)
hay_teclado() { ( : < /dev/tty ) 2>/dev/null; }
seco()  { [ "${DICTA_DRY_RUN:-0}" = "1" ]; }
hacer() {
  if seco; then printf '  [prueba] %s\n' "$*"; return 0; fi
  "$@"
}

# Pregunta sí/no leyendo del teclado (con «curl | zsh» la entrada es el script).
preguntar() {
  local r=""
  if [ "${DICTA_PURGE:-0}" = "1" ]; then return 0; fi
  hay_teclado || return 1
  printf '  %s [s/N] ' "$1"
  read -r r < /dev/tty 2>/dev/null || return 1
  case "$r" in s|S|si|SI|sí|Sí|y|Y) return 0 ;; *) return 1 ;; esac
}

main() {
  printf '%sDesinstalando Dicta%s\n\n' "$C_B" "$C_0"
  seco && aviso "MODO DE PRUEBA: no se borra nada."

  # 1) Arranque automático y app abierta
  local uid plist
  uid=$(id -u)
  plist="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
  launchctl print "gui/$uid/$BUNDLE_ID" >/dev/null 2>&1 && hacer launchctl bootout "gui/$uid/$BUNDLE_ID"
  if [ -f "$plist" ]; then hacer rm -f "$plist"; fi
  ok "Arranque automático quitado"
  if pgrep -x Dicta >/dev/null 2>&1; then
    hacer pkill -x Dicta
    seco || sleep 1
    seco || pkill -9 -x Dicta 2>/dev/null
  fi
  # El motor de voz que arranca Dicta (solo el suyo, en el puerto $PORT)
  if pgrep -f "whisper-server.*--port $PORT" >/dev/null 2>&1; then
    hacer pkill -f "whisper-server.*--port $PORT"
  fi
  ok "Dicta y su motor de voz cerrados"

  # 2) La app
  local d borrada=0
  for d in "$HOME/Applications/Dicta.app" "/Applications/Dicta.app"; do
    if [ -d "$d" ]; then
      if hacer rm -rf "$d"; then ok "Borrada $d"; borrada=1
      else aviso "No pude borrar $d (bórrala desde el Finder)"; fi
    fi
  done
  [ "$borrada" = "1" ] || ok "La app ya no estaba instalada"

  # 3) Permisos
  if seco; then
    hacer tccutil reset Accessibility "$BUNDLE_ID"
    hacer tccutil reset Microphone "$BUNDLE_ID"
  else
    tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1
    tccutil reset Microphone "$BUNDLE_ID" >/dev/null 2>&1
  fi
  ok "Permisos de Accesibilidad y Micrófono retirados"

  # 4) Datos (diccionario, reemplazos, historial) y ajustes
  local datos="$HOME/Library/Application Support/Dicta"
  if [ -d "$datos" ] || defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
    if preguntar "¿Borrar también tu diccionario, reemplazos, historial y ajustes?"; then
      hacer rm -rf "$datos"
      hacer defaults delete "$BUNDLE_ID" >/dev/null 2>&1
      ok "Datos y ajustes borrados"
    else
      ok "Datos conservados en $datos"
    fi
  fi

  # 5) Modelos de voz de Dicta
  local m hay=0
  for m in ggml-large-v3-turbo-q5_0.bin ggml-large-v3-turbo-q8_0.bin ggml-small.bin; do
    [ -f "$HOME/.cache/whisper/$m" ] && hay=1
  done
  if [ "$hay" = "1" ]; then
    if preguntar "¿Borrar los modelos de voz de ~/.cache/whisper (≈0,5-1,5 GB)? Otros programas de Whisper podrían usarlos."; then
      for m in ggml-large-v3-turbo-q5_0.bin ggml-large-v3-turbo-q8_0.bin ggml-small.bin; do
        [ -f "$HOME/.cache/whisper/$m" ] && hacer rm -f "$HOME/.cache/whisper/$m"
        [ -f "$HOME/.cache/whisper/$m.part" ] && hacer rm -f "$HOME/.cache/whisper/$m.part"
      done
      ok "Modelos borrados"
    else
      ok "Modelos conservados en ~/.cache/whisper"
    fi
  fi

  printf '\n%s%s✓ Dicta desinstalada.%s\n\n' "$C_B" "$C_G" "$C_0"
  printf 'Si aún ves a Dicta en Ajustes del Sistema → Privacidad y seguridad → Accesibilidad\n'
  printf 'o Micrófono, selecciónala y quítala con «−».\n\n'
  printf 'No se ha tocado:\n'
  printf '  · el motor de voz:  brew uninstall whisper-cpp\n'
  printf '  · la tecla Fn:      defaults write com.apple.HIToolbox AppleFnUsageType -int 2  (vuelve a abrir los emojis)\n'
}

main "$@"
