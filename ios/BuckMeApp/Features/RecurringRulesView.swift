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
    @ObservedObject private var store = RecurringStore.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @State private var editing: RecurringRule?

    var body: some View {
        List {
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
                        if enabled != rule.isEnabled { store.toggle(rule.id) }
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
        // Vessel and D1 both require a JavaScript-safe integer number of cents.
        guard let cents = LedgerAmount.cents(amount), cents <= 9_007_199_254_740_991 else { return nil }
        return cents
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
                        TextField("0.00", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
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
