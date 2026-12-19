import SwiftUI

/// 编辑 / 新增话题待办的弹窗。只写本地覆盖层（`ActionEditStore`），
/// 「保存并加入承诺」才把用户确认的正文送到手表账本。
struct TopicActionEditorSheet: View {

    struct Context: Identifiable {
        let id = UUID()
        let day: Date
        let dayKey: String
        let topicID: String?
        let topicTitle: String
        /// 新建时为 nil；编辑模型待办时为模型原始内容
        let originalAction: TopicActionItem?
        /// 已有覆盖记录（编辑时）
        let record: ActionOverrideRecord?
        let initialText: String
        let initialDeadline: String
        let initialDue: Date?

        var isNew: Bool { record == nil && originalAction == nil }
    }

    let context: Context
    var onJoin: (UUID) -> Void = { _ in }

    @ObservedObject private var store = ActionEditStore.shared
    @ObservedObject private var outbox = CommandOutbox.shared

    /// 队列有效状态优先（review R2-04）
    private func isCommandProtected(_ record: ActionOverrideRecord) -> Bool {
        if outbox.blocksSourceAction(record.id) { return true }
        if let active = outbox.activeRecord(forSourceAction: record.id) {
            return active.state != .failed
        }
        return record.pendingCommandID != nil
    }
    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var deadline: String
    @State private var hasDue: Bool
    @State private var due: Date
    @State private var dueCleared = false
    @State private var showDatePicker = false
    @State private var errorMessage: String?

    init(context: Context, onJoin: @escaping (UUID) -> Void = { _ in }) {
        self.context = context
        self.onJoin = onJoin
        _text = State(initialValue: context.initialText)
        _deadline = State(initialValue: context.initialDeadline)
        _hasDue = State(initialValue: context.initialDue != nil)
        _due = State(initialValue: context.initialDue ?? Date().addingTimeInterval(24 * 3600))
        // review R05：再次打开编辑器时恢复「明确清除过截止时间」标记，
        // 否则只改正文保存会把清除标记冲掉，加入承诺时又按日期提示自动回填。
        _dueCleared = State(initialValue: context.record?.dueCleared == true && context.initialDue == nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !context.topicTitle.isEmpty {
                        Text(context.topicTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.isNew ? "新增待办" : "待办内容")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $text)
                            .font(.system(size: 15))
                            .frame(minHeight: 88)
                            .padding(6)
                            .scrollContentBackground(.hidden)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
                            )
                            .accessibilityLabel("待办内容")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("截止时间")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)

                        // 日期框：点按调用系统日期与时间选择器（滚轮，日期 + 小时/分钟）。
                        HStack(spacing: 8) {
                            Button {
                                showDatePicker = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "calendar")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                    Text(hasDue ? Self.dateTimeText(due) : "选择日期与时间")
                                        .font(.system(size: 14, weight: hasDue ? .semibold : .regular))
                                        .foregroundStyle(hasDue ? Theme.ink : .secondary)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hasDue
                                ? "截止时间 \(Self.dateTimeText(due))，点按修改"
                                : "选择截止日期与时间")
                            .accessibilityHint("打开日期与时间选择器")

                            if hasDue {
                                Button {
                                    hasDue = false
                                    dueCleared = true
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 34, height: 34)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("清除截止时间")
                            }
                        }

                        TextField("原话里的日期提示，如「周五前」（可留空）", text: $deadline)
                            .font(.system(size: 14))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityLabel("日期提示")

                        Text("只有你明确填写的时间才会写入承诺；只写日期提示但不解析时，加入的承诺没有截止日，提示会保留在这里。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .sheet(isPresented: $showDatePicker) {
                        DueDatePickerSheet(due: $due) {
                            hasDue = true
                            dueCleared = false
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.pending)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 10) {
                        Button {
                            save(join: false)
                        } label: {
                            Text("保存")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("保存待办")

                        Button {
                            save(join: true)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.seal")
                                Text("保存并加入承诺")
                            }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("保存并加入承诺")

                        if let record = context.record, !record.isDeleted, record.linkedCommitmentID == nil {
                            Button(role: .destructive) {
                                delete(record)
                            } label: {
                                Text("删除待办")
                                    .font(.system(size: 14))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .disabled(isCommandProtected(record))
                        }
                    }
                }
                .padding(18)
            }
            .background(Theme.page)
            .navigationTitle(context.isNew ? "新增待办" : "编辑待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-showDatePicker") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        showDatePicker = true
                    }
                }
                #endif
            }
        }
    }

    private func save(join: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "待办内容不能为空"
            return
        }
        let deadlineClean: String? = {
            let t = deadline.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }()
        let chosenDue: Date? = hasDue ? due : nil

        let localID: UUID?
        let cleared = dueCleared && !hasDue
        if let record = context.record {
            localID = store.update(localID: record.id, text: trimmed, deadlineText: deadlineClean, due: chosenDue, dueCleared: cleared)
                ? record.id : nil
        } else if let action = context.originalAction {
            guard let created = store.ensureRecord(dayKey: context.dayKey, topicID: context.topicID ?? "", action: action) else {
                errorMessage = store.lastError ?? "保存失败"
                return
            }
            localID = store.update(localID: created.id, text: trimmed, deadlineText: deadlineClean, due: chosenDue, dueCleared: cleared)
                ? created.id : nil
        } else {
            localID = store.createManual(
                dayKey: context.dayKey,
                sourceTopicID: context.topicID,
                text: trimmed,
                deadlineText: deadlineClean,
                due: chosenDue,
                dueCleared: cleared,
                evidenceSentenceIDs: []
            )
        }
        guard let localID else {
            errorMessage = store.lastError ?? "保存失败"
            return
        }
        if join {
            onJoin(localID)
        }
        dismiss()
    }

    private func delete(_ record: ActionOverrideRecord) {
        guard store.delete(localID: record.id) else {
            errorMessage = store.lastError ?? "删除失败"
            return
        }
        dismiss()
    }

    private static func dateTimeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 EEE HH:mm"
        return formatter.string(from: date)
    }
}

/// 编辑待办时的系统日期 + 时间选择器（滚轮），确定后才写入 `hasDue`。
private struct DueDatePickerSheet: View {

    @Binding var due: Date
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// 滚轮只改草稿；点「确定」才写回父视图，取消/下滑关闭一律丢弃（review R04）。
    @State private var draft: Date

    init(due: Binding<Date>, onConfirm: @escaping () -> Void) {
        self._due = due
        self.onConfirm = onConfirm
        self._draft = State(initialValue: due.wrappedValue)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    DatePicker(
                        "截止日期与时间",
                        selection: $draft,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    .frame(maxWidth: .infinity)

                    Text("选择具体日期与时间后点「确定」；写入承诺后会按此时间提醒。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(Theme.page)
            .navigationTitle("选择截止时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确定") {
                        due = draft
                        onConfirm()
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
