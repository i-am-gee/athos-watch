#!/bin/bash
# 把 Athos 录到的音频和链路日志导出到本机。
#
# 用法：
#   ./tools/pull-recordings.sh                      # 自动选设备，导出手表录音到 ./export
#   ./tools/pull-recordings.sh ./export             # 指定输出目录
#   ./tools/pull-recordings.sh ./export <UDID>      # 指定设备
#   ./tools/pull-recordings.sh ./export --sim       # 强制走模拟器（当前已启动的那台）
#   ./tools/pull-recordings.sh ./export --phone     # 导手机的 Inbox + link.log
#
# 手表端（默认）拿到的是原始分段：Documents/Segments/*.m4a + 同名 sidecar。
# 手机端（--phone）拿到的是传过去的副本：Documents/Inbox/*.m4a，以及 link.log ——
# 「到底有没有同步成功」只能从那份日志里读，界面上看不见。
#
# 真机前提：iPhone 已连接并信任本机；手表已解锁、在充电、开发者模式已打开。

set -euo pipefail

WATCH_BUNDLE="${ATHOS_WATCH_BUNDLE:-com.kakaqiang.athos.phone.watchkitapp}"
PHONE_BUNDLE="${ATHOS_PHONE_BUNDLE:-com.kakaqiang.athos.phone}"
# 兼容旧用法：外部若显式设了 ATHOS_BUNDLE_ID，就以它为准
BUNDLE_ID="${ATHOS_BUNDLE_ID:-$WATCH_BUNDLE}"

DEST="./export"
MODE=""
TARGET="watch"
for arg in "$@"; do
    case "$arg" in
        --sim)   MODE="--sim" ;;
        --phone) TARGET="phone" ;;
        --*)     echo "✗ 未知参数：$arg" >&2; exit 1 ;;
        *)       DEST="$arg" ;;
    esac
done

mkdir -p "$DEST"

# ---------- 1. 选设备 ----------

UDID_RE='[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}'

pick_device() {
    # $1 = watch | phone（匹配 devicectl 输出里的机型名）
    xcrun devicectl list devices 2>/dev/null \
        | grep -i "$1" \
        | grep -vi "simulat" \
        | head -1 \
        | sed -E "s/.*[[:space:]]($UDID_RE).*/\\1/" \
        || true
}

SIM_MODEL="watch"
[[ "$TARGET" == "phone" ]] && SIM_MODEL="iphone"

SIM_DEVICE=$(xcrun simctl list devices booted 2>/dev/null \
    | grep -i "$SIM_MODEL" \
    | grep "Booted" \
    | head -1 \
    | sed -E "s/.*\\(($UDID_RE)\\).*/\\1/" \
    || true)

use_sim=0
REAL_DEVICE=""

if [[ "$MODE" == "--sim" ]]; then
    use_sim=1
elif [[ "$TARGET" == "phone" ]]; then
    REAL_DEVICE=$(pick_device "iPhone")
    if [[ -z "$REAL_DEVICE" ]]; then
        echo "✗ 没找到已连接的 iPhone。数据线接上、解锁、点「信任」。" >&2
        exit 1
    fi
else
    REAL_DEVICE=$(pick_device "watch")
    if [[ -z "$REAL_DEVICE" && -n "$SIM_DEVICE" ]]; then
        echo "→ 没检测到真机手表，改用已启动的模拟器。"
        use_sim=1
    fi
fi

# ---------- 2. 取数据 ----------

extract_sim() {
    local udid="$1"
    local bundle="$2"
    local sub="$3"
    local container
    container=$(xcrun simctl get_app_container "$udid" "$bundle" data 2>/dev/null || true)
    if [[ -z "$container" || ! -d "$container/$sub" ]]; then
        echo "✗ 这台模拟器上没有 $bundle 的 $sub 目录。" >&2
        return 1
    fi
    echo "→ 源目录：$container/$sub"
    cp -R "$container/$sub/." "$DEST/"
}

extract_device() {
    local udid="$1"
    local bundle="$2"
    local source="$3"
    local destination="$4"
    echo "→ 从真机导出 $source（设备需解锁）…"
    xcrun devicectl device copy from \
        --device "$udid" \
        --domain-type appDataContainer \
        --domain-identifier "$bundle" \
        --source "$source" \
        --destination "$destination"
}

if [[ "$TARGET" == "phone" ]]; then
    # 手机端：Inbox 是副本，link.log 是唯一能证明同步成功与否的证据
    if [[ "$use_sim" == "1" ]]; then
        extract_sim "$SIM_DEVICE" "$PHONE_BUNDLE" "Documents/Inbox"
        IPHONE_CONTAINER=$(xcrun simctl get_app_container "$SIM_DEVICE" "$PHONE_BUNDLE" data 2>/dev/null || true)
        [[ -f "$IPHONE_CONTAINER/Documents/link.log" ]] && cp "$IPHONE_CONTAINER/Documents/link.log" "$DEST/"
    else
        mkdir -p "$DEST/Inbox"
        extract_device "$REAL_DEVICE" "$PHONE_BUNDLE" "Documents/Inbox" "$DEST/Inbox"
        extract_device "$REAL_DEVICE" "$PHONE_BUNDLE" "Documents/link.log" "$DEST/link.log" || \
            echo "· 没有 link.log（App 还没处理过任何一段）"
    fi
    COUNT=$(find "$DEST" -name '*.m4a' | wc -l | tr -d ' ')
    echo "✓ 手机 Inbox：$COUNT 段"
    if [[ -f "$DEST/link.log" ]]; then
        echo "  日志：$DEST/link.log"
        echo "  ── 最后 12 行 ──"
        tail -12 "$DEST/link.log"
    fi
    exit 0
fi

if [[ "$use_sim" == "1" ]]; then
    if [[ -z "$SIM_DEVICE" ]]; then
        echo "✗ 没有正在运行的 watchOS 模拟器。先启动一台（或直接接真机）。" >&2
        exit 1
    fi
    echo "→ 目标设备：模拟器 $SIM_DEVICE"
    extract_sim "$SIM_DEVICE" "$BUNDLE_ID" "Documents/Segments"
else
    if [[ -z "$REAL_DEVICE" ]]; then
        cat <<'EOF'
✗ 没找到可导出的设备。按顺序检查：
  1. 手表已解锁（锁屏状态 devicectl 连不上）
  2. 手表「设置 → 隐私与安全性 → 开发者模式」已打开
  3. 数据线接着 iPhone，且手表在充电或与电脑同一 Wi-Fi
  4. Xcode → Window → Devices and Simulators 里能看到这只表

不依赖本脚本的手动导出：
  Xcode → Window → Devices and Simulators → 选中手表 → 选中 Athos
  → 齿轮菜单 → Download Container… → 得到的 .xcappdata 右键「显示包内容」
  → AppData/Documents/Segments 就是全部录音。

只想看模拟器的数据：
  ./tools/pull-recordings.sh ./export --sim
EOF
        exit 1
    fi
    echo "→ 目标设备：$REAL_DEVICE"
    extract_device "$REAL_DEVICE" "$BUNDLE_ID" "Documents/Segments" "$DEST"
fi

# ---------- 2.5 心跳日志 ----------
#
# 「切到后台还在录吗」不看界面看这个：录音期间每 30 秒一行，
# 行数跟着时间涨就说明麦克风在后台一直有回调，断在某一行就是那一刻被挂起了。

if [[ "$use_sim" == "1" ]]; then
    HB_CONTAINER=$(xcrun simctl get_app_container "$SIM_DEVICE" "$BUNDLE_ID" data 2>/dev/null || true)
    [[ -f "$HB_CONTAINER/Documents/athos-heartbeat.log" ]] \
        && cp "$HB_CONTAINER/Documents/athos-heartbeat.log" "$DEST/"
else
    extract_device "$REAL_DEVICE" "$BUNDLE_ID" \
        "Documents/athos-heartbeat.log" "$DEST/athos-heartbeat.log" >/dev/null 2>&1 || true
fi

if [[ -f "$DEST/athos-heartbeat.log" ]]; then
    HB=$(grep -c 'frames=' "$DEST/athos-heartbeat.log" 2>/dev/null || echo 0)
    echo "  心跳：$HB 行（每 30 秒一行）→ $DEST/athos-heartbeat.log"
    echo "        首 $(head -1 "$DEST/athos-heartbeat.log")"
    echo "        末 $(tail -1 "$DEST/athos-heartbeat.log")"
fi

# ---------- 3. 生成清单 ----------

COUNT=$(find "$DEST" -name '*.m4a' | wc -l | tr -d ' ')
if [[ "$COUNT" == "0" ]]; then
    echo "✗ 导出目录里没有 .m4a。设备上可能还没录到东西。"
    exit 1
fi

python3 - "$DEST" <<'PY'
import json, os, sys, csv, datetime

dest = sys.argv[1]
rows = []
# startedAt 是 Date.timeIntervalSinceReferenceDate（2001-01-01 UTC 起算），
# 必须加上该基准的时间戳再交给 fromtimestamp 转本地时区，否则整体差 8 小时。
REFERENCE_EPOCH = 978307200

# 以 .m4a 为准遍历：没有 sidecar 的分段（App 被强杀时最后一段）也必须出现在清单里，
# 否则「导出目录里有文件、清单里没有」会让后续转写静默漏掉内容。
for name in sorted(os.listdir(dest)):
    if not name.endswith(".m4a"):
        continue
    audio = os.path.join(dest, name)
    sidecar = audio[:-4] + ".json"
    size = os.path.getsize(audio)

    meta = None
    if os.path.exists(sidecar):
        try:
            meta = json.load(open(sidecar))
        except Exception:
            meta = None

    if meta:
        raw = meta.get("startedAt", 0)
        # 两种格式都要认：
        #   新 sidecar 走 LinkPayload.encoder —— 毫秒、1970 基准，量级 ~1.7e12
        #   旧 sidecar 是 Date.timeIntervalSinceReferenceDate —— 秒、2001 基准
        # 只按旧的算，新文件会得到 year 58879。
        if raw > 1e11:
            started = datetime.datetime.fromtimestamp(raw / 1000.0)
        else:
            started = datetime.datetime.fromtimestamp(raw + REFERENCE_EPOCH)
        duration = round(meta.get("duration", 0), 2)
        size = meta.get("bytes", size)
        status = "ok"
    else:
        # seg-20261116-201225-235.m4a → 20261116-201225
        parts = name.split("-")
        stamp = parts[1] + "-" + parts[2] if len(parts) >= 3 else None
        try:
            started = datetime.datetime.strptime(stamp, "%Y%m%d-%H%M%S")
        except Exception:
            started = datetime.datetime.fromtimestamp(os.path.getmtime(audio))
        duration = 0.0
        status = "未完成"

    rows.append({
        "file": name,
        "started_at": started.strftime("%Y-%m-%d %H:%M:%S"),
        "duration_s": duration,
        "bytes": size,
        "status": status,
    })

rows.sort(key=lambda r: r["started_at"])
out = os.path.join(dest, "index.csv")
with open(out, "w", newline="") as fh:
    writer = csv.DictWriter(fh, fieldnames=["file", "started_at", "duration_s", "bytes", "status"])
    writer.writeheader()
    writer.writerows(rows)

ok_rows = [r for r in rows if r["status"] == "ok"]
broken = len(rows) - len(ok_rows)
total_s = sum(r["duration_s"] for r in ok_rows)
total_b = sum(r["bytes"] for r in rows)
print(f"✓ {len(rows)} 段 · 可播放 {len(ok_rows)} 段 · 共 {total_s:.1f} 秒 · {total_b/1024:.0f} KB")
if broken:
    print(f"  ⚠ {broken} 段未完成（无索引，播不了），清单里 status 标为「未完成」")
print(f"  清单：{out}")
if rows:
    print(f"  最早：{rows[0]['started_at']}  最新：{rows[-1]['started_at']}")
PY

echo "  试听：afplay \"$DEST\"/*.m4a"
echo "  单段：afinfo \"$DEST/<文件名>\" | grep duration"
