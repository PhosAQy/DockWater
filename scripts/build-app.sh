#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="DockWater"
ARCH="${ARCH:-arm64}"
BUILD_DIR="build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS="${CONTENTS}/MacOS"
FRAMEWORKS="${CONTENTS}/Frameworks"
RESOURCES="${CONTENTS}/Resources"

# Prefer explicit CODESIGN_IDENTITY, then local persistent "DockWater Signing" cert, else ad-hoc.
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="${CODESIGN_IDENTITY}"
elif security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null | grep -q "001FFB9CC997CDD16E5CDFA7BF03747A9865B060"; then
  SIGN_IDENTITY="001FFB9CC997CDD16E5CDFA7BF03747A9865B060"
elif security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null | grep -q '"DockWater Signing"'; then
  SIGN_IDENTITY="DockWater Signing"
else
  SIGN_IDENTITY="-"
fi

echo "==> Building ${APP_NAME} (${ARCH}, release)..."
swift build -c release --arch "${ARCH}"

BIN_PATH="$(swift build -c release --arch "${ARCH}" --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "ERROR: built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

SPARKLE_FRAMEWORK=""
for candidate in \
  ".build/${ARCH}-apple-macosx/release/Sparkle.framework" \
  ".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" \
  ".build/artifacts/sparkle/Sparkle/Sparkle.framework"; do
  if [[ -d "${candidate}" ]]; then
    SPARKLE_FRAMEWORK="${candidate}"
    break
  fi
done

if [[ -z "${SPARKLE_FRAMEWORK}" ]]; then
  SPARKLE_FRAMEWORK="$(find .build -maxdepth 6 -name "Sparkle.framework" -type d | grep -E "macos|release" | head -n 1 || true)"
fi

if [[ -z "${SPARKLE_FRAMEWORK}" || ! -d "${SPARKLE_FRAMEWORK}" ]]; then
  echo "ERROR: Sparkle.framework not found in .build/" >&2
  exit 1
fi

echo "==> Assembling ${APP_BUNDLE} with ${SPARKLE_FRAMEWORK}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS}" "${FRAMEWORKS}" "${RESOURCES}"

cp "${BIN_PATH}" "${MACOS}/${APP_NAME}"
chmod +x "${MACOS}/${APP_NAME}"

cp "Resources/Info.plist" "${CONTENTS}/Info.plist"
cp "Resources/AppIcon.icns" "${RESOURCES}/AppIcon.icns"
cp "Resources/visuals.json" "${RESOURCES}/visuals.json"

# Optional version override for CI tag releases
if [[ -n "${APP_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION}" "${CONTENTS}/Info.plist"
fi
if [[ -n "${APP_BUILD:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${APP_BUILD}" "${CONTENTS}/Info.plist"
fi

# Embed Sparkle.framework preserving symlinks
ditto "${SPARKLE_FRAMEWORK}" "${FRAMEWORKS}/Sparkle.framework"

# Ensure rpath includes ../Frameworks
if ! otool -l "${MACOS}/${APP_NAME}" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS}/${APP_NAME}"
fi

# Sign Sparkle nested components inside-out.
# Enable hardened runtime + timestamp only for Apple-issued Developer ID identities.
SIGN_ARGS=(--force --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" == Developer\ ID\ Application:* ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi

echo "==> Signing bundle with identity: ${SIGN_IDENTITY}"
SP_VER="${FRAMEWORKS}/Sparkle.framework/Versions/B"
if [[ -d "${SP_VER}/XPCServices/Installer.xpc" ]]; then
  codesign "${SIGN_ARGS[@]}" "${SP_VER}/XPCServices/Installer.xpc"
fi
if [[ -d "${SP_VER}/XPCServices/Downloader.xpc" ]]; then
  codesign "${SIGN_ARGS[@]}" "${SP_VER}/XPCServices/Downloader.xpc"
fi
if [[ -f "${SP_VER}/Autoupdate" ]]; then
  codesign "${SIGN_ARGS[@]}" "${SP_VER}/Autoupdate"
fi
if [[ -d "${SP_VER}/Updater.app" ]]; then
  codesign "${SIGN_ARGS[@]}" "${SP_VER}/Updater.app"
fi
codesign "${SIGN_ARGS[@]}" "${FRAMEWORKS}/Sparkle.framework"
codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}"

codesign --verify --deep --strict "${APP_BUNDLE}"
codesign -dr - "${APP_BUNDLE}" 2>&1 || true
echo "==> Done: ${PWD}/${APP_BUNDLE}"
