#!/bin/bash
# Instala launchd agent que roda `HumbleBundleSearch --sync` seguido de
# `--enrich` todo dia 09:00 — sync traz compras novas, enrich aproveita a
# quota diária do Google Books para cobrir itens sem edição.
# Requer: ./Scripts/package_app.sh antes (precisa do binário do .app)
#         e login no Safari (cookie lido do Cookies.binarycookies).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# prefere a copia instalada — sobrevive a o repo ser movido/apagado
BIN="/Applications/HumbleBundleSearch.app/Contents/MacOS/HumbleBundleSearch"
[ -x "$BIN" ] || BIN="$ROOT/HumbleBundleSearch.app/Contents/MacOS/HumbleBundleSearch"
PLIST="$HOME/Library/LaunchAgents/com.menon.humblebundlesearch.sync.plist"
LOG="$HOME/Library/Logs/HumbleBundleSearch-sync.log"

[ -x "$BIN" ] || { echo "binário não existe — rode Scripts/package_app.sh antes" >&2; exit 1; }

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.menon.humblebundlesearch.sync</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/env</string><string>$BIN</string><string>--daily</string>
  </array>
  <key>StartCalendarInterval</key><array>
    <dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
    <dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>30</integer></dict>
  </array>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
EOF

launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl enable "gui/$(id -u)/com.menon.humblebundlesearch.sync"  # desativado = bootstrap falha e nada roda
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "instalado: sync+enrich diário 09:00 (reserva 09:30) → $PLIST (log: $LOG)"
echo "remover:   launchctl bootout gui/$(id -u) '$PLIST'"
