#!/bin/zsh
# Instalador de Dicta: dictado por voz con la tecla Fn, gratis y 100 % en tu Mac.
#
#   curl -fsSL https://raw.githubusercontent.com/deniscorral3am/dicta/main/install.sh | zsh
#
# Funciona con zsh y con bash. Ejecutarlo otra vez = actualizar Dicta.
# Variables opcionales:
#   DICTA_DRY_RUN=1    enseña lo que haría sin tocar nada
#   DICTA_ZIP_URL=...  descarga la app de otra dirección (o file:///ruta/Dicta.zip)
#   DICTA_APP_DIR=...  carpeta donde instalar la app
#   DICTA_NO_OPEN=1    no abre la app al terminar
#
# Todo va dentro de main(), que se llama en la última línea: si la descarga del
# script se corta a medias, no se ejecuta nada.

DICTA_REPO="deniscorral3am/dicta"
DICTA_ZIP_DEFAULT="https://github.com/${DICTA_REPO}/releases/latest/download/Dicta.zip"
MODEL_FILE="ggml-large-v3-turbo-q5_0.bin"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${MODEL_FILE}"
MODEL_SIZE=574041195
MODEL_SHA256="394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
BUNDLE_ID="com.nix.dicta"

# ---------- utilidades ----------

if [ -t 1 ]; then
  C_B=$(printf '\033[1m'); C_G=$(printf '\033[32m'); C_Y=$(printf '\033[33m'); C_R=$(printf '\033[31m'); C_0=$(printf '\033[0m')
else
  C_B=""; C_G=""; C_Y=""; C_R=""; C_0=""
fi

paso()  { printf '\n%s→ %s%s\n' "$C_B" "$1" "$C_0"; }
ok()    { printf '  %s✓%s %s\n' "$C_G" "$C_0" "$1"; }
aviso() { printf '  %s!%s %s\n' "$C_Y" "$C_0" "$1"; }
fallo() {
  printf '\n%s✗ %s%s\n' "$C_R" "$1" "$C_0" >&2
  [ -n "${TMPD:-}" ] && rm -rf "$TMPD"
  exit 1
}

# ¿Hay un teclado al que preguntar? (con «curl | zsh» la entrada es el script)
hay_teclado() { ( : < /dev/tty ) 2>/dev/null; }
seco() { [ "${DICTA_DRY_RUN:-0}" = "1" ]; }

# Ejecuta un comando, o solo lo enseña en modo de prueba.
hacer() {
  if seco; then
    printf '  [prueba] %s\n' "$*"
    return 0
  fi
  "$@"
}

tam() { stat -f %z "$1" 2>/dev/null || echo 0; }

cargar_brew() {
  local b
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$b" ]; then
      eval "$("$b" shellenv)"
      return 0
    fi
  done
  return 1
}

# Requisito de firma: si cambia entre versiones, macOS deja de reconocer los permisos.
requisito() {
  codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'
}

# ---------- pasos ----------

comprobar_mac() {
  paso "Comprobando tu Mac"
  [ "$(uname -s)" = "Darwin" ] || fallo "Dicta solo funciona en macOS."
  local ver mayor
  ver=$(sw_vers -productVersion)
  mayor=${ver%%.*}
  if [ "$mayor" -lt 13 ] 2>/dev/null; then
    fallo "Dicta necesita macOS 13 (Ventura) o más nuevo. Tienes macOS $ver."
  fi
  ARQ=$(uname -m)
  if [ "$ARQ" = "x86_64" ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = "1" ]; then
    ARQ=arm64   # Terminal abierta con Rosetta en un Mac con Apple Silicon
  fi
  case "$ARQ" in
    arm64)  BREW_PREFIX=/opt/homebrew; ok "macOS $ver · Apple Silicon" ;;
    x86_64) BREW_PREFIX=/usr/local;    ok "macOS $ver · Intel" ;;
    *) fallo "Arquitectura no reconocida: $ARQ" ;;
  esac
}

instalar_brew() {
  paso "Homebrew (el instalador de programas)"
  if command -v brew >/dev/null 2>&1 || cargar_brew; then
    ok "Ya lo tienes"
    return 0
  fi
  if seco; then
    printf '  [prueba] instalaría Homebrew en %s (pide la contraseña del Mac)\n' "$BREW_PREFIX"
    return 0
  fi
  hay_teclado || fallo "Hace falta Homebrew y esta ventana no es interactiva. Instálalo desde https://brew.sh y vuelve a ejecutar este comando."
  printf '  No lo tienes. Se va a instalar ahora: te pedirá la %scontraseña del Mac%s\n' "$C_B" "$C_0"
  printf '  (al escribirla no se ve nada, es normal) y quizá que pulses Intro.\n\n'
  # Con «curl | zsh» la entrada es el propio script: lo interactivo lee del teclado.
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" < /dev/tty \
    || fallo "No se pudo instalar Homebrew. Prueba desde https://brew.sh y vuelve a ejecutar este comando."
  cargar_brew || fallo "Homebrew se instaló pero no lo encuentro en $BREW_PREFIX/bin/brew."
  ok "Homebrew instalado"
}

instalar_whisper() {
  paso "Motor de voz (whisper-cpp)"
  local b
  for b in /opt/homebrew/bin/whisper-server /usr/local/bin/whisper-server; do
    if [ -x "$b" ]; then ok "Ya lo tienes ($b)"; return 0; fi
  done
  if seco; then
    printf '  [prueba] brew install whisper-cpp\n'
    return 0
  fi
  brew install whisper-cpp < /dev/null || fallo "No se pudo instalar whisper-cpp (prueba: brew install whisper-cpp)."
  [ -x /opt/homebrew/bin/whisper-server ] || [ -x /usr/local/bin/whisper-server ] \
    || fallo "whisper-cpp se instaló pero falta whisper-server."
  ok "Motor de voz instalado"
}

descargar_modelo() {
  paso "Modelo de voz (≈570 MB, solo la primera vez)"
  local dir="$HOME/.cache/whisper"
  local m="$dir/$MODEL_FILE"
  local part="$m.part"
  if [ -f "$m" ] && [ "$(tam "$m")" = "$MODEL_SIZE" ]; then
    ok "Ya lo tienes"
    return 0
  fi
  if seco; then
    printf '  [prueba] curl -C - %s → %s (y comprobar SHA-256)\n' "$MODEL_URL" "$m"
    return 0
  fi
  mkdir -p "$dir" || fallo "No puedo crear $dir"
  # Un modelo a medias de otra vez se aprovecha (o se descarta si está mal).
  if [ -f "$m" ]; then mv -f "$m" "$part"; fi
  if [ -f "$part" ] && [ "$(tam "$part")" -gt "$MODEL_SIZE" ]; then rm -f "$part"; fi
  local intento=1
  while [ "$(tam "$part")" -lt "$MODEL_SIZE" ]; do
    # -C - sigue donde se quedó si la descarga se cortó.
    curl -fL --retry 3 --retry-delay 2 -C - --progress-bar -o "$part" "$MODEL_URL" && break
    if [ "$intento" -ge 3 ]; then
      fallo "No se pudo descargar el modelo. Revisa tu conexión y vuelve a ejecutar el comando (seguirá donde lo dejó)."
    fi
    intento=$((intento + 1))
    aviso "La descarga se cortó; reintentando ($intento/3)…"
    sleep 2
  done
  [ "$(tam "$part")" = "$MODEL_SIZE" ] || { rm -f "$part"; fallo "El modelo descargado no tiene el tamaño esperado. Vuelve a ejecutar el comando."; }
  printf '  Comprobando que el archivo está completo…\n'
  local sum
  sum=$(shasum -a 256 "$part" | awk '{print $1}')
  if [ "$sum" != "$MODEL_SHA256" ]; then
    rm -f "$part"
    fallo "El modelo descargado está dañado (SHA-256 distinto). Vuelve a ejecutar el comando."
  fi
  mv -f "$part" "$m"
  ok "Modelo descargado y verificado"
}

elegir_carpeta() {
  if [ -n "${DICTA_APP_DIR:-}" ]; then APP_DIR="$DICTA_APP_DIR"; return; fi
  # Si ya estaba instalada, se actualiza en el mismo sitio (así no se duplican permisos).
  if [ -d "$HOME/Applications/Dicta.app" ]; then APP_DIR="$HOME/Applications"
  elif [ -d "/Applications/Dicta.app" ] && [ -w "/Applications/Dicta.app" ]; then APP_DIR="/Applications"
  elif [ -w "/Applications" ]; then APP_DIR="/Applications"
  else APP_DIR="$HOME/Applications"
  fi
}

cerrar_anterior() {
  local uid
  uid=$(id -u)
  if launchctl print "gui/$uid/$BUNDLE_ID" >/dev/null 2>&1; then
    hacer launchctl bootout "gui/$uid/$BUNDLE_ID" 2>/dev/null || true
  fi
  if pgrep -x Dicta >/dev/null 2>&1; then
    printf '  Cerrando la versión que estaba abierta…\n'
    hacer pkill -x Dicta || true
    seco || sleep 1
    if ! seco && pgrep -x Dicta >/dev/null 2>&1; then pkill -9 -x Dicta 2>/dev/null || true; sleep 0.5; fi
  fi
}

instalar_app() {
  paso "Dicta"
  elegir_carpeta
  local app="$APP_DIR/Dicta.app"
  local url="${DICTA_ZIP_URL:-$DICTA_ZIP_DEFAULT}"
  ACTUALIZA=0
  [ -d "$app" ] && ACTUALIZA=1
  if seco; then
    printf '  [prueba] descargar %s\n' "$url"
    printf '  [prueba] cerrar Dicta si está abierta y sustituir %s\n' "$app"
    printf '  [prueba] xattr -dr com.apple.quarantine %s\n' "$app"
    [ "$ACTUALIZA" = "1" ] && printf '  [prueba] (es una actualización)\n'
    return 0
  fi

  TMPD=$(mktemp -d "${TMPDIR:-/tmp}/dicta.XXXXXX") || fallo "No puedo crear una carpeta temporal."
  printf '  Descargando la app…\n'
  curl -fL --retry 3 --progress-bar -o "$TMPD/Dicta.zip" "$url" \
    || fallo "No se pudo descargar Dicta desde $url"
  ditto -x -k "$TMPD/Dicta.zip" "$TMPD/x" || fallo "El archivo descargado no es un zip válido."
  local nueva="$TMPD/x/Dicta.app"
  [ -x "$nueva/Contents/MacOS/Dicta" ] || fallo "El zip no contiene Dicta.app."
  xattr -dr com.apple.quarantine "$nueva" 2>/dev/null || true

  # ¿Ha cambiado la firma? Entonces los permisos viejos ya no valen.
  FIRMA_CAMBIA=0
  if [ "$ACTUALIZA" = "1" ]; then
    local a b
    a=$(requisito "$app"); b=$(requisito "$nueva")
    if [ -z "$a" ] || [ "$a" != "$b" ]; then FIRMA_CAMBIA=1; fi
  fi

  cerrar_anterior
  mkdir -p "$APP_DIR" || fallo "No puedo crear $APP_DIR"
  rm -rf "$app" || fallo "No puedo borrar la versión anterior en $app"
  ditto "$nueva" "$app" || fallo "No se pudo copiar Dicta a $APP_DIR"
  xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
  rm -rf "$TMPD"

  if [ "$FIRMA_CAMBIA" = "1" ]; then
    # Los permisos de la versión anterior se quedan colgados: se borran para que
    # macOS los vuelva a pedir limpios a la nueva.
    tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
    tccutil reset Microphone "$BUNDLE_ID" >/dev/null 2>&1 || true
  fi
  local v
  v=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?")
  if [ "$ACTUALIZA" = "1" ]; then ok "Actualizada a la versión $v en $app"; else ok "Versión $v instalada en $app"; fi
}

configurar_fn() {
  paso "Tecla Fn"
  local actual
  actual=$(defaults read com.apple.HIToolbox AppleFnUsageType 2>/dev/null || echo "")
  if [ "$actual" = "0" ]; then
    ok "Fn ya no abre los emojis"
  else
    hacer defaults write com.apple.HIToolbox AppleFnUsageType -int 0
    ok "Fn ya no abre los emojis (si aún los abre, cierra sesión y vuelve a entrar)"
  fi
  aviso "Si tienes el Dictado de Apple con «pulsar Fn dos veces», puede chocar con Dicta."
  printf '    Cámbialo en Ajustes del Sistema → Teclado → Dictado → Atajo.\n'
}

abrir_app() {
  [ "${DICTA_NO_OPEN:-0}" = "1" ] && return 0
  hacer open "$APP_DIR/Dicta.app"
}

final() {
  printf '\n%s%s✓ Dicta está lista.%s\n\n' "$C_B" "$C_G" "$C_0"
  printf '%sLo que tienes que hacer ahora (una sola vez):%s\n' "$C_B" "$C_0"
  printf '  1. En la ventana de Dicta que se acaba de abrir, pulsa para dar los permisos de\n'
  printf '     %sAccesibilidad%s (para escribir el texto donde tengas el cursor) y %sMicrófono%s.\n' "$C_B" "$C_0" "$C_B" "$C_0"
  printf '  2. En Accesibilidad, activa el interruptor de Dicta.\n'
  if [ "${ACTUALIZA:-0}" = "1" ]; then
    printf '  %sComo es una actualización:%s si Dicta sigue sin poder escribir, en\n' "$C_Y" "$C_0"
    printf '     Ajustes del Sistema → Privacidad y seguridad → Accesibilidad, selecciona Dicta,\n'
    printf '     quítala con «−» y vuelve a añadirla con «+» (está en %s).\n' "$APP_DIR"
  fi
  printf '\n%sCómo se usa:%s mantén %sFn%s, habla y suelta: el texto se pega solo.\n' "$C_B" "$C_0" "$C_B" "$C_0"
  printf '  Doble Fn = manos libres (vuelve a pulsar Fn para terminar) · Esc = cancelar.\n'
  printf '  Teclado externo sin Fn: en los ajustes de Dicta elige «Opción derecha».\n\n'
  printf 'Ya puedes cerrar esta ventana.\n'
}

main() {
  printf '%sInstalando Dicta%s · dictado por voz, gratis y 100 %% en tu Mac\n' "$C_B" "$C_0"
  seco && aviso "MODO DE PRUEBA: no se instala ni se cambia nada."
  comprobar_mac
  instalar_brew
  instalar_whisper
  descargar_modelo
  instalar_app
  configurar_fn
  abrir_app
  final
}

main "$@"
