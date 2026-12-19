# 自动化回归结果（版本 0807261219）

执行环境：macOS 主机（arm64，Xcode 27.2 / iOS 27.2 SDK），命令均在 `AthosWatch/` 运行，2026-12-19。
版本历程：`1000261218` → `1100261218` → `1101261218` → `1102261218` → `1103261218` → `0800261219` → `0801261219` → `0802261219` → `0803261219` → **`0807261219`（本表）**。

| 命令 | 结果（0807261219） | 变化 |
|---|---|---|
| `make promises` | exit 0，316 项全部通过 | 沿用 |
| `make topiccheck` | exit 0，176 项全部通过 | 沿用 |
| `make clipcheck` | exit 0，36 项全部通过 | 沿用 |
| `make actioncheck` | exit 0，46 项全部通过 | 40 → 46（R05 保留标记/手动新增、R01 隔离路径） |
| `make comiccheck` | exit 0，108 项全部通过 | 90 → 108（上轮整改补充） |
| `make outboxcheck` | exit 0，68 项全部通过 | 54 → 68（R07 发送前核对/连续写盘失败注入/来源缺失终止/启动核对回退保终态） |
| `make commandcheck` | exit 0，59 项全部通过 | 沿用 |
| `make projectioncheck` | exit 0，38 项全部通过 | 沿用 |
| `make issuecheck` | exit 0，54 项全部通过 | 42 → 54 |
| `make densitycheck` | exit 0，32 项全部通过 | 28 → 32 |
| `make feedcheck`（新增） | exit 0，24 项全部通过 | 新增（按天分组/排序/7 天分页/追加/定位补齐/话题倒序/22 天连续追加） |
| `make topicclipcheck` | exit 0，41 项全部通过 | 28 → 41 |
| `make coordinatorcheck` | exit 0，21 项全部通过 | 新增（上轮整改） |
| `make transcriptsharecheck` | exit 0，55 项全部通过 | 47 → 55 |
| `make mediacheck` | exit 0，真实媒体导出 23 项全部通过 | 沿用 |
| `make watchcheck` | exit 0，202 项全部通过 | 沿用 |
| `make segmentcheck` | exit 0，73 项全部通过 | 沿用 |
| `make enginecheck` | exit 0，14 项全部通过 | 沿用 |
| `make gate` | exit 0，门控/功耗/时长格式/切片边界全部通过 | 沿用（不计断言项） |
| `make comicrender` | exit 0，4 张离屏成图（1/2/3/4 格） | 沿用 |

合计：**18 个计项目标共 1386 项断言全部通过，失败 0 项**（上版 1247 项；本轮新增 feed +24、action +8、outbox +16、projection +8 等；复核整改后较 1358 再 +28：action +6、outbox +14、projection +8）。

本轮新增测试说明：

- `Tests/feed/main.swift`（20）：按天分组（10 天、天新→旧、天内排序）、默认 7 天、limit 0/超限、`hasMore`、`nextLimit`（7→10、7→20、0→3、14→14）、`limitToInclude`（第 1 页内→7、第 8 天→14、不存在→nil、minimum 14→14）、`TopicTimelineOrder.newestFirst` 排序与空数组。

未纳入自动化的部分（详见 `docs/acceptance/0807261219/08-known-issues.md`）：

- 真机部署（`luna` 当前 `1103261218`，本轮 `0807261219` 未推送）、手表真机版本核对。
- SwiftUI 交互（折叠展开、菜单、弹层、滚轮选择器）由模拟器截图 + 编译覆盖，无 UI 自动化点击。
- 复盘页性能无量化采样；绿色对勾/录音空态/承诺页多页追加无单独截图。
- 隔离演示 `localPendingFailed` 已按 R01/R07 加固并在模拟器复测 `waiting`，真机未复验。
