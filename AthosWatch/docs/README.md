# Athos 交付文档总索引

> 适用代码基线：`main @ a5d3de3`
> 应用版本：`0807261219`
> 核对日期：2026-12-19
> 文档性质：当前实现说明（由 `a5d3de3` 源码、`project.yml`、`Makefile` 与既有验收材料静态核对）
> 运行证据：见 [acceptance/0807261219/](acceptance/0807261219/) 与 [acceptance/REPORT.md](acceptance/REPORT.md)

本次交付只新增或重构文档，**未改动业务代码、测试与工程配置，也未重新执行回归或设备验证**。文档改动尚未提交 Git；下文所有计数与验证结论均引用既有验收记录。

---

## 1. 这套文档怎么用

| 文档 | 负责回答 | 建议篇幅 |
|---|---|---:|
| `README.md`（本文） | 从哪里开始读、哪些资料可信、改什么看哪里 | 60–100 行 |
| [PRODUCT.md](PRODUCT.md) | 产品能做什么、支持到什么程度、有哪些边界 | 250–350 行 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 如何实现、数据归谁、哪些约束不能破坏 | 400–550 行 |
| [INTERACTION.md](INTERACTION.md) | 用户如何操作、各状态看到什么、异常如何恢复 | 300–450 行 |

目标：接手 Agent 在 10 分钟内了解产品，在 30 分钟内定位目标功能的实现、数据归属、修改风险与验证入口，无须先通读 1223 行的 `HANDOFF.md`。

### 事实源层级

| 优先级 | 事实来源 | 适用范围 |
|---|---|---|
| P0 | `a5d3de3` 的源码、`project.yml`、`Makefile` | 当前实现、配置、协议、构建入口 |
| P1 | `Tests/`、对应版本验收结果、设备验证记录 | 已覆盖的行为与验证程度 |
| P2 | 本套三份权威文档 | 对上述事实的结构化解释 |
| P3 | [design/](design/)、[diagrams/](diagrams/) | 设计意图、取舍背景（部分图早于当前版本，仅作辅助） |
| P4 | [HANDOFF.md](HANDOFF.md) | 历史问题、调查过程、决策追溯（不保证与当前实现逐条一致） |

**源码可以证明实现了某个分支，但无法单独证明该分支在真机运行正常。** 运行效果以对应环境的验证证据为准；本套文档逐处标注「源码核对 / 自动化回归 / 模拟器验证 / 真机验证 / 协议推断 / 尚未验证」。

### 按任务查阅

| 接手任务 | 优先阅读 |
|---|---|
| 优化录音体验 | PRODUCT §5、§6 P01 → INTERACTION §3–§5、§11 → ARCHITECTURE §5、§6 |
| 优化转写或话题整理 | ARCHITECTURE §7、§8 → PRODUCT §2 非目标与边界 |
| 修改「加入承诺」 | ARCHITECTURE §9 → INTERACTION §9、§10 → `Phone/Data/CommandOutbox.swift` |
| 修改列表或日期交互 | INTERACTION §2、§7、§10、§11 → `Shared/Domain/FeedPaging.swift` |
| 排查换表、丢失、重复同步 | ARCHITECTURE §4、§6、§9、§10、§13 |
| 准备发版 | ARCHITECTURE §14 → acceptance → [DEVICE-CHECKLIST.md](DEVICE-CHECKLIST.md) |

---

## 2. 其余资料定位

- **历史交接**：[HANDOFF.md](HANDOFF.md) 保留旧版命令流水、坑清单、历史版本记录与话题时间线研发记录，属 P4，不作为当前行为依据。
- **验收证据**：[acceptance/REPORT.md](acceptance/REPORT.md) 汇总 `0807261219` 七项需求与多轮整改；[acceptance/0807261219/](acceptance/0807261219/) 含 01 需求至 08 已知问题；[acceptance/regression-results.md](acceptance/regression-results.md) 为最终回归明细；[acceptance/compatibility-matrix.md](acceptance/compatibility-matrix.md) 为兼容与验证矩阵（部分早期段落仍含中间版本计数，以最终结果为准）；[acceptance/screenshots/0807261219/](acceptance/screenshots/0807261219/) 为本轮 13 张模拟器截图与 4 张漫画离屏成图。
- **设备与配对**：[DEVICE-CHECKLIST.md](DEVICE-CHECKLIST.md)、[WATCH-PAIRING.md](WATCH-PAIRING.md) 记录真机安装、配对与人工检查步骤。
- **图示**：[diagrams/](diagrams/) 下四张 SVG 来自早期架构说明，可用于直观理解主链路；通道、字段与状态以 ARCHITECTURE 正文为准。
- **历史设计**：[design/](design/) 为各组件的设计稿与评审记录（含 ASR、话题、承诺提取、手表 v2.4.0、Logo 等），属 P3。
- **其他**：[FEATURES.html](FEATURES.html)、[recording-to-todo.md](recording-to-todo.md)、[ICON-V2.md](ICON-V2.md)、[brand/](brand/) 为历史功能页与品牌资料。

### 验证口径（截至 `0807261219` 交付记录）

- 最终回归：18 个计项目标全部 EXIT=0，合计 **1386 项**（明细见 `acceptance/regression-results.md`）；另有 `make gate` 通过、`make comicrender` 生成 4 张离屏成图。
- 模拟器：`AthosPhone` Debug 构建通过并安装到 iPhone 17e 模拟器（iOS 27.2）；隔离演示（`-isolatedDemo`）核对队列保持 `waiting`、弹层显示「本机已加入 1」。
- 真机：`0807261219` 尚未安装到真机（真机仍为 `1103261218`）；真实微信分享、相册权限、真实离线/换表、提醒事项写入、真表版本与复盘性能量化（P50/P95）均未在本轮执行。

---

## 3. 维护规则

- **一条事实，一个维护位置**：产品能力/非目标 → PRODUCT；模型、协议、状态与事务规则 → ARCHITECTURE；页面、按钮、文案与反馈 → INTERACTION；断言数与构建结果 → acceptance；历史决策 → design / HANDOFF。其他文档以章节引用复用，不重复定义；发现文档与源码不一致时以源码为准并同步修订对应维护位置。
- 不在权威正文追加逐轮工作流水、重复构建日志、中间版本断言数、过期设备状态；不写入密钥、真实录音或转写样本、个人标识、设备唯一标识。
- 代码变更时同步检查：改页面入口/排序/弹层 → INTERACTION；改模型/持久化/协议/回执 → ARCHITECTURE + acceptance 兼容矩阵；改录音删除或恢复规则 → 三份文档与设备检查项；新增测试目标 → ARCHITECTURE §14；完成一轮回归 → acceptance 与本文基线。
- 每份权威文档顶部保留基线块；未来更新时把「代码基线提交」与「纯文档提交」分开记录，避免纯文档提交造成基线循环变化。
