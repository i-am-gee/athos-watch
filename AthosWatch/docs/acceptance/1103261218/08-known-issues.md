# 08 已知问题与未验证项（1103261218）

## 未验证（环境限制，不作为通过依据）

1. **真机部署**：iPhone 15 Pro Max `luna` 描述文件过期且 Xcode 无登录账号，`1103261218` 未安装到真机/真表；所有 D 类人工场景未执行。
2. **真实微信分享**：需真机安装微信接收并播放切片 `.m4a` / `.txt`；当前仅有系统 `ShareSheet` 代码路径与 `mediacheck` 产物验证。
3. **相册保存/权限拒绝**：漫画保存相册未在真机测试。
4. **离线/换表/只读真实链路**：由 `outboxcheck`/`commandcheck` 使用真实 `CommandOutbox`/`WatchLedger` 与故障注入覆盖，未上真机交叉验证。
5. **本地反馈 P95 ≤300ms**：未在真机采样计时。

## 部分验证 / 已知限制

1. **演示模式只读**：`-seedTopicDemo` 禁止写队列与编辑，因此「点击加入承诺成功反馈」「话题语音分享面板」无法在模拟器截图中展示，仅有逻辑测试与真实媒体测试证据。
2. **应用内大字体未随辅助字号缩放**：全 App 主要使用固定 `.font(.system(size:))`，在 `accessibility-extra-large` 下布局不截断（`16-topic-home-large-text.png`）但字体不放大，VoiceOver 依赖显式 `accessibilityLabel`。属于既有设计限制，本轮未做全量动态字号适配（P2/P3）。
3. **减少动态效果**未做专项截图验证。
4. **日志隐私为兜底式收敛**：`LinkLog.write` 写入前强制脱敏路径/UUID/长 hex/常见文件名，并移除了 `WhisperTranscription` 中的识别文本样本；其余历史调试日志调用未逐一重构为结构化字段，若调用方拼接了未匹配规则的自由文本（如自定义错误 `localizedDescription` 中的非路径文本），仍可能落盘，需后续逐点收敛。
5. **文字稿质量提升范围**：仅整理稿展示层确定性清理（空格/重复标点/句末标点）与事实保护、来源追溯、分节；**未修改 ASR 识别模型/术语提示**，错字漏字不会因此减少。
6. **`AudioClipExporter` 真实媒体验证在 macOS 命令行执行**：验证了 `AVMutableComposition`+`AVAssetExportSession(M4A)`+`AVAssetReader` 全链路与频率正确性，未在 iOS 真机跑同一用例。
7. **`TopicClipCache` 文件时间戳**：`touch` 通过修改 `audio.m4a` 的 modificationDate 作为 LRU 最近访问时间，读取本身不一定会更新元数据（依赖写入/导出后的 touch 调用）；极端情况下 LRU 退化为写入时间顺序，不影响正确性。
8. **`TopicClipCoordinator.prewarm`**：仅在非演示、非失败/整理中且磁盘 ≥500MiB 时触发；命中缓存时未再次 touch。
9. **模拟器截图中 `10-topic-share.png`** 是演示数据无音频的提示，而非分享面板；分享面板 UI 尚未有截图。
10. **模拟器小屏 320–375pt** 未截屏验证（当前设备 402pt）。

## 处理中未提交

- 工作区改动（含上轮 `1102261218` 与本轮 `1103261218`）尚未 `git commit` / `git push`；需用户确认后进行版本提交与推送。
