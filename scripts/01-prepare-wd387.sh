#!/bin/bash
# 01-prepare-wd387.sh — Fetch/verify NVIDIA WebDriver 387.10.10.10.40.140.pkg,
# extract the 4 RM kexts, patch NVDAStartupWeb.kext NVDARequiredOS for the
# target macOS 12 build, and stage them into <work>/stage/kexts/.
#
# No proprietary binaries are stored in this repository; this script downloads
# the official package directly from NVIDIA (or reads a local --pkg copy).
set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../patches/upstream-pins.txt
source "$REPO_DIR/patches/upstream-pins.txt"

WORK_DIR="${WORK_DIR:-$REPO_DIR/work}"
PKG_PATH=""
TARGET_BUILD=$(sw_vers -buildVersion)

while [ $# -gt 0 ]; do
  case "$1" in
    --pkg)   PKG_PATH="${2:?--pkg requires a path}"; shift 2 ;;
    --build) TARGET_BUILD="${2:?--build requires a macOS build string (e.g. 21H1320)}"; shift 2 ;;
    --work)  WORK_DIR="${2:?--work requires a directory}"; shift 2 ;;
    -h|--help)
      cat <<USAGE
Usage: $0 [--pkg <path/to/WebDriver-387.10.10.10.40.140.pkg>] [--build <OSBuild>] [--work <dir>]

Options:
  --pkg <path>    Use a locally downloaded WebDriver 387 .pkg instead of fetching from NVIDIA
  --build <ver>   Target macOS build version for NVDARequiredOS (default: current '$TARGET_BUILD')
  --work <dir>    Working directory (default: '$WORK_DIR')
USAGE
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$WORK_DIR/downloads" "$WORK_DIR/wd387" "$WORK_DIR/stage/kexts"

if [ -z "$PKG_PATH" ]; then
  PKG_PATH="$WORK_DIR/downloads/$WD387_PKG_NAME"
  if [ ! -f "$PKG_PATH" ]; then
    echo "== Downloading $WD387_PKG_NAME from NVIDIA =="
    curl -fL --retry 3 --output "$PKG_PATH.part" "$WD387_PKG_URL"
    mv "$PKG_PATH.part" "$PKG_PATH"
  else
    echo "== Reusing existing $PKG_PATH =="
  fi
fi

[ -f "$PKG_PATH" ] || { echo "ERROR: Package not found: $PKG_PATH" >&2; exit 1; }

echo "== Verifying SHA-256 and file size =="
ACTUAL_SIZE=$(stat -f %z "$PKG_PATH")
ACTUAL_SHA=$(shasum -a 256 "$PKG_PATH" | awk '{print $1}')
if [ "$ACTUAL_SIZE" != "$WD387_PKG_SIZE" ] || [ "$ACTUAL_SHA" != "$WD387_PKG_SHA256" ]; then
  echo "ERROR: Checksum mismatch for $PKG_PATH" >&2
  echo "  Expected: size=$WD387_PKG_SIZE sha256=$WD387_PKG_SHA256" >&2
  echo "  Actual:   size=$ACTUAL_SIZE sha256=$ACTUAL_SHA" >&2
  exit 1
fi
echo "OK: SHA-256 verified ($ACTUAL_SHA)"

EXPAND_DIR="$WORK_DIR/wd387/expanded"
rm -rf "$EXPAND_DIR"
echo "== Expanding WebDriver 387 package =="
pkgutil --expand-full "$PKG_PATH" "$EXPAND_DIR"

KEXT_LIST=(NVDAStartupWeb NVDAResmanWeb NVDAGM100HalWeb NVDAGP100HalWeb)
for k in "${KEXT_LIST[@]}"; do
  SRC_KEXT=$(find "$EXPAND_DIR" -maxdepth 6 -type d -name "${k}.kext" | head -n 1 || true)
  if [ -z "$SRC_KEXT" ] || [ ! -d "$SRC_KEXT" ]; then
    echo "ERROR: Could not find ${k}.kext inside expanded package!" >&2
    exit 1
  fi
  rm -rf "$WORK_DIR/stage/kexts/${k}.kext"
  ditto "$SRC_KEXT" "$WORK_DIR/stage/kexts/${k}.kext"
  echo "  Extracted ${k}.kext"
done

STARTUP_PLIST="$WORK_DIR/stage/kexts/NVDAStartupWeb.kext/Contents/Info.plist"
echo "== Patching NVDAStartupWeb.kext NVDARequiredOS -> $TARGET_BUILD =="
/usr/libexec/PlistBuddy -c "Set :IOKitPersonalities:NVDAStartup:NVDARequiredOS $TARGET_BUILD" "$STARTUP_PLIST"
plutil -lint "$STARTUP_PLIST"

echo "== Ad-hoc signing NVDAStartupWeb.kext =="
codesign --force --deep --sign - "$WORK_DIR/stage/kexts/NVDAStartupWeb.kext" 2>/dev/null || \
  codesign --force --sign - "$WORK_DIR/stage/kexts/NVDAStartupWeb.kext"

echo ""
echo "DONE: 4 WebDriver 387 RM kexts staged in $WORK_DIR/stage/kexts/"
ls -ld "$WORK_DIR/stage/kexts"/NVDA*.kext
