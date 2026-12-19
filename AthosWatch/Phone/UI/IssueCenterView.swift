import SwiftUI

/// 话题页顶栏告警图标展开后的问题中心：列出当前仍需要处理的问题，
/// 每条给出可直接执行的入口，底部可跳转运行日志查看详细记录。
struct IssueCenterView: View {
    @Environment(\.dismiss) private var dismiss

    let issues: [ActiveIssue]
    let onAction: (IssueActionKind) -> Void
    let onOpenLog: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if issues.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(Color.green)
                        Text("当前没有需要处理的问题")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("整理、转写与同步状态正常。需要排查细节时仍可查看运行日志。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            summaryBanner
                            ForEach(issues) { issue in
                                issueCard(issue)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("需要处理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    dismiss()
                    onOpenLog()
                } label: {
                    Label("查看运行日志", systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(Theme.ink)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .background(Theme.page.opacity(0.96))
            }
        }
    }

    private var summaryBanner: some View {
        let critical = issues.filter { $0.severity == .critical }.count
        let warning = issues.count - critical
        return VStack(alignment: .leading, spacing: 4) {
            Text(summaryText(critical: critical, warning: warning))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("问题由当前业务状态实时推导；查看运行日志后，日志类提示视为已读，不再告警。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func summaryText(critical: Int, warning: Int) -> String {
        if critical > 0 && warning > 0 { return "有 \(critical) 项需要处理，另有 \(warning) 项提醒" }
        if critical > 0 { return "有 \(critical) 项需要处理" }
        return "有 \(warning) 项提醒"
    }

    private func issueCard(_ issue: ActiveIssue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: issue.severity == .critical
                      ? "exclamationmark.triangle.fill"
                      : "exclamationmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color(issue.severity))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(issue.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(metaText(issue))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(color(issue.severity))
                }
                Spacer(minLength: 0)
            }
            if let title = issue.actionTitle, let kind = issue.actionKind {
                Button {
                    dismiss()
                    onAction(kind)
                } label: {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color(issue.severity))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(color(issue.severity).opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color(issue.severity).opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(color(issue.severity).opacity(0.14), lineWidth: 1)
        )
    }

    private func metaText(_ issue: ActiveIssue) -> String {
        var parts = ["\(issue.severity.label) · \(issue.category.label)"]
        if let at = issue.occurredAt {
            parts.append("发现于 \(Self.timeText(at))")
        }
        return parts.joined(separator: " · ")
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private func color(_ severity: IssueSeverity) -> Color {
        severity == .critical ? Color(red: 0.84, green: 0.24, blue: 0.20) : Theme.pending
    }
}
