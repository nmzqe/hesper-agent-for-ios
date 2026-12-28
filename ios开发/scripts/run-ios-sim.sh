#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE="${WORKSPACE:-Hesper.xcworkspace}"
SCHEME="${SCHEME:-Wenxia}"
CONFIGURATION="${CONFIGURATION:-Debug}"
DEVICE_NAME="${DEVICE_NAME:-iPhone 17 Pro Max}"
BUNDLE_ID="${BUNDLE_ID:-local.wenxia.app}"

cd "$ROOT_DIR"

if [[ "${RESET_SIMULATOR:-0}" == "1" ]]; then
  xcrun simctl shutdown all 2>/dev/null || true
  killall Simulator 2>/dev/null || true
  killall com.apple.CoreSimulator.CoreSimulatorService 2>/dev/null || true
  sleep 2
fi

echo "Building ${SCHEME}..."
xcodebuild \
  -workspace "$WORKSPACE" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -sdk iphonesimulator \
  -destination "generic/platform=iOS Simulator" \
  build

BUILD_SETTINGS="$(mktemp)"
trap 'rm -f "$BUILD_SETTINGS"' EXIT

xcodebuild \
  -workspace "$WORKSPACE" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -sdk iphonesimulator \
  -destination "generic/platform=iOS Simulator" \
  -showBuildSettings >"$BUILD_SETTINGS"

BUILT_PRODUCTS_DIR="$(awk -F'= ' '/^[[:space:]]*BUILT_PRODUCTS_DIR = / { print $2; exit }' "$BUILD_SETTINGS")"
FULL_PRODUCT_NAME="$(awk -F'= ' '/^[[:space:]]*FULL_PRODUCT_NAME = / { print $2; exit }' "$BUILD_SETTINGS")"
APP_PATH="${BUILT_PRODUCTS_DIR}/${FULL_PRODUCT_NAME}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "App bundle not found: $APP_PATH" >&2
  exit 1
fi

UDID="${SIMULATOR_UDID:-}"
if [[ -z "$UDID" ]]; then
  UDID="$(xcrun simctl list devices available | sed -nE "s/^[[:space:]]*${DEVICE_NAME}[[:space:]]+\\(([0-9A-F-]+)\\).*/\\1/p" | head -1)"
fi

if [[ -z "$UDID" ]]; then
  echo "Simulator not found: $DEVICE_NAME" >&2
  xcrun simctl list devices available >&2
  exit 1
fi

echo "Booting ${DEVICE_NAME} (${UDID})..."
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b

echo "Installing ${APP_PATH}..."
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl uninstall "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl install "$UDID" "$APP_PATH"

echo "Launching ${BUNDLE_ID}..."
SIMCTL_CHILD_SIMULATOR_HOST_HOME="${HOME}" xcrun simctl launch "$UDID" "$BUNDLE_ID"
open -a Simulator

echo "Done."
