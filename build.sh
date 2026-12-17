#!/bin/zsh
# Baut Lectern.app und legt sie in /Applications.
# Aufruf: ./build.sh            (bauen und installieren)
#         ./build.sh --no-install
set -euo pipefail
cd "${0:A:h}"

swift build -c release
app="build/Lectern.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
bin="$(swift build -c release --show-bin-path)"
cp "$bin/Lectern" "$app/Contents/MacOS/"
# Der MCP-Helfer für Claude und Codex, siehe README.
cp "$bin/LecternMCP" "$app/Contents/MacOS/lectern-mcp"
cp Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp Resources/Lectern.icns "$app/Contents/Resources/"

# Mit dem Entwicklerzertifikat signieren, damit macOS die Kamera-/Mikrofonfreigabe nach einem Neubau behält.
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
# Der Helfer zuerst: Das App-Paket lässt sich nur signieren, wenn alles darin schon signiert ist.
codesign --force --sign "${identity:--}" "$app/Contents/MacOS/lectern-mcp"
codesign --force --sign "${identity:--}" "$app"

if [[ "${1:-}" != "--no-install" ]]; then
  rm -rf /Applications/Lectern.app
  cp -R "$app" /Applications/
  echo "Installiert: /Applications/Lectern.app"
fi
