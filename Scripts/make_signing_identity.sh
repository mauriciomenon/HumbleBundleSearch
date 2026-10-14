#!/bin/bash
# Cria UMA VEZ a identidade de assinatura local "HumbleBundleSearch Local"
# (certificado autoassinado de code signing no Keychain de login).
#
# Por que: assinatura ad-hoc muda a cada build. O Keychain prende o acesso
# aos segredos (chave do Google, sessao do Humble) a assinatura — cada
# build novo pedia permissao de novo, item por item. E o launchd prendia a
# launch constraint do agente ao cdhash (crash das 09:00 de 14/10). Com um
# certificado fixo a identidade do app fica a mesma entre builds: o
# "Sempre permitir" vale para sempre. package_app.sh usa sozinho se existir.
set -euo pipefail
NAME="HumbleBundleSearch Local"
KC="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "já existe: $NAME"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -subj "/CN=$NAME" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
# senha so do arquivo temporario de transporte (apagado no fim)
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -passout "pass:$PASS" -out "$TMP/id.p12"
# -T: o codesign usa a chave privada sem pedir senha a cada build
security import "$TMP/id.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign
echo "criada: $NAME"
