#!/bin/bash
# Makes a certificate of your own for signing Explorer's releases, for releases made without an Apple
# Developer ID.
#
# Why: macOS keeps the permissions a user gives Explorer (Full Disk Access, controlling Finder, the folders
# it asks for) under the app's identifier and whoever signed it. A build signed "ad hoc" is signed by
# nobody, so every update is a stranger and is asked for everything again. Builds signed with the same
# certificate are the same app to macOS, and the permissions stay.
#
#   scripts/make-signing-certificate.sh [name]      the name defaults to "Explorer Releases"
#
# It writes four files into ~/.config/explorer-release (or the folder EXPLORER_SIGNING_FOLDER names):
#   signing.keychain-db, signing.password         a keychain of its own holding the certificate and its
#                                                  key, and the password that unlocks it. The build
#                                                  signs from here, so nothing asks for your login
#                                                  password, also in a session without a screen.
#   signing-certificate.p12, signing-certificate.password
#                                                  the same certificate and key as one file, to keep
#                                                  somewhere safe away from this Mac.
# The keychain is added to your list of keychains (Keychain Access shows it), which is how codesign finds
# the certificate by name. Then every release:
#   EXPLORER_SIGN_IDENTITY="Explorer Releases" \
#   EXPLORER_SIGN_KEYCHAIN=~/.config/explorer-release/signing.keychain-db scripts/make-release.sh
#
# The key is the app's identity. A release signed with another certificate asks every user for every
# permission again, once: keep the .p12 and its password. Whoever can read the folder can sign as you:
# never put any of it in the repository.
#
# The certificate vouches for nothing to anybody else: on another Mac the app still opens only after
# System Settings > Privacy & Security > Open Anyway. Only a Developer ID and Apple's notarization change
# that (see scripts/make-release.sh).
set -euo pipefail
NAME=${1:-Explorer Releases}
FOLDER=${EXPLORER_SIGNING_FOLDER:-$HOME/.config/explorer-release}
KEYCHAIN=$FOLDER/signing.keychain-db
if [[ -e "$KEYCHAIN" || -e "$FOLDER/signing-certificate.p12" ]]; then
  echo "$FOLDER already holds a signing certificate; nothing was made."
  exit 1
fi
if security find-identity -p codesigning | grep -q "\"$NAME\""; then
  echo "A signing identity named \"$NAME\" is already in one of your keychains; nothing was made."
  exit 1
fi
mkdir -p "$FOLDER"
chmod 700 "$FOLDER"
umask 077
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/certificate.conf" <<CONF
[req]
distinguished_name = name
x509_extensions = uses
prompt = no
[name]
CN = $NAME
[uses]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
# Twenty years: nobody renews it, and a new certificate would be a new identity.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$WORK/certificate.conf" \
  -keyout "$WORK/key.pem" -out "$WORK/certificate.pem" 2> /dev/null
/usr/bin/openssl rand -base64 24 > "$FOLDER/signing-certificate.password"
/usr/bin/openssl rand -base64 24 > "$FOLDER/signing.password"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/certificate.pem" -name "$NAME" \
  -out "$FOLDER/signing-certificate.p12" -passout "pass:$(cat "$FOLDER/signing-certificate.password")"
security create-keychain -p "$(cat "$FOLDER/signing.password")" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"      # it does not lock itself after a while
security unlock-keychain -p "$(cat "$FOLDER/signing.password")" "$KEYCHAIN"
security import "$FOLDER/signing-certificate.p12" -k "$KEYCHAIN" \
  -P "$(cat "$FOLDER/signing-certificate.password")" -T /usr/bin/codesign > /dev/null
# Lets codesign use the key without a dialog.
security set-key-partition-list -S apple-tool:,apple: -s -k "$(cat "$FOLDER/signing.password")" "$KEYCHAIN" > /dev/null
# Added to the keychains this user's programs search, after the ones already there. The list is written
# whole, so it is read first, and never written without the login keychain in it.
unquoted() { sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//'; }
LISTED=()
while IFS= read -r line; do
  [[ -n "$line" ]] && LISTED+=("$line")
done < <(security list-keychains -d user | unquoted)
LOGIN=$(security login-keychain 2> /dev/null | unquoted || true)
if [[ -z "$LOGIN" || ! -e "$LOGIN" ]]; then
  echo "Your login keychain was not found, so the list of keychains was left alone."
  echo "Add $KEYCHAIN to it yourself (Keychain Access > File > Add Keychain)."
else
  [[ " ${LISTED[*]-} " == *" $LOGIN "* ]] || LISTED=("$LOGIN" ${LISTED[@]+"${LISTED[@]}"})
  security list-keychains -d user -s "${LISTED[@]}" "$KEYCHAIN"
fi
echo "Made the signing identity \"$NAME\" in $KEYCHAIN"
echo "Keep a copy of signing-certificate.p12 and signing-certificate.password from $FOLDER"
echo "somewhere safe, away from this Mac, and never in the repository."
echo "Sign releases with:"
echo "  EXPLORER_SIGN_IDENTITY=\"$NAME\" EXPLORER_SIGN_KEYCHAIN=\"$KEYCHAIN\" scripts/make-release.sh"
