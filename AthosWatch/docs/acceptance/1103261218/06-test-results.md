# 06 测试结果（1103261218）

执行环境：macOS（arm64，Xcode 27.2 / iOS 27.2 SDK），2026-12-18。

## 1. 回归入口与结果

| 命令 | 内容 | 结果 |
|---|---|---|
| `make promises` | 承诺引擎（时间解析/改期合并/窗口去重/版本断言） | 通过 316 项 |
| `make topiccheck` | 话题时间线/校验/待办证据/快照 | 通过 176 项 |
| `make clipcheck` | 语音裁剪纯逻辑 | 通过 36 项 |
| `make actioncheck` | 待办覆盖层（真实 `ActionEditStore`） | 通过 38 项 |
| `make comiccheck` | 每日漫画（确定性/来源/优先级/模板 3/策略，含本轮 +7） | 通过 90 项 |
| `make outboxcheck` | 真实 `CommandOutbox` + `ActionEditStore` | 通过 45 项 |
| `make commandcheck` | 协议与手表账本 | 通过 59 项 |
| `make projectioncheck`（新增） | 本地承诺投影/状态/去重/resolved 让位 | 通过 30 项 |
| `make issuecheck`（新增） | 活跃问题推导/排序/日志解析/保留策略/脱敏 | 通过 42 项 |
| `make densitycheck`（新增） | 密度分级/状态/周与月日期范围/时区 | 通过 28 项 |
| `make topicclipcheck`（新增） | 切片键/清单一致性/SHA-256/预算淘汰 | 通过 28 项 |
| `make transcriptsharecheck`（新增） | 整理稿/原始转写/32 组语料/10 组长文本 | 通过 47 项 |
| `make mediacheck`（新增，macOS AVFoundation） | 合成 440/660/880Hz 真实导出 + PCM 频谱判定 + 来源冻结拦截 | 通过 23 项 |
| `make watchcheck` | 手表端纯逻辑 | 通过 202 项 |
| `make segmentcheck` | 录音写入层（真实 AVAudioFile） | 通过 73 项 |
| `make enginecheck` | 录音引擎会话隔离与保存失败注入 | 通过 14 项 |
| `make gate` | 手表门控/功耗/时长格式/切片边界 | 通过（算法数值自检，不计入断言项） |

合计：**1247 项断言全部通过，失败 0 项**（上轮 1040；本轮新增/增量：comic +9、projection 30、issue 42、density 28、topicclip 28、transcriptshare 47、media 23）。

命令：`for t in promises topiccheck clipcheck actioncheck comiccheck outboxcheck commandcheck projectioncheck issuecheck densitycheck topicclipcheck transcriptsharecheck mediacheck watchcheck segmentcheck enginecheck gate; do make $t; done`（全部 EXIT=0）。

## 2. 真实媒体导出测试（`make mediacheck` 23 项）

- 合成源：A=0–2s 440Hz + 2–4s 660Hz（m4a/AAC）；B=2s 880Hz；C=2s 660Hz。
- 计划 A[0–1]+C[0–1]（跳过 B）：真实 `AVMutableComposition` + `AVAssetExportSession` 导出，`AVAssetReader` 解码 PCM，主导频率判定：440Hz（比值 >4）→ 660Hz；880Hz 泄漏能量 < 5%；实际时长 2.00s。
- 交错来源 A[0–1]、B[0–1]、A[2.5–3.5]：实际输出 440 → 880 → 660Hz，时长 3.00s，验证「按句子顺序、同文件偏移正确」。
- 同文件重叠 [0–1]+[0.5–1.5] 合并为 1.5s。
- 故障注入：导出完成前最新来源被替换 → `sourceChanged("A")` 且无半成品残留；导出后版本变化 `revalidate` 拦截；未校验转写计划不可导出且 `freezeSources` 纵深拒绝 `unverifiedTranscript`；摘要不一致拒绝 `sourceChanged`。

## 3. 文字稿质量（`make transcriptsharecheck` 47 项）

- 32 组合成语料：数字/金额/日期/否定/术语/混排/重复标点/空白异常/重复表达，整理文本符合预期 32/32，关键事实保护 32/32，来源追溯（`sourceSentenceIDs`+`sourceText` 逐字）32/32。
- 10 组长文本（57–69 字）整理前后对照：事实保留 10/10；无多余空格、中文间无异常空格、句末规范、长度不膨胀 10/10（原始/整理文本见 `transcript-quality-samples.md`）。
- `TranscriptMerge`：窗口重叠重复去重、重叠外新内容保留、不同时间真实重复发言保留。
- 整理稿与原始转写分离：原始转写逐字保留、整理稿正文事实词全部来自原文集合。

## 4. 漫画离屏成图（`make comicrender`）

真实 `DailyComicPlanner` + 真实 `ComicCanvasView/ComicPage` 通过 `ImageRenderer` 输出 1080×1440 PNG：

- `comic-1-panel.png`：1 格（待整理简版）——presenting / wide / centered
- `comic-2-panels.png`：2 格——leaning→thinking / wide→medium / leftFocus→rightFocus
- `comic-3-panels.png`：3 格——leaning→thinking→stretching / wide→medium→detail / leftFocus→rightFocus→diagonal
- `comic-4-panels.png`：4 格——leaning→takingNotes→striding→leaning / wide→medium→closeUp→wide / leftFocus→rightFocus→diagonal→centered

人工检查成图：1/2/3/4 格均无文字遮挡、无气泡溢出；4 格含 ≥3 种姿态（3 种）、≥3 种景别（3 种）、相邻构图不同。

## 5. 双端构建

| 目标 | 命令摘要 | 结果 |
|---|---|---|
| iOS 模拟器 `AthosPhone` | `xcodebuild -project AthosWatch.xcodeproj -scheme AthosPhone -configuration Debug -destination 'platform=iOS Simulator,id=D5F1D7B5-4AC7-4C29-87DC-7BAFF79B4A9A' -derivedDataPath build-phone-sim ... build` | `** BUILD SUCCEEDED **`（EXIT=0）；App 内 `AppVersion.display` / `Info.plist` 均为 `1103261218` |
| watchOS 模拟器 `AthosWatch` | `xcodebuild -project AthosWatch.xcodeproj -scheme AthosWatch -configuration Debug -destination 'platform=watchOS Simulator,id=6F262FC7-5344-4F8A-91F0-EACEF8EC84FD' -derivedDataPath build-watch-sim ... build` | `** BUILD SUCCEEDED **`（EXIT=0） |

## 6. 未自动化 / 未执行（不作为通过依据）

- 真机（iPhone 15 Pro Max `luna`）：新版本未安装（描述文件过期且 Xcode 无登录账号）；微信真实接收/播放、相册权限拒绝、飞行模式/离线恢复、换表真机未验证。
- 演示数据无录音文件：`-openFirstShare` 只截到「演示数据没有对应录音文件」拦截提示；话题切片面板的实际导出/分享 UI 交互未在模拟器手工点击验证（依赖 `mediacheck` 与 `topicclipcheck`）。
- 一键加入承诺的成功 toast 与承诺页本机投影区在模拟器截图中未出现（演示模式按设计禁止写入）。
- 无障碍大字号下内容未随辅助字号放大（全 App 固定字号，见 08）。
