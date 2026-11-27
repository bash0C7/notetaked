#!/bin/bash
# mac appとdaemonの署名に使う自己署名identity「Notetake Local Signing」をloginキーチェーンへ作る。
# 新しいMacで最初に1回実行する。既にあれば何もしない。
#
# 信頼設定（add-trusted-cert）が要る。信頼されていない自己署名証明書だと、
# codesignがerrSecInternalComponentで失敗するため。信頼はcodeSignの用途だけに限る
# （TLS等の他の用途まで信頼しない）。信頼設定の追加でパスワードのダイアログが出る。
set -euo pipefail

NAME="Notetake Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -F "\"$NAME\"" >/dev/null; then
  echo "既にある: $NAME"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$tmp/openssl.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem"

# -legacyを付けるのは、OpenSSL 3の既定の暗号方式のp12をmacOSのsecurityが読めないため
pw="$(openssl rand -hex 16)"
openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
  -name "$NAME" -out "$tmp/identity.p12" -passout "pass:$pw"

security import "$tmp/identity.p12" -k "$KEYCHAIN" -P "$pw" \
  -T /usr/bin/codesign -T /usr/bin/security

security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$tmp/cert.pem"

security find-identity -v -p codesigning | grep -F "\"$NAME\""
