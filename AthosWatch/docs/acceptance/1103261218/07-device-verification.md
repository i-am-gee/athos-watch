# 07 设备与截图验证（1103261218）

## 1. 模拟器环境

- iPhone 17e 模拟器：iOS 27.2，UDID `D5F1D7B5-4AC7-4C29-87DC-7BAFF79B4A9A`，逻辑宽约 402pt，浅色 + 深色，默认字号。
- Apple Watch 模拟器：`Athos Watch 46mm` / `Apple Watch Series 12 (42mm)`（仅用于 `AthosWatch` scheme 编译验证）。
- 安装包：`build-phone-sim/Build/Products/Debug-iphonesimulator/Athos.app`（`com.kakaqiang.athos.phone`），版本 `1103261218`。

## 2. 模拟器截图清单（`docs/acceptance/screenshots/1103261218/`）

| 文件 | 场景 / 启动参数 | 验证点 |
|---|---|---|
| `01-topic-home.png` | `-seedTopicDemo -seedDemo` | 话题页首屏：标题/副标题、单告警图标、看漫画、摘要药丸、周密度条（18 日 3 个话题）、话题卡三入口（回听话题/分享语音/分享文字稿）、待办 2 项、原话折叠；无设置齿轮 |
| `02-topic-expanded.png` | `+ -expandFirstTopic` | 展开原话（含收起/多选分享） |
| `03-promises.png` | `-showPromises` | 承诺页（演示模式无本机投影区） |
| `04-audio-library.png` | `-showAudio` | 录音页右上角刷新 + 设置双按钮、月历 |
| `05-review-comic.png` | `-showReview -reloadComic` | 复盘页每日漫画（演示数据 4 格新版视觉） |
| `06-settings.png` | `-showSettings` | 独立设置页：录音与转写/识别优化/本机语义模型/记忆与承诺… |
| `07-issue-center.png` | `-openIssues` | 问题中心：单条提醒（补充提示）、查看运行日志 |
| `08-log.png` | `-openLog` | 运行日志页（筛选 chip + 空态） |
| `09-month-calendar.png` | `-openMonthCalendar` | 话题日历热力月历：密度 0–5 色阶、选中日、图例、回到今天 |
| `10-topic-share.png` | `-openFirstShare` | 演示数据无音频时的拦截提示（功能限制，非崩溃） |
| `11-transcript-preview.png` | `-openFirstTranscript` | 文字稿预览：整理稿/原始转写切换、分节（内容摘要/主要内容/后续事项）、复制/分享/存为文本 |
| `12-edit-action.png` | `-editFirstAction` | 待办编辑：保存/保存并加入承诺/删除待办 |
| `14-topic-home-dark.png` | 深色模式 + 默认参数 | 话题首屏深色适配正常 |
| `15-comic-dark.png` | 深色模式 + `-showReview -reloadComic` | 漫画页深色外壳 |
| `16-topic-home-large-text.png` | `accessibility-extra-large` | 布局无截断（但固定字号未随辅助字号放大，见 08） |
| `comic-1-panel.png`～`comic-4-panels.png` | `make comicrender`（macOS 离屏 1080×1440） | 1/2/3/4 格真实规划 + 真实 ComicPage 成图；4 格姿态 3 种、景别 3 种、构图相邻变化；无文字遮挡/气泡溢出 |

## 3. 本轮演示数据未能覆盖的 UI 场景

`-seedTopicDemo` 按设计为只读预览（禁止写入 `CommandOutbox`、禁止编辑待办、无录音文件），以下场景需要真实录音数据或真机：

- 点击「加入承诺」后的 toast（「已加入承诺 · 手表连接后自动同步」/「已加入承诺 · 同步中」）以及承诺页「本机已加入」投影区；
- 话题语音切片面板的「生成中 / 可试听 / 分享语音 / 按句子挑选」；
- 文字稿复制/系统分享/存为文本的实际操作。

这些逻辑已由 `projectioncheck`、`outboxcheck`、`topicclipcheck`、`mediacheck`、`transcriptsharecheck` 覆盖。

## 4. 真机状态（未部署本轮版本）

- `luna` iPhone 15 Pro Max（`00008130-001211900EF8001C`）：当前安装版本 `0003261218`，未安装 `1103261218`。
- 阻塞原因：描述文件已过期，且 Xcode 无登录 Apple ID（`No Accounts`），无法重新签名安装；此前已告知用户需续期/登录后由用户或后续操作推送。
- 手表真机 `Luna的Apple Watch`（Series 8）：未本轮部署。
- 因此以下 D 类验收均标记为**未验证**：真机微信接收并播放切片音频、相册保存与拒绝权限、飞行模式/离线后恢复自动同步、换表/只读真实链路、本地反馈 P95 性能实测、真机 VoiceOver/动态字号。
