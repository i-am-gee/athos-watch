import SwiftUI
import WatchConnectivity

/// 「手表连上了没有」这张卡只回答一个具体问题：**现在录的话，音频能不能马上到手机。**
///
/// 它刻意不把状态压成一个布尔值，因为三种「没连上」要用户做的事完全不同：
///
/// | 状态 | 用户该做什么 |
/// |---|---|
/// | 没配对 | 去 iPhone 的 Watch App 配对新表 |
/// | 表上没装 Athos | 去 Watch App 装 |
/// | 配对了、但此刻不可达 | **什么都不用做**——手表 App 不在前台而已 |
///
/// 最后一种如果显示成「未连接」，用户就会去重配对，把一个正常工作的情况
/// 当成故障处理。所以界面上写的是「等它回前台」，不是「连接失败」。
struct LinkStatusCard: View {

    @ObservedObject var link: PhoneLink

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                Spacer()
                if let relative = contactText {
                    Text(relative)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 0) {
                flag("配对", on: link.isPaired)
                divider
                // 用 watchAppPresent 而不是裸的 isWatchAppInstalled：后者在真机
                // 直装（Xcode / devicectl）时会报 false，可手表明明正在传音频。
                flag("手表 App", on: link.watchAppPresent)
                divider
                flag("即时通道", on: link.isReachable)
            }

            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: 文案

    private var title: String {
        switch link.health {
        case .unsupported:     return "此设备不支持手表通道"
        case .activating:      return "正在连接手表…"
        case .notPaired:       return "没有已配对的手表"
        case .watchAppMissing: return "手表上还没装 Athos"
        case .ready:           return "已连接"
        // 不写「未连接」：那会让用户以为要重配对。写全「已配对 · 手表在后台」，
        // 既如实回答了「连上没有」，又当场说明这不是故障。
        case .away:            return "已配对 · 手表在后台"
        }
    }

    private var detail: String {
        switch link.health {
        case .unsupported:
            return "WCSession 在这台设备上不可用，音频无法从手表传过来。"
        case .activating:
            return "正在激活与手表的会话，稍等片刻。"
        case .notPaired:
            return "iPhone 上没有检测到配对的 Apple Watch。打开「Watch」App 配对之后，这里会自动变成已连接。"
        case .watchAppMissing:
            return "手表已经配对，但系统还没报告装了这个 App。如果刚用数据线装过表端 App，这个状态可能滞后——收到它发来的任意数据就会自动纠正。"
        case .ready:
            return "手表就在旁边，音频可以即时传过来。"
        case .away:
            // 这一句是整张卡的重点：后台不可达是常态，不是故障。
            return "配对和安装都正常。手表 App 在后台录音时，系统不会把它标成「可即时送达」，所以这里不显示「已连接」——传输不受影响：每满 10 分钟切一片排队传来，到了会出现在下面的录音列表里。"
        }
    }

    private var tint: Color {
        switch link.health {
        case .ready:                        return .green
        case .away:                         return Theme.accent
        case .notPaired, .watchAppMissing:  return Theme.pending
        case .activating, .unsupported:     return Theme.done
        }
    }

    /// 「最后收到」比「此刻可达」更能说明链路是活的，所以放在右上角常驻。
    private var contactText: String? {
        guard let last = link.lastContactAt else {
            // 说「本次」而不是「从来没有」：Inbox 里可能躺着上次同步的段，
            // 那说明链路曾经是通的。写「从来没收到」会和下面的同步卡打架。
            return link.health == .ready ? nil : "本次还没收到"
        }
        let seconds = Date().timeIntervalSince(last)
        if seconds < 60 { return "刚收到" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前收到" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) 小时前收到" }
        return "\(Int(seconds / 86_400)) 天前收到"
    }

    // MARK: 零件

    private func flag(_ label: String, on: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: on ? "checkmark" : "minus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Color.green : Color.secondary.opacity(0.6))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.15))
            .frame(width: 0.5, height: 26)
    }
}

/// 首页顶部的一行状态。首页是每天看十几次的地方，
/// 给它一整张卡会挤掉真正要看的承诺，所以只留一个点加一句话。
///
/// 刻意不做成按钮：它不可点，就不该有可点的形状。
struct LinkPill: View {

    @ObservedObject var link: PhoneLink

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityLabel("手表连接状态：\(text)")
    }

    /// 单独一行时要能独立成句，所以不写「已连接」两个字就完事。
    private var text: String {
        switch link.health {
        case .ready:                        return "手表已连接，音频可以即时传过来"
        case .away:                         return "手表已配对，App 在后台（录音仍会切片传回来）"
        case .notPaired:                    return "没有已配对的手表"
        case .watchAppMissing:              return "手表上还没装 Athos"
        case .activating:                   return "正在连接手表…"
        case .unsupported:                  return "此设备不支持手表通道"
        }
    }

    private var tint: Color {
        switch link.health {
        case .ready:                        return .green
        case .away:                         return Theme.accent
        case .notPaired, .watchAppMissing:  return Theme.pending
        case .activating, .unsupported:     return Theme.done
        }
    }
}
