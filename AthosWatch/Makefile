# Athos · 一条命令跑一件事
#
#   make promises  承诺引擎自检（时间解析、改期合并、周复盘；不用模拟器）
#   make link      蓝牙链路端到端验证（合成语音 → 手表 → 手机转写 → 手表判断）
#   make phone     构建手机端 + 装进 iPhone 模拟器 + 截图
#   make review    同上，直接打开复盘页
#   make audio     同上，直接打开录音页（同步状态 / 月历）
#   make icon      重新生成两端 App 图标（预览图 + 写进 Assets.xcassets）
#   make doctor    体检：这台电脑能不能装到手表上，卡在哪一步
#   make gate      手表端算法自检（门控、功耗、时长格式）
#   make sim       手表端：构建 + 装到手表模拟器 + 启动 + 截图
#   make run       手表端：跑「门控 → 切段 → 写盘」全链路（合成信号）
#   make export    把手表/模拟器上的录音导到 ./export
#   make pull-phone 把手机 Inbox 的副本和 link.log 导到 ./export-phone
#   make device    手表真机目标编译（验证签名前能否编过）
#   make gen       重新生成 .xcodeproj（改了 project.yml 之后必做）
#   make clean     清掉所有构建产物

SHELL := /bin/bash
BUNDLE_ID := com.kakaqiang.athos.phone.watchkitapp
SIM_UDID := $(shell xcrun simctl list devices booted 2>/dev/null | grep -i watch | grep Booted | head -1 | sed -E "s/.*\(([0-9A-F-]{36})\).*/\1/")

.PHONY: help promises link phone review audio icon doctor gate gen sim run export pull-phone device clean

help:
	@grep -E "^#   make " Makefile | sed "s/^# \{0,1\}//"

# 承诺引擎：纯 Swift，不依赖 Xcode 工程和模拟器
# Transport 也一起编：账本快照的编解码在那儿，少了它编不过
promises:
	@mkdir -p build-tools
	swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Tests/promises/main.swift -o build-tools/promisecheck
	@./build-tools/promisecheck

link:
	@bash tools/link-test.sh

phone: gen
	@bash tools/build-phone.sh

review: gen
	@bash tools/build-phone.sh --review

# 录音页：同步总览 + 月历 + 当日列表
audio: gen
	@bash tools/build-phone.sh --audio

# 图标：预览图出到 docs/icons，同时写进两端 Assets.xcassets
# 改了 tools/make-icon.swift 里的几何参数后必须重跑，否则工程里还是旧图
icon:
	@swift tools/make-icon.swift docs/icons .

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
