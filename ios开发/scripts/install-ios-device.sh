#!/usr/bin/env bash
set -euo pipefail

WORKSPACE="<项目根目录>/Hesper.xcworkspace"
SCHEME="Wenxia"
CONFIGURATION="${CONFIGURATION:-Debug}"
DEVICE_NAME="${DEVICE_NAME:-<设备名>}"
XCODE_DEVICE_ID="${XCODE_DEVICE_ID:-<设备 UDID>}"
COREDEVICE_ID="${COREDEVICE_ID:-<CoreDevice ID>}"
BUNDLE_ID="local.wenxia.app"

# 用户 2026-10-02："慢一点安静一点"，随后定为"2+2 核心"：默认 4 个编译任务、普通优先级
# （本机 M5 是 4 个最快的核 + 6 个次一档的核，macmon 里叫 S 核和 P 核；系统不能指定用哪几个核，
# 由调度决定。不用 taskpolicy -b，那会把编译全压到最慢的那一档上）。JOBS=0 表示不限制。
# 2026-11-11 用户："编译直接跑满吧后面 我也不想管这么多了 4c太慢了"——默认改成 0（不限制，用满所有核）。
JOBS="${JOBS:-0}"
JOBS_ARGS=()
if [ "$JOBS" != "0" ]; then JOBS_ARGS=(-jobs "$JOBS"); fi

# 用户 2026-10-06 定："先编译优化吧"。装机版仍是 Debug（诊断开关等 #if DEBUG 功能照常在），
# 只把编译器优化打开，和正式版一样：Swift -O、C 代码 -Os。写在命令行上是因为这样才会作用到
# 本地包和第三方包（Markdown、公式引擎）；工程文件里的 Debug 仍写着不优化，Xcode 里直接运行不受影响。
# 回归副本用同样的设置编译（见 tests/results/20261006-compile-optimization/run-verification.py）。
# 打开优化后不再生成 Wenxia.debug.dylib，代码都在主可执行文件 Wenxia 里。OPTIMIZE=0 退回不优化。
OPTIMIZE="${OPTIMIZE:-1}"
OPTIMIZE_ARGS=()
if [ "$OPTIMIZE" != "0" ]; then OPTIMIZE_ARGS=(SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s); fi

echo "Device: $DEVICE_NAME"
echo "Xcode device id: $XCODE_DEVICE_ID"
echo "Optimization: ${OPTIMIZE_ARGS[*]:-off}"

xcodebuild \
  -workspace "$WORKSPACE" \
  -scheme "$SCHEME" \
  -destination "generic/platform=iOS" \
  -configuration "$CONFIGURATION" \
  -allowProvisioningUpdates \
  ${JOBS_ARGS[@]+"${JOBS_ARGS[@]}"} \
  ${OPTIMIZE_ARGS[@]+"${OPTIMIZE_ARGS[@]}"} \
  build

BUILD_SETTINGS="$(mktemp)"
trap 'rm -f "$BUILD_SETTINGS"' EXIT

xcodebuild \
  -workspace "$WORKSPACE" \
  -scheme "$SCHEME" \
  -destination "generic/platform=iOS" \
  -configuration "$CONFIGURATION" \
  -allowProvisioningUpdates \
  ${OPTIMIZE_ARGS[@]+"${OPTIMIZE_ARGS[@]}"} \
  -showBuildSettings >"$BUILD_SETTINGS"

BUILT_PRODUCTS_DIR="$(awk -F'= ' '/^[[:space:]]*BUILT_PRODUCTS_DIR = / { print $2; exit }' "$BUILD_SETTINGS")"
FULL_PRODUCT_NAME="$(awk -F'= ' '/^[[:space:]]*FULL_PRODUCT_NAME = / { print $2; exit }' "$BUILD_SETTINGS")"
APP_PATH="${BUILT_PRODUCTS_DIR}/${FULL_PRODUCT_NAME}"

if [ -z "$APP_PATH" ] || [ ! -d "$APP_PATH" ]; then
  echo "Wenxia.app not found in DerivedData." >&2
  exit 1
fi

echo "Installing: $APP_PATH"
xcrun devicectl device install app --device "$COREDEVICE_ID" "$APP_PATH"

echo "Launching: $BUNDLE_ID"
if xcrun devicectl device process launch --device "$COREDEVICE_ID" "$BUNDLE_ID"; then
  echo "Launched on $DEVICE_NAME."
else
  echo "Installed on $DEVICE_NAME. If launch failed because the device is locked, unlock it and tap Hesper on the Home Screen."
fi
