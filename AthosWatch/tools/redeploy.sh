#!/bin/bash
# 免费 Personal Team 的证书 7 天过期，到期 App 打不开。这个脚本做一件事：
# 重新签名、重新装到 iPhone，手表 App 随宿主 App 一起更新。
#
# 用法：
#   ./tools/redeploy.sh                 # 自动找唯一连接的 iPhone
#   ./tools/redeploy.sh <iPhone UDID>   # 指定设备
#   ./tools/redeploy.sh --dry-run       # 只打印将要执行的命令
#
# 前提：iPhone 用数据线连着、已解锁、已信任本机；签名配置在 project.yml 里
# （Team 由 tools/set-team.sh 写入）。
#
# 说明：本脚本用 xcodebuild + devicectl 装宿主 App，手表 App 是它的伴随 App，
# 由系统同步过去（手表需在充电且靠近 iPhone）。如果手表上没更新，
# 回 Xcode 把 scheme 切到 AthosWatch、目标选这只表，⌘R 一次即可。

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

BUNDLE="com.kakaqiang.athos.phone"
PROJECT="AthosWatch.xcodeproj"
SCHEME="AthosPhone"
DERIVED="build-dev"
DRY=0

DEVICE=""
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY=1 ;;
        -*) echo "✗ 未知参数：$arg" >&2; exit 1 ;;
        *) DEVICE="$arg" ;;
    esac
done

# ---------- 1. 找设备 ----------

if [[ -z "$DEVICE" ]]; then
    if ! command -v xcrun >/dev/null 2>&1; then
        echo "✗ 找不到 xcrun，命令行工具没装好。" >&2
        exit 1
    fi
    # 只抠 UDID 本体。之前用 sed 从整行里截，会把" (UDID)   unavailable   iPhone 15 Pro Max"
    # 后半截一起带进 -destination，xcodebuild 报 unreadable input。
    # 真机 UDID 是 8-16 位的十六进制串，模拟器是标准 UUID，靠这个形状区分。
    DEVICE=$(xcrun devicectl list devices 2>/dev/null \
        | grep -i "iphone" \
        | grep -vi "simulat" \
        | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' \
        | head -1 \
        || true)
fi

if [[ -z "$DEVICE" ]]; then
    if [[ "$DRY" == "1" ]]; then
        DEVICE="<iPhone-UDID>"
        echo "· 没连真机，用占位符预览命令。"
    else
        cat <<'EOF'
✗ 没找到已连接的 iPhone。

  1. 数据线接上，iPhone 解锁
  2. 手机弹「要信任此电脑吗」→ 点信任，输密码
  3. 检查：xcrun devicectl list devices
     列表里应该能看到你的 iPhone，State 为 connected

也可以用 Xcode 直接装：打开 AthosWatch.xcodeproj，scheme 选 AthosPhone，
目标选你的 iPhone，⌘R。
EOF
        exit 1
    fi
fi

echo "→ 目标设备：$DEVICE"

# ---------- 2. 构建 ----------

BUILD_CMD=(xcodebuild
    -project "$PROJECT"
    -scheme "$SCHEME"
    -configuration Debug
    -destination "id=$DEVICE"
    -derivedDataPath "$DERIVED"
    -skipMacroValidation
    -skipPackagePluginValidation
    -allowProvisioningUpdates
    ENABLE_USER_SCRIPT_SANDBOXING=NO
    build)

APP_PATH="$DERIVED/Build/Products/Debug-iphoneos/Athos.app"

INSTALL_CMD=(xcrun devicectl device install app --device "$DEVICE" "$APP_PATH")

if [[ "$DRY" == "1" ]]; then
    echo "将执行："
    echo "  ${BUILD_CMD[*]}"
    echo "  ${INSTALL_CMD[*]}"
    exit 0
fi

echo "→ 构建（首次要几十秒）…"
if ! "${BUILD_CMD[@]}" > /tmp/athos-redeploy-build.log 2>&1; then
    echo "✗ 构建失败。错误摘要：" >&2
    grep -E "error:" /tmp/athos-redeploy-build.log | head -15 >&2
    echo "" >&2
    echo "  完整日志：/tmp/athos-redeploy-build.log" >&2
    echo "  签名类错误（Failed to register bundle identifier / No profiles）说明" >&2
    echo "  bundle id 被别的 Apple ID 占了，换个前缀：" >&2
    echo "    bash tools/set-team.sh 你的TeamID com.你的名字.athos" >&2
    exit 1
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "✗ 构建成功但找不到产物：$APP_PATH" >&2
    exit 1
fi

# ---------- 3. 安装 ----------

echo "→ 安装到 iPhone…"
if ! "${INSTALL_CMD[@]}" 2>&1 | tail -5; then
    echo "✗ 安装失败。检查 iPhone 是否解锁、是否信任本机。" >&2
    exit 1
fi

cat <<'EOF'
✓ 装好了。

  手机：直接打开 Athos。
  手表：等它自己同步（手表在充电、靠近 iPhone 时最快）。
        没同步就回 Xcode，scheme 切 AthosWatch、目标选这只表，⌘R。

  验证转写是否走本机：
    make pull-phone        # 拉手机 Inbox + link.log
    grep 转写完成 export-phone/link.log
    # 方括号里是 on-device 就走本机识别，server 就是系统服务

  7 天后再跑一次本脚本即可续期。数据不会被清掉。
EOF
