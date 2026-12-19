import Foundation

/// 手表端统一文案与日期格式。
/// 规则：除 Athos、iPhone、版本号与必要品牌表达外，全部使用简体中文。
enum WatchCopy {

    // MARK: 品牌
    static let brandMeaning = "帮你整理日常，\n理解自己。"
    static let appName = "Athos"

    // MARK: 首页与录音
    static let startRecording = "开始录音"
    static let stopRecording = "停止录音"
    static let startingRecording = "正在开启麦克风"
    static let listening = "监听中"
    static let recording = "录音中"
    static let interrupted = "录音已中断"
    static let interruptedHint = "停止后可重新开始录音"
    static let listeningFirstHint = "听到人声时记录"
    static let noSpeechListening = "还没听到人声\n靠近一点说"
    static let savedTitle = "录音已保存"
    static let noSpeechResultTitle = "没有录到人声"
    static let noSpeechResultMessage = "请检查麦克风或靠近一点说"

    static let recordingIntroTitle = "记录日常对话"
    static let recordingIntroBody = "听到人声时，Athos 会保存录音，并发送到 iPhone 转写，再帮你整理承诺。\n\n录音前，请先征得在场人的同意。"
    static let introContinue = "继续"
    static let introCancel = "暂不录音"

    // MARK: 导航
    static let promises = "答应了什么"
    static let review = "每日漫画"
    static let syncAndLibrary = "同步与录音"
    static let promisesSubtitle = "记录对话，整理承诺"
    static let reviewSubtitle = "每天一张，从对话画出来"
    static let library = "手表上的录音"
    static let promiseDetail = "承诺详情"
    static let segmentDetail = "录音详情"
    static let backToRecording = "返回录音控制"

    // MARK: 错误标题
    static let errorMicTitle = "无法使用麦克风"
    static let errorStartTitle = "无法开始录音"
    static let errorInterruptedTitle = "录音已中断"
    static let errorSaveTitle = "录音保存失败"
    static let errorPartialSaveTitle = "部分录音未保存"
    static let errorAcknowledge = "知道了"
    static let errorRetry = "重试"

    static let actionFailure = "更改未保存，请重试。"
    static let promiseHandled = "这条承诺已处理"
    static let saveFailureMessage = "录音保存失败：未能写入录音文件。"
    static let readOnlyNotice = "承诺记录暂时只读，原有文件已保留。"
    static let transcriptSaveFailure = "转写暂未保存，等待手机重发。"

    // MARK: 承诺
    static let activeSection = "接下来"
    static let complete = "完成"
    static let notMine = "不是我答应的"
    static let detailDueTitle = "截止时间"
    static let detailUtteranceTitle = "当时说的是"
    /// 手表端不保留可回听的音频副本：明确引导到 iPhone 上回听（P2-03）。
    static let detailListenOnPhone = "回听原话请在 iPhone 上打开这条承诺。"
    static let detailNoDue = "没定时间"
    static let detailStatusActive = "接下来"

    static let confirmDismissTitle = "移除这条承诺？"
    static let confirmDismissMessage = "将从承诺列表中移除，录音和原话会保留。"
    static let cancel = "取消"
    static let remove = "移除"

    static let feedbackCompleted = "已完成"
    static let feedbackRemoved = "已移除"

    // MARK: 复盘（每日漫画引导）
    /// 手表端不生成漫画，也不展示任何统计数字：只引导到 iPhone 上查看当天漫画。
    static let reviewGuideTitle = "每日一张漫画"
    static let reviewGuideMessage = "在 iPhone 的 Athos 里，每一天的录音会画成一张漫画。"
    static let reviewGuideFooter = "手表上没有统计数字，也不做排名。"
    /// 手机「加入承诺」手动创建出来的承诺，在手表上标注来源。
    static let manualBadge = "手动加入"

    // MARK: 同步与录音
    static let syncNow = "立即同步"
    static let syncChecking = "正在检查待发送录音"
    static let syncPhoneConnected = "手机已连接"
    static let syncPhoneOffline = "手机暂不可达"
    static let syncPreparing = "正在准备同步"
    static let syncNoPending = "暂无待发送录音"
    static let syncAutoHint = "恢复连接后自动发送"
    static let syncReceiptLanded = "手机已接收录音"
    static let syncReceiptKept = "手机已接收，本地保留"
    static let syncReceiptMismatch = "接收核验失败，已保留原件"
    static let syncPurgeFailed = "清理失败，保留本地原件"
    static let syncTranscriptPartial = "已收到部分转写"
    static let syncTranscriptFull = "这段转写已完成"
    static let syncTranscriptLegacy = "已收到转写"
    static let libraryEmptyTitle = "手表上暂无录音"
    static let libraryEmptyMessage = "手机接收并核验后，手表上的录音可能已自动清理。"
    static let libraryEmptyRecordingTitle = "正在录音"
    static let libraryEmptyRecordingMessage = "录音中的片段暂不显示，保存后可在这里查看。"
    static let libraryFooter = "手机核验接收后可自动清理本地录音"
    static let libraryDamaged = "文件损坏"

    // MARK: 录音详情
    static let play = "试听"
    static let stopPlay = "停止试听"
    static let deleteRecording = "删除录音"
    static let deleteConfirmTitle = "删除这段录音？"
    static let deleteConfirmMessage = "如果手机尚未收到，删除后可能无法恢复。"
    static let delete = "删除"
    static let playBlockedWhileRecording = "停止录音后可试听"
    static let deleteBlockedWhileWriting = "这段录音还在写入，结束后才能删除"
    static let damagedCannotPlay = "文件损坏，无法试听。"
    static let playFailed = "暂时无法播放这段录音。"
    static let deleteFailed = "录音未删除，请重试。"

    // MARK: 空态
    static let emptyNoPromiseTitle = "还没有记录"
    static let emptyNoPromiseMessage = "录音后，Athos 会自动记下明确答应的事。"
    static let emptyPendingTitle = "录音还在手表上"
    static let emptyWaitingTitle = "等待转写"
    static let emptyWaitingMessage = "转写完成后会自动整理承诺。"
    static let emptyPartialTitle = "已收到部分转写"
    static let emptyPartialMessage = "更多内容仍在处理中。"
    static let emptyNoFoundTitle = "这段没有发现明确承诺"
    static let emptyNoFoundMessage = "录音和原话已保留。"
    static let emptyAllDoneTitle = "暂时没有待办"
    static let emptyAllDoneMessage = "已完成的承诺可在复盘中查看。"
    static let emptyOfflineTitle = "手机暂不可达"
    static let emptyOfflineMessage = "你可以继续录音，稍后同步。"
    static let emptyUnknownTitle = "暂时没有待处理的承诺"
    static let emptyUnknownMessage = "录音由 iPhone 转写，收到后会在这里整理。"

    // MARK: - 截止时间

    /// 手表屏幕放不下「10月17日 周五 18:00」，只保留能做决定的信息；
    /// 纯日期（`ChineseDueParser` 补成当日 23:59:59）说成「周五前」；
    /// 明确的 23:59（秒为 0）必须保留时刻（P2-02）。日期计算统一按上海时区。
    static func dueText(_ due: Date?, now: Date = Date(), calendar: Calendar = WatchCopy.shanghaiCalendar) -> String {
        guard let due else { return detailNoDue }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: due)
        let dayOnly = parts.hour == 23 && parts.minute == 59 && parts.second == 59
        let suffix = dayOnly ? "前" : ""
        let clock = dayOnly ? "" : " " + hourMinute.string(from: due)

        // 日期差一律相对传入的 `now` 计算，不能用 `isDateInToday/ Tomorrow`：
        // 后者读系统时钟，传入基准日（测试、预览、渲染快照）时会在跨零点后漂移。
        let today = calendar.startOfDay(for: now)
        let dueDay = calendar.startOfDay(for: due)
        let days = calendar.dateComponents([.day], from: today, to: dueDay).day ?? 0
        if days == 0 {
            return dayOnly ? "今天" : "今天" + clock
        }
        if days == 1 {
            return "明天" + suffix + clock
        }
        if days > 1 && days < 7 {
            return weekday.string(from: due) + suffix + clock
        }
        return monthDay.string(from: due) + suffix + clock
    }

    // MARK: - 时间与时长

    /// 00:05 / 01:23:45（等宽数字由调用处 `.monospacedDigit()` 保证）
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// AOD / 分钟级时长：不到 1 分钟 / N 分钟 / H 小时 M 分钟。
    static func aodDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "不到 1 分钟" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
    }

    /// 录音列表：今天 14:30 / 昨天 11:12 / 12月15日 14:30
    static func timeOfDay(_ date: Date, now: Date = Date(), calendar: Calendar = WatchCopy.shanghaiCalendar) -> String {
        let days = calendar.dateComponents([.day],
                                           from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        if days == 0 { return "今天 " + hourMinute.string(from: date) }
        if days == -1 { return "昨天 " + hourMinute.string(from: date) }
        return monthDay.string(from: date) + " " + hourMinute.string(from: date)
    }

    static func bytes(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.1f MB", kb / 1024)
    }

    /// 周复盘周期：12月14日—12月20日（按上海时区，与 WeeklyReview.compute 一致）
    static func weekRange(weekStart: Date, weekEnd: Date) -> String {
        let calendar = shanghaiCalendar
        let lastDay = calendar.date(byAdding: .day, value: -1, to: weekEnd) ?? weekEnd
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M月d日"
        return "\(formatter.string(from: weekStart))—\(formatter.string(from: lastDay))"
    }

    /// 与 `ChineseDueParser` / `WeeklyReview` 一致的上海时区，避免设备时区不同造成「今天」错位。
    static let shanghaiTimeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

    static var shanghaiCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghaiTimeZone
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        return calendar
    }

    private static let hourMinute: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = shanghaiTimeZone
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let weekday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = shanghaiTimeZone
        formatter.dateFormat = "EEEE"
        return formatter
    }()

    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = shanghaiTimeZone
        formatter.dateFormat = "M月d日"
        return formatter
    }()
}
