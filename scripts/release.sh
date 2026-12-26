#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

REPO="${GITHUB_REPO:-PhosAQy/DockWater}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-dockwater}"
DRY_RUN=0
VERSION=""
BUILD=""
NOTES_FILE=""

usage() {
  cat <<EOF
Usage: ./scripts/release.sh [options]
  --version X.Y.Z      Override & bump CFBundleShortVersionString
  --build N            Override & bump CFBundleVersion
  --notes-file PATH    Markdown release notes file (optional)
  --dry-run            Build, package, sign & verify appcast.xml locally without committing/publishing
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)    VERSION="${2:-}"; shift 2 ;;
    --build)      BUILD="${2:-}"; shift 2 ;;
    --notes-file) NOTES_FILE="${2:-}"; shift 2 ;;
    --dry-run)    DRY_RUN=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    *)            echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

PLIST="Resources/Info.plist"
if [[ -n "${VERSION}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${PLIST}"
fi
if [[ -n "${BUILD}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD}" "${PLIST}"
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${PLIST}")"
BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${PLIST}")"
TAG="v${VERSION}"
DMG="dist/DockWater-${VERSION}-arm64.dmg"
ZIP="dist/DockWater-${VERSION}-arm64.zip"

echo "==> Preparing release ${TAG} (build ${BUILD}), dry_run=${DRY_RUN}"

# Locate Sparkle generate_appcast binary
GEN_APPCAST="${SPARKLE_GENERATE_APPCAST:-}"
if [[ -z "${GEN_APPCAST}" ]]; then
  for cand in \
    ".build/artifacts/dockwater/Sparkle/bin/generate_appcast" \
    ".build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
    "$(command -v generate_appcast || true)" \
    "$HOME/.gemini/antigravity/brain/cc02ebd0-16af-4ad3-a8e4-1428ae7ca7fc/scratch/sparkle/bin/generate_appcast"; do
    if [[ -n "${cand}" && -x "${cand}" ]]; then
      GEN_APPCAST="${cand}"
      break
    fi
  done
fi
if [[ -z "${GEN_APPCAST}" || ! -x "${GEN_APPCAST}" ]]; then
  echo "ERROR: generate_appcast not found. Set SPARKLE_GENERATE_APPCAST=/path/to/generate_appcast" >&2
  exit 1
fi

echo "==> Running simulation invariants..."
swiftc -target arm64-apple-macosx14.0 -framework Foundation \
  scripts/verify-sim.swift \
  Sources/DockWater/WaterSimulation.swift \
  Sources/DockWater/SettingsStore.swift \
  Sources/DockWater/VisualConfig.swift \
  Sources/DockWater/AudioTapEngine.swift \
  -o /tmp/dockwater-verify-sim
/tmp/dockwater-verify-sim
rm -f /tmp/dockwater-verify-sim

echo "==> Building signed app & DMG/ZIP..."
./scripts/build-app.sh
./scripts/make-dmg.sh

TMP_APPCAST="$(mktemp -d)"
trap 'rm -rf "${TMP_APPCAST}"' EXIT
cp "${ZIP}" "${TMP_APPCAST}/"

echo "==> Generating signed appcast.xml with ${GEN_APPCAST}..."
"${GEN_APPCAST}" \
  --account "${SPARKLE_ACCOUNT}" \
  --download-url-prefix "https://github.com/${REPO}/releases/download/${TAG}/" \
  "${TMP_APPCAST}"

APPCAST="${TMP_APPCAST}/appcast.xml"
if [[ ! -f "${APPCAST}" ]]; then
  echo "ERROR: appcast.xml was not generated!" >&2
  exit 1
fi
grep -q "<sparkle:version>${BUILD}</sparkle:version>" "${APPCAST}" || {
  echo "ERROR: appcast.xml missing expected sparkle:version=${BUILD}" >&2
  cat "${APPCAST}" >&2
  exit 1
}
grep -q "sparkle:edSignature=" "${APPCAST}" || {
  echo "ERROR: appcast.xml missing sparkle:edSignature" >&2
  cat "${APPCAST}" >&2
  exit 1
}

echo "==> Verified local appcast.xml:"
cat "${APPCAST}"
echo ""

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "==> DRY RUN complete. Artifacts ready:"
  ls -lh "${DMG}" "${ZIP}" "${APPCAST}"
  exit 0
fi

# Commit any pending tracked changes in source/docs/scripts before tagging
if [[ -n "$(git status -s Resources Sources scripts README.md 2>/dev/null || true)" ]]; then
  git add Resources Sources scripts README.md
  git commit -m "${TAG}: release build ${BUILD}"
fi

if git rev-parse "${TAG}" >/dev/null 2>&1; then
  echo "ERROR: git tag ${TAG} already exists locally." >&2
  exit 1
fi
git tag "${TAG}"
git push origin main "${TAG}"

# Create release with exact filename "appcast.xml" (never use #label renaming in gh!)
if [[ -n "${NOTES_FILE}" && -f "${NOTES_FILE}" ]]; then
  gh release create "${TAG}" "${DMG}" "${ZIP}" "${APPCAST}" \
    --repo "${REPO}" --latest --title "DockWater ${TAG}" --notes-file "${NOTES_FILE}"
else
  gh release create "${TAG}" "${DMG}" "${ZIP}" "${APPCAST}" \
    --repo "${REPO}" --latest --title "DockWater ${TAG}" --generate-notes
fi

echo "==> Verifying published assets..."
gh release view "${TAG}" --repo "${REPO}" --json assets --jq '.assets[] | {name, size, url}'
ASSET_NAMES="$(gh release view "${TAG}" --repo "${REPO}" --json assets --jq '[.assets[].name] | join(",")')"
if [[ "${ASSET_NAMES}" != *"appcast.xml"* ]]; then
  echo "ERROR: published release missing exact asset name 'appcast.xml' (got: ${ASSET_NAMES})" >&2
  exit 1
fi

echo "==> Verifying live bare HTTPS redirect & 200 OK body..."
FEED_URL="https://github.com/${REPO}/releases/latest/download/appcast.xml"
STATUS_HEADERS="$(curl -sIL "${FEED_URL}")"
echo "${STATUS_HEADERS}" | grep -iE "^(HTTP/|location:)"
FINAL_BODY="$(curl -sL "${FEED_URL}")"
echo "${FINAL_BODY}" | grep -q "<sparkle:version>${BUILD}</sparkle:version>" || {
  echo "ERROR: live feed did not return sparkle:version=${BUILD}" >&2
  echo "${FINAL_BODY}" >&2
  exit 1
}

echo "==> Checking for duplicate queued CI runs on ${TAG}..."
sleep 2
RUN_IDS="$(gh run list --repo "${REPO}" --limit 5 --json databaseId,headBranch,status \
  --jq ".[] | select(.headBranch==\"${TAG}\" and (.status==\"queued\" or .status==\"in_progress\")) | .databaseId")"
for rid in ${RUN_IDS}; do
  echo "==> Cancelling duplicate CI run ${rid}..."
  gh run cancel "${rid}" --repo "${REPO}" || true
done

echo "==> Release ${TAG} (build ${BUILD}) published and verified!"
