import SwiftUI

/// 运行日志：把持久链路日志解析、脱敏后按时间分组展示。
/// 只展示解析后的条目，不把原始日志文件路径或内部标识直接摆给用户。
struct DiagnosticLogView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [DiagnosticLogEntry] = []
    @State private var levelFilter: DiagnosticLevel?
    @State private var categoryFilter: DiagnosticCategory?
    @State private var showClearConfirm = false

    private var filtered: [DiagnosticLogEntry] {
        entries.filter { entry in
            (levelFilter == nil || entry.level == levelFilter)
                && (categoryFilter == nil || entry.category == categoryFilter)
        }
    }

    private var groupedDays: [(day: Date, items: [DiagnosticLogEntry])] {
        let calendar = Calendar(identifier: .gregorian)
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.timestamp) }
        return groups.keys.sorted(by: >).map { ($0, (groups[$0] ?? []).sorted { $0.timestamp > $1.timestamp }) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                filterBar
                if entries.isEmpty {
                    emptyState(
                        title: "还没有运行日志",
                        detail: "录音同步、转写、话题整理、语音切片与每日漫画的运行记录会显示在这里。"
                    )
                } else if filtered.isEmpty {
                    emptyState(title: "没有符合筛选条件的日志", detail: "可以切换级别或来源查看全部记录。")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(groupedDays, id: \.day) { group in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(dayTitle(group.day))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                    VStack(spacing: 0) {
                                        ForEach(Array(group.items.enumerated()), id: \.offset) { index, entry in
                                            logRow(entry)
                                            if index < group.items.count - 1 {
                                                Divider().opacity(0.4).padding(.leading, 12)
                                            }
                                        }
                                    }
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearConfirm = true
                    }
                    .disabled(entries.isEmpty)
                }
            }
            .confirmationDialog("清空全部运行日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空日志", role: .destructive) {
                    LinkLog.clear()
                    reload()
                    // 日志已删除：通知问题中心同步清除依赖日志的告警，不残留「需要处理」。
                    NotificationCenter.default.post(name: .diagnosticLogDidClear, object: nil)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只清除本机的诊断日志，不影响录音、转写、话题、承诺和漫画；对应的日志类告警会同步标记为已查看。")
            }
        }
        .onAppear { reload() }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "全部级别", selected: levelFilter == nil) { levelFilter = nil }
                ForEach([DiagnosticLevel.error, .warning, .info], id: \.self) { level in
                    filterChip(title: level.label, selected: levelFilter == level) {
                        levelFilter = levelFilter == level ? nil : level
                    }
                }
                Divider().frame(height: 16)
                ForEach(DiagnosticCategory.allCases, id: \.self) { category in
                    let count = entries.filter { $0.category == category }.count
                    if count > 0 {
                        filterChip(title: "\(category.label) \(count)", selected: categoryFilter == category) {
                            categoryFilter = categoryFilter == category ? nil : category
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Theme.page)
    }

    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Theme.ink.opacity(0.8))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(selected ? Theme.accent : Theme.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func logRow(_ entry: DiagnosticLogEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(clockText(entry.timestamp))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.level.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(levelColor(entry.level))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(levelColor(entry.level).opacity(0.12), in: Capsule())
                    Text(entry.category.label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(entry.message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.level.label)，\(entry.category.label)，\(clockText(entry.timestamp))，\(entry.message)")
    }

    private func emptyState(title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reload() {
        entries = DiagnosticLogParser.parse(LinkLog.read())
    }

    private func levelColor(_ level: DiagnosticLevel) -> Color {
        switch level {
        case .error: return Color(red: 0.82, green: 0.24, blue: 0.22)
        case .warning: return Theme.pending
        case .info: return Theme.accent
        }
    }

    private func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private func dayTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: date)
    }
}
