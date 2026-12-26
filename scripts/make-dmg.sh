#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="DockWater"
APP_BUNDLE="build/${APP_NAME}.app"
DIST_DIR="dist"
BG_TIFF="Resources/dmg-background.tiff"

if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "ERROR: ${APP_BUNDLE} not found. Run scripts/build-app.sh first." >&2
  exit 1
fi

if [[ ! -f "${BG_TIFF}" ]]; then
  echo "==> Generating DMG background (${BG_TIFF})..."
  swift scripts/generate-dmg-bg.swift "${BG_TIFF}"
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_BUNDLE}/Contents/Info.plist")"
VOL_NAME="${APP_NAME} ${VERSION}"
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
ZIP_NAME="${APP_NAME}-${VERSION}-arm64.zip"
RW_DMG="$(mktemp -u).dmg"
MOUNT_DIR="/Volumes/${VOL_NAME}"
STAGE_DIR="$(mktemp -d)"

cleanup() {
  if [[ -d "${MOUNT_DIR}" ]]; then
    hdiutil detach "${MOUNT_DIR}" -quiet 2>/dev/null || hdiutil detach "${MOUNT_DIR}" -force -quiet 2>/dev/null || true
  fi
  rm -rf "${STAGE_DIR}" "${RW_DMG}"
}
trap cleanup EXIT

mkdir -p "${DIST_DIR}"
rm -f "${DIST_DIR}/${DMG_NAME}" "${DIST_DIR}/${ZIP_NAME}"

echo "==> Creating ZIP archive (${ZIP_NAME})..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${ZIP_NAME}"

echo "==> Staging DMG contents..."
ditto "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"
cat <<'EOF' > "${STAGE_DIR}/首次打开说明.txt"
DockWater 首次打开说明（仅需一次）
==================================

由于 DockWater 当前使用自签证书（尚未做 Apple Developer ID 公证），
首次从 DMG 拖入「应用程序」后，macOS 可能会弹出安全拦截。

方式一（推荐，无需终端）：
1. 先双击打开一次 /Applications/DockWater.app，弹窗后点「完成 / 好」。
2. 打开「系统设置 → 隐私与安全」，滑到底部找到 DockWater，点击「仍要打开」。

方式二（如提示「已损坏，无法打开」）：
打开「终端」粘贴并回车执行下面这行命令（解除下载隔离属性）：

xattr -dr com.apple.quarantine /Applications/DockWater.app

完成后重新双击打开 DockWater 即可；后续通过菜单栏「检查更新」升级无需再次操作。
EOF
mkdir -p "${STAGE_DIR}/.background"
cp "${BG_TIFF}" "${STAGE_DIR}/.background/background.tiff"

echo "==> Creating writable DMG for layout..."
hdiutil create \
  -volname "${VOL_NAME}" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDRW \
  -fs HFS+ \
  -size 40m \
  "${RW_DMG}"

# Detach any leftover volume with the same name
if [[ -d "${MOUNT_DIR}" ]]; then
  hdiutil detach "${MOUNT_DIR}" -force -quiet || true
fi

echo "==> Mounting DMG and applying Finder ocean-beach layout..."
hdiutil attach "${RW_DMG}" -readwrite -noverify -noautoopen -mountpoint "${MOUNT_DIR}" >/dev/null

# Set volume icon to AppIcon.icns
if [[ -f "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" ]]; then
  cp "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" "${MOUNT_DIR}/.VolumeIcon.icns"
  chflags hidden "${MOUNT_DIR}/.VolumeIcon.icns" 2>/dev/null || true
  SetFile -a V "${MOUNT_DIR}/.VolumeIcon.icns" 2>/dev/null || true
  SetFile -a C "${MOUNT_DIR}" 2>/dev/null || true
fi

if [[ "${SKIP_DMG_UI:-0}" != "1" ]]; then
  # Apply crisp 620x440 icon layout while .background is still visible to Finder AppleScript.
  osascript <<EOF || echo "WARN: Finder AppleScript layout skipped (headless environment?)."
tell application "Finder"
  tell disk "${VOL_NAME}"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {240, 140, 860, 682}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 84
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:background.tiff"
    set position of item "${APP_NAME}.app" of container window to {310, 116}
    set position of item "Applications" of container window to {310, 312}
    set position of item "首次打开说明.txt" of container window to {532, 116}
    close
    open
    update without registering applications
    delay 1
  end tell
end tell
EOF
fi

# Explicitly mark all dotfiles hidden AFTER Finder binds the background picture.
if [[ -d "${MOUNT_DIR}/.fseventsd" ]]; then
  touch "${MOUNT_DIR}/.fseventsd/no_log" 2>/dev/null || true
fi
for hidden_item in ".DS_Store" ".background" ".VolumeIcon.icns" ".fseventsd" ".Trashes"; do
  if [[ -e "${MOUNT_DIR}/${hidden_item}" ]]; then
    chflags hidden "${MOUNT_DIR}/${hidden_item}" 2>/dev/null || true
    SetFile -a V "${MOUNT_DIR}/${hidden_item}" 2>/dev/null || true
  fi
done
chflags hidden "${MOUNT_DIR}/.background/background.tiff" 2>/dev/null || true
# Flush Finder view before detaching
osascript -e "tell application \"Finder\" to close window of disk \"${VOL_NAME}\"" 2>/dev/null || true

sync
hdiutil detach "${MOUNT_DIR}" -quiet

echo "==> Compressing final DMG (${DMG_NAME})..."
hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "${DIST_DIR}/${DMG_NAME}" -ov

echo "==> Artifacts:"
ls -lh "${DIST_DIR}/${DMG_NAME}" "${DIST_DIR}/${ZIP_NAME}"
