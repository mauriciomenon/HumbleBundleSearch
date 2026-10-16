#!/usr/bin/env bash
# Instala o pacote do repo em /Applications: fecha o app aberto (pedido
# normal de saida, nada perdido), manda o antigo para o Lixo (recuperavel)
# e copia o novo. Rodar depois de Scripts/package_app.sh e Scripts/smoke.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
NEW="HumbleBundleSearch.app"
DEST="/Applications/HumbleBundleSearch.app"
[[ -x "$NEW/Contents/MacOS/HumbleBundleSearch" ]] || { echo "empacote antes (Scripts/package_app.sh)"; exit 2; }

if pgrep -f "^$DEST/Contents/MacOS/HumbleBundleSearch" >/dev/null; then
  # pelo caminho: o pacote do repo tem o mesmo bundle id e o "id" errava o alvo
  osascript -e "tell application \"$DEST\" to quit" || true
  for _ in $(seq 1 30); do
    pgrep -f "^$DEST/Contents/MacOS/HumbleBundleSearch" >/dev/null || break
    sleep 1
  done
  if pgrep -f "^$DEST/Contents/MacOS/HumbleBundleSearch" >/dev/null; then
    echo "o app não fechou (tarefa em andamento?) — nada foi trocado"; exit 3
  fi
fi

# copia e confere ao lado ANTES de mexer no instalado: ditto ou assinatura
# que falhe nao deixa /Applications sem o app (e o agente das 09:00 sem binario)
STAGE="$DEST.new"
rm -rf "$STAGE"
ditto "$NEW" "$STAGE"
codesign --verify --deep --strict "$STAGE" || { rm -rf "$STAGE"; echo "assinatura não confere — nada foi trocado"; exit 4; }
if [[ -e "$DEST" ]]; then
  stamp=$(date +%Y%m%d-%H%M%S)
  mv "$DEST" "$HOME/.Trash/HumbleBundleSearch-$stamp.app"
fi
mv "$STAGE" "$DEST"
echo "instalado: $DEST"
open "$DEST"
