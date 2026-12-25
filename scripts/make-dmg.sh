#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="DockWater"
APP_BUNDLE="build/${APP_NAME}.app"
DIST_DIR="dist"

if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "ERROR: ${APP_BUNDLE} not found. Run scripts/build-app.sh first." >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_BUNDLE}/Contents/Info.plist")"
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
ZIP_NAME="${APP_NAME}-${VERSION}-arm64.zip"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

mkdir -p "${DIST_DIR}"
rm -f "${DIST_DIR}/${DMG_NAME}" "${DIST_DIR}/${ZIP_NAME}"

echo "==> Creating ZIP archive (${ZIP_NAME})..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${ZIP_NAME}"

echo "==> Staging DMG contents..."
ditto "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

echo "==> Creating compressed DMG (${DMG_NAME})..."
hdiutil create \
  -volname "${APP_NAME} ${VERSION}" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DIST_DIR}/${DMG_NAME}"

echo "==> Artifacts:"
ls -lh "${DIST_DIR}/${DMG_NAME}" "${DIST_DIR}/${ZIP_NAME}"
