#!/bin/bash
# Compila e instala LibretaPad, LienzoPad y LecturasPad en un iPad conectado, firmadas con un equipo personal (Apple ID gratuito).
# Uso: scripts/install-ipad.sh [libreta|lienzo|lecturas|all]
# El equipo se lee de .ipad-team (no se sube a git): una línea con el Team ID, p. ej. ABCDE12345.
# Con un equipo personal las apps caducan a los 7 días: reinstalar encima conserva los datos.
# Las cuentas gratuitas no admiten App Groups, así que Lienzo se firma sin ellos: la extensión
# «Guardar en Lienzo» guarda en su propia carpeta en vez de en la biblioteca de la app.
set -euo pipefail
cd "$(dirname "$0")/.."
WHAT="${1:-all}"
TEAM="$(tr -d '[:space:]' < .ipad-team 2>/dev/null || true)"
[ -n "$TEAM" ] || { echo "Falta .ipad-team con tu Team ID (Xcode → proyecto → Signing & Capabilities → Team)."; exit 1; }
DEVICE="$(xcrun devicectl list devices 2>/dev/null | awk '/iPad/ && (/available/ || /connected/)' | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | head -1)"
[ -n "$DEVICE" ] || { echo "No encuentro un iPad conectado y desbloqueado."; exit 1; }
UDID="$(xcrun xctrace list devices 2>/dev/null | awk '/iPad/ && !/Simulator/' | grep -o '([0-9A-F-]\{20,\})' | tr -d '()' | head -1)"
OUT="${TMPDIR:-/tmp}/mochila-ipad"
EMPTY="$OUT/empty.entitlements"; mkdir -p "$OUT"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict/></plist>\n' > "$EMPTY"

build_install() { # app scheme project extra...
  local app="$1" scheme="$2" project="$3"; shift 3
  echo "== $scheme"
  (cd "$app" && make project >/dev/null)
  xcodebuild -project "$app/$project" -scheme "$scheme" -configuration Debug -derivedDataPath "$OUT/$app" \
    -destination "platform=iOS,id=$UDID" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" "$@" build -quiet
  xcrun devicectl device install app --device "$DEVICE" "$OUT/$app/Build/Products/Debug-iphoneos/$scheme.app" >/dev/null
  echo "   instalada"
}
case "$WHAT" in libreta|all) build_install libreta LibretaPad App/Libreta.xcodeproj ;; esac
case "$WHAT" in lienzo|all) build_install lienzo LienzoPad App/Lienzo.xcodeproj CODE_SIGN_ENTITLEMENTS="$EMPTY" ;; esac
case "$WHAT" in lecturas|all) build_install lecturas LecturasPad App/Lecturas.xcodeproj ;; esac
