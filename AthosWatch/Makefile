# Athos · 一条命令跑一件事
#
#   make promises  承诺引擎自检（时间解析、改期合并、周复盘；不用模拟器）
#   make topiccheck 话题时间线自检（时间映射、会话拼接、话题校验/待办证据、快照；不用模拟器）
#   make link      蓝牙链路端到端验证（合成语音 → 手表 → 手机转写 → 手表判断）
#   make phone     构建手机端 + 装进 iPhone 模拟器 + 截图
#   make review    同上，直接打开复盘页
#   make audio     同上，直接打开录音页（同步状态 / 月历）
#   make icon      重新生成两端 App 图标（预览图 + 写进 Assets.xcassets）
#   make doctor    体检：这台电脑能不能装到手表上，卡在哪一步
#   make gate      手表端算法自检（门控、功耗、时长格式）
#   make enginecheck 录音引擎会话隔离与保存失败注入回归（真实写盘队列，不用模拟器）
#   make sim       手表端：构建 + 装到手表模拟器 + 启动 + 截图
#   make run       手表端：跑「门控 → 切段 → 写盘」全链路（合成信号）
#   make export    把手表/模拟器上的录音导到 ./export
#   make pull-phone 把手机 Inbox 的副本和 link.log 导到 ./export-phone
#   make device    手表真机目标编译（验证签名前能否编过）
#   make comiccheck 每日漫画逻辑回归（分镜 / 来源 / 待整理 / 指纹 / 缓存预算）
#   make outboxcheck 命令队列回归（离线追加 / 重试 / 超时 / 冲突）
#   make commandcheck 命令账本回归
#   make projectioncheck 手表投影回归
#   make issuecheck 问题中心回归
#   make densitycheck 每日话题密度回归
#   make feedcheck 按天瀑布流分页回归（7 天一页 / 追加 / 定位补齐）
#   make topicclipcheck 话题语音裁剪回归
#   make coordinatorcheck 语音裁剪协调器回归
#   make transcriptsharecheck 文字稿分享回归
#   make mediacheck 语音裁剪导出媒体回归（AVFoundation）
#   make comicrender 每日漫画 1/2/3/4 格离屏成图
#   make watchcheck 手表端纯逻辑回归
#   make segmentcheck 手表录音写入层回归
#   make enginecheck 手表录音引擎回归
#   make gen       重新生成 .xcodeproj（改了 project.yml 之后必做）
#   make clean     清掉所有构建产物

SHELL := /bin/bash
BUNDLE_ID := com.kakaqiang.athos.phone.watchkitapp
SIM_UDID := $(shell xcrun simctl list devices booted 2>/dev/null | grep -i watch | grep Booted | head -1 | sed -E "s/.*\(([0-9A-F-]{36})\).*/\1/")

.PHONY: help promises watchcheck segmentcheck enginecheck topiccheck clipcheck actioncheck comiccheck commandcheck outboxcheck projectioncheck issuecheck densitycheck cloudcheck boundarycheck feedcheck topicclipcheck transcriptsharecheck coordinatorcheck mediacheck comicrender link phone review audio icon doctor gate gen sim run export pull-phone device clean

help:
	@grep -E "^#   make " Makefile | sed "s/^# \{0,1\}//"

# 承诺引擎：纯 Swift，不依赖 Xcode 工程和模拟器
# Transport 也一起编：账本快照的编解码在那儿，少了它编不过
promises:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/promises/main.swift -o build-tools/promisecheck
	@./build-tools/promisecheck

# 话题时间线与语义整理纯逻辑回归（时间映射 / 会话拼接 / 话题校验 / 待办证据）
topiccheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/topics/main.swift -o build-tools/topiccheck
	@./build-tools/topiccheck

# 语音裁剪纯逻辑回归（媒体区间 / 同文件合并 / 不吞中间 / 缺失与替换 / 文件名）
clipcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/clip/main.swift -o build-tools/clipcheck
	@./build-tools/clipcheck

# 待办覆盖层纯逻辑回归（精确匹配 / 原文重关联 / 墓碑 / 手动新增 / 待重新关联）
actioncheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Phone/Data/ActionEditStore.swift Tests/action/main.swift -o build-tools/actioncheck
	@./build-tools/actioncheck

# 每日漫画纯逻辑回归（确定性分镜 / 真实来源 / 待整理 / 指纹失效 / 缓存预算）
comiccheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/comic/main.swift -o build-tools/comiccheck
	@./build-tools/comiccheck

# 创建承诺手机队列回归（真实 CommandOutbox + ActionEditStore：持久化/回执账本/超时重发/保护）
outboxcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Phone/Data/ActionEditStore.swift Phone/Data/CommandOutbox.swift Tests/outbox/main.swift -o build-tools/outboxcheck
	@./build-tools/outboxcheck

# 创建承诺协议与手表账本落账回归（编解码 / 幂等 / 去重 / 换表失效 / 只读）
commandcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/App/WatchRouter.swift Sources/UI/WatchCopy.swift Sources/UI/WatchPolicy.swift Sources/Link/WatchLedger.swift Tests/command/main.swift -o build-tools/commandcheck
	@./build-tools/commandcheck

# 本机优先加入承诺投影回归（状态映射 / 去重 / 权威接替 / 文案非阻塞）
projectioncheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/projection/main.swift -o build-tools/projectioncheck
	@./build-tools/projectioncheck

# 话题告警收起与问题中心/日志解析回归
issuecheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Phone/Services/ActiveIssueCoordinator.swift Tests/issue/main.swift -o build-tools/issuecheck
	@./build-tools/issuecheck

# 云端转写回归（地址校验 / 分片规划 / 响应解析 / WAV 编码）
cloudcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/cloud/main.swift -o build-tools/cloudcheck
	@./build-tools/cloudcheck

# 语义换题边界与手表自适应封存策略回归
boundarycheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/Audio/SonicGate.swift Tests/topicboundary/main.swift -o build-tools/boundarycheck
	@./build-tools/boundarycheck

# 话题日期密度展示回归（分级 / 状态 / 周视图 / 月历范围）
densitycheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/density/main.swift -o build-tools/densitycheck
	@./build-tools/densitycheck

# 信息流 7 天分页与话题展示排序回归
feedcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/feed/main.swift -o build-tools/feedcheck
	@./build-tools/feedcheck

# 话题语音切片缓存规则回归（缓存键 / 清单校验 / 预算）
topicclipcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/topicclip/main.swift -o build-tools/topicclipcheck
	@./build-tools/topicclipcheck

# 话题语音协调器集成回归（真实导出+缓存读写 / 分享前复核 / 部分导出确认 / 串行预热队列）
coordinatorcheck:
	@mkdir -p build-tools
	swiftc -O -parse-as-library -target $(shell uname -m)-apple-macos14.0 Shared/Domain/*.swift Shared/Transport/*.swift Phone/Data/TopicClipCache.swift Phone/Services/AudioClipExporter.swift Phone/Services/TopicClipCoordinator.swift Tests/coordinator/main.swift -framework AVFoundation -framework Combine -o build-tools/coordinatorcheck
	@./build-tools/coordinatorcheck

# 文字稿整理与分享回归（保守清理 / 事实保护 / 整理稿与原始转写分离）
transcriptsharecheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/transcriptshare/main.swift -o build-tools/transcriptsharecheck
	@./build-tools/transcriptsharecheck

# 真实媒体导出回归（AVFoundation 合成测试音 → 真实 AudioClipExporter 导出 → 解码频谱验证）
mediacheck:
	@mkdir -p build-tools
	swiftc -O -parse-as-library -target $(shell uname -m)-apple-macos14.0 Shared/Domain/*.swift Shared/Transport/*.swift Phone/Services/AudioClipExporter.swift Tests/media/MediaCheck.swift -framework AVFoundation -framework Combine -o build-tools/mediacheck
	@./build-tools/mediacheck

# 每日漫画 1/2/3/4 格离屏成图（真实规划器 + 真实 ComicPage；核对景别/构图与文字不遮挡）
comicrender:
	@mkdir -p build-tools
	swiftc -O -parse-as-library -target $(shell uname -m)-apple-macos14.0 Shared/Domain/*.swift Shared/Transport/*.swift Phone/UI/ComicCanvasView.swift Tests/comicrender/ComicRender.swift -framework SwiftUI -framework AppKit -o build-tools/comicrender
	@./build-tools/comicrender docs/acceptance/screenshots/1103261218

# 手表端纯逻辑回归（日期文案、承诺操作校验、空态优先级、同步反馈、写入中文件保护）
watchcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/App/WatchRouter.swift Sources/UI/WatchCopy.swift Sources/UI/WatchPolicy.swift Sources/UI/AthosMarkMotionPolicy.swift Sources/Link/WatchLedger.swift Tests/watch/main.swift -o build-tools/watchcheck
	@./build-tools/watchcheck

# 录音写入层回归：真实文件系统 + 真实 AVAudioFile/AAC 写入（写入失败注入 / 占位保护 / 保留原件 / 中断恢复）
segmentcheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/App/WatchRouter.swift Sources/UI/WatchCopy.swift Sources/UI/WatchPolicy.swift Sources/Audio/SegmentWriter.swift Sources/Audio/MP4Compactor.swift Sources/Audio/SonicGate.swift Tests/segment/main.swift -o build-tools/segmentcheck
	@./build-tools/segmentcheck

# 录音引擎回归：真实 AudioCaptureEngine + 真实写盘队列（会话 token 隔离 / 旧轮回调被拒 / 切片结算 / 保存错误注入）
enginecheck:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/App/WatchRouter.swift Sources/UI/WatchCopy.swift Sources/UI/WatchPolicy.swift Sources/Audio/SegmentWriter.swift Sources/Audio/MP4Compactor.swift Sources/Audio/SonicGate.swift Sources/Audio/AudioCaptureEngine.swift Tests/engine/AVAudioSessionStub.swift Tests/engine/main.swift -o build-tools/enginecheck
	@./build-tools/enginecheck

link:
	@bash tools/link-test.sh

phone: gen
	@bash tools/build-phone.sh

review: gen
	@bash tools/build-phone.sh --review

# 录音页：同步总览 + 月历 + 当日列表
audio: gen
	@bash tools/build-phone.sh --audio

# 图标（静山映影 · Athos Reflection）：编译共享几何 + 图标脚本，输出预览到 docs/brand/athos-reflection 并写入两端 Assets
# 改了 Shared/UI/AthosMarkGeometry.swift 或 tools/make-icon.swift 后必须重跑，否则工程里还是旧图
icon:
	@mkdir -p build-tools/icon-src docs/brand/athos-reflection
	@cp tools/make-icon.swift build-tools/icon-src/main.swift
	swiftc -O Shared/UI/AthosMarkGeometry.swift build-tools/icon-src/main.swift -o build-tools/makeicon
	@./build-tools/makeicon docs/brand/athos-reflection .

doctor:
	@bash tools/doctor.sh
gate:
	@mkdir -p build-tools
	swiftc -O Sources/Audio/SonicGate.swift Sources/Audio/PowerLedger.swift Sources/Audio/ClockText.swift Tests/main.swift -o build-tools/gatecheck
	@./build-tools/gatecheck

gen:
	@command -v xcodegen >/dev/null 2>&1 && xcodegen generate || echo "（未装 xcodegen，沿用现有 .xcodeproj）"

sim: gen
	@bash tools/preview.sh

run: gen
	@bash tools/run-synthetic.sh

export:
	@bash tools/pull-recordings.sh ./export

# 手机端：Inbox 里到底有没有收到段，以及 link.log 怎么说
pull-phone:
	@bash tools/pull-recordings.sh ./export-phone --phone

device: gen
	xcodebuild -project AthosWatch.xcodeproj -scheme AthosWatch -destination "generic/platform=watchOS" -derivedDataPath build-dev -configuration Debug CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

clean:
	rm -rf build-sim build-dev build-phone build-tools ./export
