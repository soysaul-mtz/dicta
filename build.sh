#!/bin/zsh
# Compila Dicta, arma el .app, lo firma y lo instala en ~/Applications.
# Uso: ./build.sh            (compila e instala, no lo abre)
#      ./build.sh --abrir    (además lo abre)
set -e
cd "$(dirname "$0")"
APP="build/Dicta.app"
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -swift-version 5 -parse-as-library -O -o "$APP/Contents/MacOS/Dicta" Dicta.swift

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Dicta</string>
  <key>CFBundleDisplayName</key><string>Dicta</string>
  <key>CFBundleIdentifier</key><string>com.saul.dicta</string>
  <key>CFBundleExecutable</key><string>Dicta</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Para escuchar lo que dictas y convertirlo en texto.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST

# Requisito fijo por identificador: así macOS conserva los permisos (Accesibilidad, micrófono) entre recompilaciones
codesign --force --deep -s - -r='designated => identifier "com.saul.dicta"' "$APP" >/dev/null 2>&1
mkdir -p ~/Applications
pkill -x Dicta 2>/dev/null || true
rm -rf ~/Applications/Dicta.app
cp -R "$APP" ~/Applications/
echo "Instalado en ~/Applications/Dicta.app"
[[ "$1" == "--abrir" ]] && open ~/Applications/Dicta.app || true
