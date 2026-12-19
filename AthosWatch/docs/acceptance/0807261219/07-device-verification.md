# 07 设备与截图验证（0807261219）

## 1. 模拟器环境

- iPhone 17e 模拟器：iOS 27.2，UDID `D5F1D7B5-4AC7-4C29-87DC-7BAFF79B4A9A`。
- 安装包：`build-phone-sim/Build/Products/Debug-iphonesimulator/Athos.app`，版本 `0807261219`，`xcrun simctl install` 成功（Info.plist 核对 `CFBundleShortVersionString = 0807261219`）。
- 复核 R01 隔离验证：向正式 `Documents/topic-action-overrides-v1.json` 写入标记文件后以 `-isolatedDemo` 启动，正式文件 mtime/size 保持 `1797643629 / 389` 不变；隔离弹层显示「本机已加入 1」，隔离队列保持 `waiting`（`note: 已加入 · 仅本机（隔离演示）`），测试后已清理标记文件并恢复隔离数据。
- 模拟器数据：向应用容器 `Documents/Received` 注入 20 条合成录音（12 天，2026-12-07 ～ 2026-12-19；`ffmpeg` 生成 1s AAC `.m4a` + sidecar `.json` + `Documents/transcripts.json`，长文本 ≥3 行用于验证折叠）；承诺/话题页用 `-seedDemo -seedTopicDemo -isolatedDemo` 演示数据。

## 2. 截图清单（`docs/acceptance/screenshots/0807261219/`）

| 文件 | 启动参数 | 验证点 |
|---|---|---|
| `01-audio-feed-7days.png` | `-showAudio` | 录音页顶部日期条折叠为单行、双按钮（刷新/设置）；按天分组最新→最早（12/19、12/18、12/17、12/16、12/14…），天内 08:32 在 08:10 之前；每段 2 行摘要 |
| `02-audio-detail-collapsed-actions.png` | `-showAudio -openFirstAudio` | 录音详情：转写默认 2 行 + 「展开全文」；图形按钮 分享/话题/重转/提醒/删除 全部在第一屏 |
| `03-audio-calendar-expanded.png` | `-showAudio -openCalendar` | 顶部日期条「收起」状态 + 展开的月历（有录音日期带圆点、选中 19 日） |
| `04-audio-feed-end-paging.png` | `-showAudio -scrollFeedToEnd` | 连续滚到底：7 天首屏经页脚自动追加后显示全部 12 天（最小 12/7），证明分页追加逻辑生效 |
| `05-promises-topbar-watch-badge.png` | `-showPromises -seedDemo -seedTopicDemo -isolatedDemo` | 承诺页顶部：标题 + 筛选 Menu + 右上角 `applewatch` 图标（徽标 1）；按天最新→最早分组展示承诺卡片 |
| `06-promises-local-sheet.png` | 同上 `+ -showLocalSheet` | 本机加入记录弹层：需要处理 1，含查看来源/重新加入/清理记录 |
| `07-topics-newest-first-yellow-issue.png` | `-seedTopicDemo -isolatedDemo` | 话题页：19:05 话题排在 14:20 之前（最新到最早）；右上角黄色告警三角 |
| `08-topic-edit-date-box.png` | `-seedTopicDemo -isolatedDemo -editFirstAction` | 编辑待办：截止时间变为日期框按钮「选择日期与时间」+ 图标；保留日期提示输入框与保存/保存并加入承诺/删除 |
| `09-topic-edit-date-picker.png` | 同上 `+ -showDatePicker` | 点击日期框弹出日期与时间滚轮选择器（12月/日/星期/时/分，取消/确定） |
| `10-review-cached-comic.png` | `-seedTopicDemo -isolatedDemo -showReview` | 复盘页：位图漫画完整显示（1080×1440 比例）、日期条与看漫画入口正常 |
| `11-promise-calendar-expanded.png` | `-showPromises -seedDemo -seedTopicDemo -isolatedDemo -openPromiseCalendar` | 承诺页折叠日期条展开月历 |
| `12-promise-pick-day15.png` | 同上 `-promisePickDay 15` | 月历选 15 日：定位当月 15 日并收起月历，底部显示无更早记录提示 |
| `13-local-sheet-after-rejoin-restarts.png` | `-showPromises -seedDemo -seedTopicDemo -isolatedDemo -showLocalSheet` | 隔离演示连续重启后弹层仍显示「本机已加入 1」（队列 `waiting`，无 `localPendingFailed`） |
| `comic-1-panel.png` ～ `comic-4-panels.png` | `make comicrender` | 1/2/3/4 格离屏成图正常 |

## 3. 真机状态

- `luna`（iPhone 15 Pro Max，`00008130-001211900EF8001C`）：当前已安装版本 `1103261218`（上一轮由用户登录 Xcode 后成功推送）；本轮 `0807261219` 尚未推送（需构建真机包 + `devicectl device install app`，待用户授权）。
- 手表 `Luna的Apple Watch`（`00008301-8880B0CE22D3C02E`）：`devicectl` 蓝牙查询超时（`RemotePairingError 1007/1034`），版本未能核对；已告知用户将手表放充电器靠近手机自动同步，或用 Xcode `AthosWatch` Scheme ⌘R。
- 真机功能场景（微信真实接收/播放切片、相册权限拒绝、离线恢复、换表、P95、VoiceOver）仍标注**未验证**。
