#!/bin/zsh
# Legt einmalig ein selbst signiertes Zertifikat "FinderX Dev" im Anmelde-Schlüsselbund an.
# macOS erkennt FinderX daran nach jedem Neubau wieder und fragt nicht erneut nach Ordnerzugriff.
# Der private Schlüssel bleibt auf diesem Mac (nicht exportierbar). Andere Macs vertrauen ihm nicht.
# Entfernen: in der Schlüsselbundverwaltung "FinderX Dev" löschen.
set -euo pipefail
NAME="FinderX Dev"

if security find-identity -p codesigning | grep -q "\"$NAME\""; then
  echo "\"$NAME\" ist schon vorhanden."
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
chmod 700 "$TMP"
cat > "$TMP/cert.conf" <<CONF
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
CONF
PASS=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.conf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout "pass:$PASS"
# -x: Schlüssel nicht exportierbar, -T: nur codesign darf ihn benutzen
security import "$TMP/id.p12" -k "$(security login-keychain | tr -d ' "')" -P "$PASS" -x -T /usr/bin/codesign >/dev/null
echo "\"$NAME\" angelegt. Fragt macOS beim nächsten Bauen nach dem Schlüssel, auf \"Immer erlauben\" klicken."
