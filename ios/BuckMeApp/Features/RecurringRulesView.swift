import SwiftData
import SwiftUI

private extension RecurringCadence {
    static let weekdays = ["日", "一", "二", "三", "四", "五", "六"]

    var title: String {
        switch clamped {
        case .monthly(let day): return "每月 \(day) 日"
        case .weekly(let weekday): return "每周\(Self.weekdays[weekday - 1])"
        }
    }
}

@MainActor
struct RecurringRulesView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var store = RecurringStore.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @State private var editing: RecurringRule?
    @State private var resuming: RecurringRule?
    @State private var missedCount = 0
    @State private var previewFailed = false

    var body: some View {
        List {
            if let error = store.lastError { Text(error).foregroundStyle(BuckMeTheme.danger) }
            ForEach(store.rules) { rule in
                let category = categories.first { $0.id == rule.categoryId }
                HStack(spacing: 10) {
                    Button { editing = rule } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.title).font(.body.weight(.medium))
                                Text("\(category?.name ?? "未分类") · \(rule.cadence.title)")
                                    .font(.caption).foregroundStyle(BuckMeTheme.muted)
                            }
                            Spacer(minLength: 4)
                            let cents = rule.typeRaw == "income" ? rule.amountCents : -rule.amountCents
                            Text(privacy.mask(CurrencyFormat.groupedYuan(cents, signed: true)))
                                .font(.subheadline.monospacedDigit())
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Toggle("启用\(rule.title)", isOn: Binding(get: { rule.isEnabled }, set: { enabled in
                        guard enabled != rule.isEnabled else { return }
                        if enabled { preview(rule) } else { store.toggle(rule.id) }
                    }))
                    .labelsHidden()
                }
                .swipeActions {
                    Button(role: .destructive) { store.delete(rule.id) } label: { Label("删除", systemImage: "trash") }
                }
            }
        }
        .overlay {
            if store.rules.isEmpty { ContentUnavailableView("暂无固定账", systemImage: "repeat") }
        }
        .navigationTitle("周期固定账").navigationBarTitleDisplayMode(.inline)
        .alert("恢复这项固定账？", isPresented: Binding(get: { resuming != nil }, set: { if !$0 { resuming = nil } }),
               presenting: resuming) { rule in
            Button("从今天继续") { resume(rule, includeMissed: false) }
            Button("另补记过去 \(missedCount) 笔") { resume(rule, includeMissed: true) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("最近 90 天内有 \(missedCount) 笔尚未记入。今天到期的记录会照常生成。")
        }
        .alert("暂时无法核对历史记录，请重试", isPresented: $previewFailed) { Button("知道了") {} }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let now = Date()
                    let first = categories.first { !$0.isArchived && $0.kindRaw == "expense" }
                    editing = RecurringRule(title: "", typeRaw: "expense", amountCents: 0, categoryId: first?.id ?? "",
                                            cadence: .monthly(day: Calendar.current.component(.day, from: now)), startDate: now)
                } label: { Label("新建固定账", systemImage: "plus") }
            }
        }
        .sheet(item: $editing) { rule in
            let exists = store.rules.contains { $0.id == rule.id }
            RecurringRuleEditor(rule: rule, categories: categories, isNew: !exists) { edited in
                if exists { store.update(edited) } else { store.add(edited) }
            }
        }
    }

    private func preview(_ rule: RecurringRule) {
        var candidate = rule
        candidate.isEnabled = true
        let now = Date()
        do {
            let previous = RecurringEngine.dueOccurrences(for: candidate, upTo: now)
                .filter { $0.date < Calendar.current.startOfDay(for: now) }
            missedCount = try previous.filter {
                let id = RecurringEngine.transactionID(ruleID: candidate.id, dateKey: $0.key)
                return try !LedgerBook.contains(id: id, in: context)
            }.count
            if missedCount == 0 { resume(rule, includeMissed: false) }
            else { resuming = rule }
        } catch { previewFailed = true }
    }

    private func resume(_ rule: RecurringRule, includeMissed: Bool) {
        guard store.rules.contains(where: { $0.id == rule.id && !$0.isEnabled }) else { return }
        store.toggle(rule.id, includeMissed: includeMissed)
        _ = store.applyDue(in: context)
    }
}

@MainActor
private struct RecurringRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: RecurringRule
    @State private var amount: String
    let categories: [BuckMeCategory]
    let isNew: Bool
    let onSave: (RecurringRule) -> Void

    init(rule: RecurringRule, categories: [BuckMeCategory], isNew: Bool, onSave: @escaping (RecurringRule) -> Void) {
        _draft = State(initialValue: rule)
        _amount = State(initialValue: rule.amountCents > 0 ? LedgerAmount.editableYuan(rule.amountCents) : "")
        self.categories = categories
        self.isNew = isNew
        self.onSave = onSave
    }

    private var choices: [BuckMeCategory] {
        let kind = draft.typeRaw == "vault_in" ? "vault" : draft.typeRaw
        return categories.filter { $0.kindRaw == kind && (!$0.isArchived || $0.id == draft.categoryId) }
    }

    private var parsedAmount: Int64? {
        LedgerAmount.cents(amount)
    }

    private var monthly: Binding<Bool> {
        Binding(get: {
            if case .monthly = draft.cadence { return true }
            return false
        }, set: { value in
            let date = draft.startDate
            draft.cadence = value ? .monthly(day: Calendar.current.component(.day, from: date))
                                  : .weekly(weekday: Calendar.current.component(.weekday, from: date))
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $draft.typeRaw) {
                        Text("支出").tag("expense")
                        Text("收入").tag("income")
                        Text("锁入金库").tag("vault_in")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: draft.typeRaw) { _, _ in draft.categoryId = choices.first?.id ?? "" }
                    TextField("名称", text: $draft.title)
                    LabeledContent("金额（元）") {
                        PrivateLedgerField("固定账金额", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    Picker("分类", selection: $draft.categoryId) {
                        ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
                Section {
                    Picker("周期", selection: monthly) {
                        Text("按月").tag(true)
                        Text("按周").tag(false)
                    }
                    switch draft.cadence.clamped {
                    case .monthly(let day):
                        Picker("记账日", selection: Binding(get: { day }, set: { draft.cadence = .monthly(day: $0) })) {
                            ForEach(1...31, id: \.self) { Text("每月 \($0) 日").tag($0) }
                        }
                    case .weekly(let weekday):
                        Picker("记账日", selection: Binding(get: { weekday }, set: { draft.cadence = .weekly(weekday: $0) })) {
                            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                                Text("每周\(RecurringCadence.weekdays[day - 1])").tag(day)
                            }
                        }
                    }
                    DatePicker("开始日期", selection: $draft.startDate, displayedComponents: .date)
                    if isNew {
                        let due = RecurringEngine.dueOccurrences(for: draft, upTo: .now).count
                        Text("下次启用时将补记 \(due) 笔，最多回看 90 天。").font(.footnote)
                    } else {
                        Text("改价、改期或更换分类和类型从今天起生效，不追溯过去的账单。").font(.footnote)
                    }
                }
            }
            .navigationTitle(isNew ? "新建固定账" : "编辑固定账").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let cents = parsedAmount else { return }
                        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.amountCents = cents
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || parsedAmount == nil || !choices.contains { $0.id == draft.categoryId })
                }
            }
        }
    }
}
