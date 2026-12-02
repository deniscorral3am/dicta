# Dicta

Dictado por voz para Mac, gratis y 100 % en tu ordenador. Mantén **Fn**, habla, suelta: el texto aparece donde tengas el cursor, en cualquier app.

Usa [whisper.cpp](https://github.com/ggerganov/whisper.cpp) con el modelo *large-v3-turbo*, que entiende muy bien el castellano (y otros idiomas).

## Instalar

Abre la app **Terminal**, pega esta línea y pulsa Intro:

```sh
curl -fsSL https://raw.githubusercontent.com/deniscorral3am/dicta/main/install.sh | zsh
```

El instalador, en unos minutos:

1. Instala [Homebrew](https://brew.sh) si no lo tienes (te pedirá la contraseña del Mac).
2. Instala el motor de voz (`whisper-cpp`).
3. Descarga el modelo de voz (≈570 MB, solo la primera vez; si se corta, sigue donde lo dejó).
4. Instala Dicta en Aplicaciones y la abre.
5. Hace que la tecla Fn no abra el panel de emojis.

Para **actualizar**, vuelve a ejecutar la misma línea.

Necesitas macOS 13 (Ventura) o más nuevo. Funciona en Apple Silicon e Intel.

## Permisos

Al abrirse, Dicta te pide dos permisos (una sola vez):

- **Micrófono**: para oírte. Solo se abre mientras dictas.
- **Accesibilidad**: para detectar la tecla Fn y escribir el texto en la app donde estés.

## Privacidad

Todo pasa en tu Mac. Tu voz y tu texto no salen a internet: Dicta solo se conecta para descargar el modelo de voz la primera vez. Tu historial, diccionario y reemplazos se guardan en `~/Library/Application Support/Dicta`.

## Uso

| Acción | Qué hace |
| --- | --- |
| Mantener **Fn** | Graba mientras la mantienes; al soltar, pega el texto |
| Doble toque en **Fn** | Manos libres: habla lo que quieras y toca otra vez para terminar |
| **Esc** | Cancela sin escribir nada |

En el icono de la barra de menús tienes los ajustes: idioma, tecla, diccionario de palabras (nombres, marcas…), reemplazos e historial.

## Problemas comunes

- **Mi teclado no tiene Fn** (teclados externos): en los ajustes de Dicta elige **Opción derecha** como tecla de dictado.
- **He dado el permiso y no escribe nada**: en *Ajustes del Sistema → Privacidad y seguridad → Accesibilidad*, selecciona Dicta, quítala con **«−»**, vuelve a añadirla con **«+»** y abre Dicta de nuevo. Pasa a veces después de actualizar.
- **Al pulsar Fn se abre el Dictado de Apple**: cambia su atajo en *Ajustes del Sistema → Teclado → Dictado → Atajo* para que no use Fn.
- **Al pulsar Fn se abren los emojis**: cierra sesión y vuelve a entrar (el instalador ya lo cambió, pero macOS lo aplica al reiniciar la sesión).

## Desinstalar

```sh
curl -fsSL https://raw.githubusercontent.com/deniscorral3am/dicta/main/uninstall.sh | zsh
```

Quita la app, su arranque automático y sus permisos. Te pregunta antes de borrar tus datos y el modelo de voz.

## Compilar desde el código

Solo hacen falta las herramientas de línea de comandos de Xcode (`xcode-select --install`).

```sh
./build.sh            # compila build/Dicta.app (Apple Silicon + Intel)
./build.sh --install  # además la instala en ~/Applications
./release.sh          # crea build/Dicta.zip para subirlo a una release
```

## Licencia

MIT © 2026 Nix Holdings LLC
