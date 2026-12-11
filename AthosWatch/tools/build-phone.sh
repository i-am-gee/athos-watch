#!/bin/bash
# 构建手机端、装进 iPhone 模拟器、启动并截图。
#
#   bash tools/build-phone.sh            构建 + 安装 + 启动 + 截图
#   bash tools/build-phone.sh --review   直接打开「本周复盘」页再截图
#
# 为什么每次都全量重建：省得排查增量构建的偶发状态。真正让宏插件翻车的原因
# 不是增量编译，而是嵌套沙箱（见下方构建段的注释）——那个已经用
# -disable-sandbox 修掉了，全量重建只是保留一个干净的起点。

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

BUNDLE_ID="com.kakaqiang.athos.phone"
# 默认发布目标。用 `ATHOS_PHONE_DEVICE="iPhone 17" make phone` 可以临时换一台。
DEFAULT_DEVICE="iPhone 18 Pro Max"
DEVICE_NAME="${ATHOS_PHONE_DEVICE:-$DEFAULT_DEVICE}"
SHOT="${2:-/tmp/athos-phone.png}"
LAUNCH_ARGS=()
if [ "${1:-}" = "--review" ]; then
  LAUNCH_ARGS=(-showReview)
  SHOT="/tmp/athos-phone-review.png"
elif [ "${1:-}" = "--audio" ]; then
  # 录音页：同步总览 + 月历 + 当日列表
  LAUNCH_ARGS=(-showAudio)
  SHOT="/tmp/athos-phone-audio.png"
fi

# 同名设备可能有多台（比如复制出来的测试机），优先用已经启动的那台——
# 否则会挑到一台关着的，构建完发现窗口里什么也没有。
UDID=$(xcrun simctl list devices 2>/dev/null \
  | grep -F "$DEVICE_NAME (" | grep -F "Booted" | head -1 \
  | sed -E 's/.*\(([0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12})\).*/\1/')

if [ -z "$UDID" ]; then
  UDID=$(xcrun simctl list devices available 2>/dev/null \
    | grep -F "$DEVICE_NAME (" | head -1 \
    | sed -E 's/.*\(([0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12})\).*/\1/')
fi

if [[ -z "$UDID" ]]; then
  echo "❌ 找不到模拟器「$DEVICE_NAME」。可用设备："
  xcrun simctl list devices available | grep -i iphone | head -10
  exit 1
fi
echo "✅ 模拟器: $DEVICE_NAME ($UDID)"

echo "==> 启动模拟器"
xcrun simctl boot "$UDID" 2>/dev/null || true

echo "==> 生成工程（新增源文件必须重新生成，否则编译时报找不到符号）"
command -v xcodegen >/dev/null 2>&1 && xcodegen generate >/dev/null || echo "    （未装 xcodegen，沿用现有工程）"

echo "==> 构建 AthosPhone"
# 若撞上「StateMacro could not be found / malformed response」，根因通常不是代码：
# Swift 驱动会用 sandbox-exec 把 swift-plugin-server 包起来执行，外层若已在沙箱中
# （自动化脚本、远程会话、CI），嵌套沙箱会被内核拒绝，日志最上面那行是
# `sandbox-exec: sandbox_apply: Operation not permitted`。
# 修法是在 OTHER_SWIFT_FLAGS 里加 -disable-sandbox（project.yml 已加）。
# 下面这些参数是历史上为同一个现象堆的，留着无害，但都不是关键。
#
# 连续失败时不要靠 `rm -rf` 清理：批量删除可能被安全策略静默拦下，
# 脚本带着空目录跑，等于在脏状态上做增量编译。改成每次尝试都用全新的
# DerivedData 目录，失败就换一个。
APP=""
# 两次机会只为覆盖真正的瞬时错误（文件锁、插件进程偶发崩溃）。
# 如果两次都失败，先看日志有没有 sandbox_apply 那行——那才是要修的地方，
# 重试再多次也没用。
ATTEMPTS=2
for attempt in $(seq 1 $ATTEMPTS); do
  if [ "$attempt" = "1" ]; then
    DERIVED="build-phone"
  else
    DERIVED="build-phone-r$attempt"
  fi
  LOG="/tmp/athos-build-phone-$attempt.log"

  # 失败过的 swift-plugin-server 会一直返回 malformed response，
  # 不清掉的话后面几次全是白跑。
  pkill -f "swift-plugin-server" 2>/dev/null
  sleep 1

  xcodebuild -project AthosWatch.xcodeproj -scheme AthosPhone \
    -destination "id=$UDID" -derivedDataPath "$DERIVED" \
    -configuration Debug CODE_SIGNING_ALLOWED=NO \
    -skipMacroValidation -skipPackagePluginValidation \
    ENABLE_USER_SCRIPT_SANDBOXING=NO build > "$LOG" 2>&1

  CANDIDATE="$DERIVED/Build/Products/Debug-iphonesimulator/Athos.app"
  # 不能只看目录在不在：上一次的残骸会让失败的构建看起来像成功，
  # 然后安装阶段才报一条莫名其妙的「Missing bundle ID」。
  if grep -q "BUILD SUCCEEDED" "$LOG" && [ -f "$CANDIDATE/Info.plist" ]; then
    APP="$CANDIDATE"
    echo "** BUILD SUCCEEDED **（第 $attempt 次）"
    break
  fi

  echo "   ⚠️  第 $attempt/$ATTEMPTS 次构建失败，换新目录重试"
done

if [ -z "$APP" ]; then
  echo "❌ 构建失败。"
  echo "   先看日志最上面有没有这行：sandbox-exec: sandbox_apply: Operation not permitted"
  echo "   有的话是嵌套沙箱挡住了宏插件，确认 project.yml 里 OTHER_SWIFT_FLAGS 带 -disable-sandbox。"
  echo "   没有的话，把第一条 error: 发出来看；兜底是 Xcode 打开工程 ⌘R。"
  echo "   日志：/tmp/athos-build-phone-*.log"
  exit 1
fi

echo "==> 安装"
xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1
xcrun simctl install "$UDID" "$APP" || exit 1

echo "==> 启动 ${LAUNCH_ARGS[*]:-}"
# bash 3.2 在 set -u 下展开空数组会报 unbound variable，用 +"..." 形式保护
xcrun simctl launch "$UDID" "$BUNDLE_ID" ${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"} >/dev/null || exit 1

sleep 4
xcrun simctl io "$UDID" screenshot "$SHOT" >/dev/null 2>&1 && echo "📸 $SHOT"
