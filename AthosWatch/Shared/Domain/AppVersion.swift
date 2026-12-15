import Foundation

/// 手机端与手表端共用的版本号——**唯一来源**。
///
/// 为什么只放一份：两个 App 编的是同一个 `Shared` 目录，所以界面上的
/// `AppVersion.display` 天然双端一致，不会出现「手机 v2.2.5、手表 v2.2.4」。
///
/// 发版规矩（**任意一端有改动都要做**）：
///   1. 改这里的 `current`；
///   2. 改 `project.yml` 里 `settings.base.MARKETING_VERSION` 为同一个字符串
///      （两端 Info.plist 的 `CFBundleShortVersionString` 由它生成，系统设置里
///      显示的 App 版本也读它）；
///   3. `make gen`（或 `make phone` / `make device`）重新生成两端 Info.plist。
///   忘了第 2 步没关系：`make promises` 会直接断言两者相等，红了就是提醒。
public enum AppVersion {

    /// 与 `project.yml` → `settings.base.MARKETING_VERSION` 一致
    public static let current = "2.2.5"

    /// 界面展示用：`v2.2.4`
    public static var display: String { "v\(current)" }
}
