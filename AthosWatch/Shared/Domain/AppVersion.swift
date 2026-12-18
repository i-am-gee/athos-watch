import Foundation

/// 手机端与手表端共用的版本号——**唯一来源**。
///
/// 为什么只放一份：两个 App 编的是同一个 `Shared` 目录，所以界面上的
/// `AppVersion.display` 天然双端一致，不会出现「手机一个版本、手表另一个版本」。
///
/// 版本号规则（`HHssyyMMdd`，纯逻辑在 `VersionStamp.swift`）：
///   - `HH`：生成版本时的小时（24 小时制，00–23）；
///   - `ss`：该小时内的版本序号（00–99）：该小时第一版为 `00`，第二版 `01`、第三版 `02`……
///     跨到下个小时重新从 `00` 开始；同一小时超过 100 个版本会抛错，不自动进位污染小时位；
///   - `yyMMdd`：两位年 + 两位月 + 两位日。
///   示例：`0900261217` = 2026-12-17 09 时的第一版；`0901261217` = 同小时第二版。
///   新版本值由 `VersionStampGenerator.next(at:issued:)` / `next(at:previous:)` 生成。
///
/// 发版规矩（**任意一端有改动都要做**）：
///   1. 用 `VersionStampGenerator.next(at:previous:)` 算出新版本号，改这里的 `current`；
///   2. 改 `project.yml` 里 `settings.base.MARKETING_VERSION` 为同一个字符串
///      （两端 Info.plist 的 `CFBundleShortVersionString` 由它生成，系统设置里
///      显示的 App 版本也读它）；
///   3. `make gen`（或 `make phone` / `make device`）重新生成两端 Info.plist。
///   忘了第 2 步没关系：`make promises` 会直接断言两者相等，红了就是提醒。
public enum AppVersion {

    /// 与 `project.yml` → `settings.base.MARKETING_VERSION` 一致
    /// （2026-12-18 09时 该小时第一版：切 Tab 卡顿修复——AudioLibrary.reload() 按文件/sidecar 大小与
    /// 修改时间缓存元数据与摘要，内容未变不再发布 items；视图 onAppear 不再清空重扫；
    /// TopicStore.focus 调度异步化并缓存已确认新鲜的日期；界面简化——设置入口只在话题页、
    /// 提示合并为一张同步状态卡、移除 24 小时活动柱与重复的长期记忆/版本号提示，
    /// 长期记忆并入复盘「全部记忆」；录音详情新增「分享语音」临时副本导出分享）
    public static let current = "0900261218"

    /// 界面展示用：`v1701261217`
    public static var display: String { VersionStampGenerator.display(stamp) }

    /// 解析后的当前版本号（格式非法时为 `nil`，测试会断言不为空）
    static var stamp: VersionStamp {
        guard let stamp = VersionStamp(value: current) else {
            preconditionFailure("AppVersion.current 不是合法的 HHssyyMMdd 版本号：\(current)")
        }
        return stamp
    }
}
