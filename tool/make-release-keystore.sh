#!/usr/bin/env bash
# Generates the Android release keystore and android/key.properties.
#
# The keystore and key.properties are NEVER committed (.gitignore covers
# both). Keep a backup of the keystore: losing it means you cannot update
# the app on the Play Store with the same package name.
#
# Usage: ./tool/make-release-keystore.sh
set -euo pipefail

KEYSTORE_PATH="android/app/sfet-release.jks"
PROPS_PATH="android/key.properties"

if [[ -f "$KEYSTORE_PATH" ]]; then
  echo "Keystore already exists at $KEYSTORE_PATH — not overwriting."
else
  read -rp "Keystore password: " STORE_PASS
  read -rp "Alias [sfet_release]: " ALIAS
  ALIAS=${ALIAS:-sfet_release}
  # Locate keytool (JBR from Android Studio, JAVA_HOME, or PATH).
  KEYTOOL="$(command -v keytool || true)"
  [[ -z "$KEYTOOL" && -d /opt/android-studio/jbr/bin ]] && KEYTOOL=/opt/android-studio/jbr/bin/keytool
  [[ -z "$KEYTOOL" ]] && { echo "keytool not found; install a JDK" >&2; exit 1; }

  mkdir -p android/app
  "$KEYTOOL" -genkeypair -v \
    -keystore "$KEYSTORE_PATH" \
    -alias "$ALIAS" \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass "$STORE_PASS" \
    -dname "CN=sfet_lehulum, OU=Mobile, O=sfet_lehulum, L=Addis Ababa, C=ET"

  cat > "$PROPS_PATH" <<EOF
storePassword=$STORE_PASS
keyPassword=$STORE_PASS
keyAlias=$ALIAS
storeFile=app/sfet-release.jks
EOF
  echo "Wrote $KEYSTORE_PATH and $PROPS_PATH (both git-ignored)."
fi
