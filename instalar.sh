#!/bin/zsh
# Instala Dicta en esta Mac: revisa lo necesario, baja el modelo de voz, compila la app y la abre.
# Uso: ./instalar.sh        (se puede correr varias veces; no repite lo que ya está)
set -e
cd "$(dirname "$0")"
AQUI="$(pwd)"
MODELO="modelos/ggml-large-v3-turbo-q5_0.bin"
URL_MODELO="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
PESO_MODELO=574041195

falla() { echo "\n✗ $1" >&2; exit 1; }
paso()  { echo "\n→ $1"; }

paso "Revisando la computadora"
[[ "$(uname -s)" == "Darwin" ]] || falla "Dicta solo funciona en Mac."
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || falla "Hace falta macOS 14 o más nuevo (esta Mac tiene $(sw_vers -productVersion))."
[[ "$(uname -m)" == "arm64" ]] || echo "  Aviso: esta Mac no es de chip Apple. Va a funcionar, pero la transcripción será lenta."
if [[ "$AQUI" != "$HOME/Proyectos/dictado" ]]; then
  falla "Esta carpeta tiene que estar en ~/Proyectos/dictado (la app busca ahí su vocabulario y su modelo). Está en: $AQUI"
fi
xcode-select -p >/dev/null 2>&1 || falla "Faltan las herramientas de Apple para compilar. Corre:  xcode-select --install   (acepta la ventana, espera a que termine) y vuelve a correr ./instalar.sh"
command -v swiftc >/dev/null || falla "No encuentro swiftc. Corre:  xcode-select --install"
BREW="$(command -v brew || true)"; [[ -z "$BREW" && -x /opt/homebrew/bin/brew ]] && BREW=/opt/homebrew/bin/brew
[[ -n "$BREW" ]] || falla "Falta Homebrew. Instálalo desde https://brew.sh y vuelve a correr ./instalar.sh"

paso "Motor de voz (whisper.cpp)"
if [[ -x /opt/homebrew/bin/whisper-server || -x /usr/local/bin/whisper-server ]]; then echo "  ya está"; else "$BREW" install whisper-cpp; fi

paso "Modelo de voz (574 MB, se baja una sola vez)"
peso() { stat -f%z "$1" 2>/dev/null || echo 0; }
if [[ "$(peso $MODELO)" != "$PESO_MODELO" ]]; then
  mkdir -p modelos
  curl -L --fail --retry 3 -C - -o "$MODELO" "$URL_MODELO"
  [[ "$(peso $MODELO)" == "$PESO_MODELO" ]] || falla "El modelo se bajó incompleto. Vuelve a correr ./instalar.sh (continúa donde se quedó)."
else echo "  ya está"; fi
[[ -f modelos/ggml-silero-v5.1.2.bin ]] || falla "Falta modelos/ggml-silero-v5.1.2.bin (viene en el repositorio; vuelve a clonarlo)."

paso "Configuración"
if [[ -f config.json ]]; then echo "  se conserva la que ya había"; else cp config.ejemplo.json config.json; echo "  creada config.json"; fi

paso "Claude (pule el texto dictado)"
if zsh -lc 'command -v claude' >/dev/null 2>&1; then echo "  comando claude encontrado"
else echo "  Aviso: no encuentro el comando «claude». Sin él Dicta pega el texto tal como lo oye (sin pulir). Instala Claude Code e inicia sesión, o pon \"pulir_con_claude\": false en config.json."; fi

paso "Compilando e instalando la app"
./build.sh --abrir

cat <<'FIN'

✓ Dicta quedó instalada en ~/Applications/Dicta.app y ya está abierta (ícono en la barra de arriba).

Falta que TÚ des dos permisos (macOS no deja que nadie más lo haga):
  1. Micrófono: aparece una ventana la primera vez que dictas → Permitir.
  2. Accesibilidad (para que pegue el texto): Ajustes del Sistema → Privacidad y seguridad → Accesibilidad → activa «Dicta».
     Después cierra y vuelve a abrir Dicta.

Para dictar: mantén ⌥ Espacio (Opción + Espacio), habla y suelta. Esc cancela.
FIN
