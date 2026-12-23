#!/usr/bin/env bash
# Build CyphrWhispr from source, install to /Applications, and relaunch.
#
# This is the canonical local-dev workflow — no Xcode UI required. After
# running this once, /Applications/CyphrWhispr.app is the live app the user
# launches like any other macOS app. Re-run whenever source changes to update
# the installed copy in place.
#
# Usage:
#   ./scripts/build-and-install.sh           # debug build, default
#   ./scripts/build-and-install.sh release   # release build (smaller, faster)
#   ./scripts/build-and-install.sh --no-launch   # build + install but don't open
#
# Side effects:
#   - Kills any running CyphrWhispr instance (so the binary can be replaced).
#   - Replaces /Applications/CyphrWhispr.app entirely.
#   - Re-launches the app unless --no-launch is passed.

set -euo pipefail

# --- Configuration ---
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="CyphrWhispr"
INSTALL_PATH="/Applications/${APP_NAME}.app"
# Pin xcodebuild's output to a known, *non-iCloud* location.
#
# Two reasons:
#   1. xcodebuild's default DerivedData lives under
#      ~/Library/Developer/Xcode/DerivedData/ in a project-hashed folder
#      whose hash can shift subtly across runs (cwd differences, Xcode
#      previews touching files). Pinning the path means `ls -td` etc.
#      always pick the bundle xcodebuild actually just wrote.
#   2. The repo lives inside iCloud Drive. iCloud's FileProvider
#      periodically re-attaches `com.apple.FinderInfo` and other xattrs
#      to bundle contents DURING the build, which makes codesign fail
#      with "resource fork, Finder information, or similar detritus
#      not allowed" — even though the Swift compile itself was clean.
#      Building INTO iCloud Drive (e.g. ${REPO_ROOT}/build/derived) loses
#      the race regularly. Outside iCloud, codesign just works.
#
# ~/Library/Caches/ is the conventional macOS spot for regenerable
# build state: it persists across reboots (fast incremental rebuilds)
# but Time Machine and iCloud both skip it by design.
DERIVED_DATA_PATH="${HOME}/Library/Caches/CyphrWhispr/derived"
mkdir -p "${DERIVED_DATA_PATH}"

# --- Argument parsing ---
CONFIGURATION="Debug"
LAUNCH=true
for arg in "$@"; do
    case "$arg" in
        release|--release|Release)
            CONFIGURATION="Release"
            ;;
        debug|--debug|Debug)
            CONFIGURATION="Debug"
            ;;
        --no-launch)
            LAUNCH=false
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            echo "Usage: $0 [debug|release] [--no-launch]" >&2
            exit 2
            ;;
    esac
done

echo "==> Building ${APP_NAME} (${CONFIGURATION})"

# --- Regenerate Xcode project from project.yml so any new files are picked up ---
# Cheap (<1s) and avoids the "I added a file but it's not in the project" foot-gun.
if command -v xcodegen >/dev/null 2>&1 && [ -f "${REPO_ROOT}/project.yml" ]; then
    cd "${REPO_ROOT}"
    xcodegen generate >/dev/null
    echo "    Regenerated Xcode project."
fi

# --- Build ---
# -derivedDataPath pins output to the non-iCloud cache folder, so we know
# exactly where to copy from afterwards.
cd "${REPO_ROOT}"
set +e
xcodebuild \
    -project "${APP_NAME}.xcodeproj" \
    -scheme "${APP_NAME}" \
    -configuration "${CONFIGURATION}" \
    -destination 'platform=macOS' \
    -derivedDataPath "${DERIVED_DATA_PATH}" \
    build \
    2>&1 | tail -20
BUILD_EXIT=${PIPESTATUS[0]}
set -e

# --- Locate the freshly-built .app ---
BUILT_APP="${DERIVED_DATA_PATH}/Build/Products/${CONFIGURATION}/${APP_NAME}.app"

# A failed build must never install a stale bundle left by a previous run.
if [ ${BUILD_EXIT} -ne 0 ]; then
    exit ${BUILD_EXIT}
fi

if [ ! -d "${BUILT_APP}" ]; then
    echo "ERROR: Built app not found at expected path: ${BUILT_APP}" >&2
    exit 1
fi
echo "    Built: ${BUILT_APP}"

# Verify the finished artifact before stopping the user's working app.
codesign --verify --deep --strict "${BUILT_APP}"

# --- Kill running instance so the binary can be replaced ---
# pkill returns 1 if nothing matched; that's fine.
if pkill -x "${APP_NAME}" 2>/dev/null; then
    echo "    Stopped running instance."
    # Give launchd a beat to process the exit before we try to overwrite.
    sleep 1
fi

# Preserve the previous signed app for rollback before replacing it.
BACKUP_ROOT="${HOME}/Library/Application Support/CyphrWhispr/app-backups"
mkdir -p "${BACKUP_ROOT}"
if [ -d "${INSTALL_PATH}" ]; then
    BACKUP_PATH="${BACKUP_ROOT}/${APP_NAME}-$(date +%Y%m%d-%H%M%S).app"
    ditto "${INSTALL_PATH}" "${BACKUP_PATH}"
fi
STAGED_APP="/Applications/.${APP_NAME}-staged-$$.app"
ditto "${BUILT_APP}" "${STAGED_APP}"
codesign --verify --deep --strict "${STAGED_APP}"
if [ -d "${INSTALL_PATH}" ]; then
    rm -rf "${INSTALL_PATH}"
fi
mv "${STAGED_APP}" "${INSTALL_PATH}"
echo "    Installed: ${INSTALL_PATH}"

# --- Launch ---
if [ "${LAUNCH}" = true ]; then
    open "${INSTALL_PATH}"
    echo "==> Launched ${APP_NAME}."
else
    echo "==> Build complete (launch skipped)."
fi
