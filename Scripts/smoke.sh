#!/usr/bin/env bash
# Smoke da interface: abre o .app empacotado numa COPIA do banco e deixa o
# proprio app percorrer todas as telas (HBS_SMOKE=1). Sai 0 so se o app
# terminou o roteiro sem cair. Rodar antes de instalar em /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=HumbleBundleSearch.app/Contents/MacOS/HumbleBundleSearch
SUP="$HOME/Library/Application Support/HumbleBundleSearch"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
[[ -x "$APP" ]] || { echo "smoke: empacote antes (Scripts/package_app.sh)"; exit 2; }
# copia consistente do banco real — o smoke nunca toca a biblioteca
sqlite3 -readonly "$SUP/library.sqlite" ".backup '$tmp/library.sqlite'"
set +e
HBS_SMOKE=1 HBS_DB="$tmp/library.sqlite" timeout 90 "$APP" > "$tmp/out.log" 2>&1
code=$?
set -e
cat "$tmp/out.log" | grep '^smoke:' || true
if [[ $code -ne 0 ]] || ! grep -q '^smoke: ok' "$tmp/out.log"; then
  echo "SMOKE FALHOU (saida $code) — ultimas linhas:"
  tail -20 "$tmp/out.log"
  exit 1
fi
echo "SMOKE OK"
