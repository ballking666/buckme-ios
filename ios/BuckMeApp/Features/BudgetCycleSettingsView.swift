import SwiftData
import SwiftUI

@MainActor
struct PrivateLedgerField: View {
    let title: String
    @Binding var text: String
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var privacy = PrivacyManager.shared
    @FocusState private var editing: Bool

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        let concealed = privacy.hideAmounts && !editing && !text.isEmpty
        TextField(title, text: $text)
            .focused($editing)
            .opacity(concealed ? 0 : 1)
            .accessibilityHidden(concealed)
            .overlay(alignment: .trailing) {
                if concealed {
                    Button(privacy.mask(text)) { editing = true }
                        .buttonStyle(.plain).accessibilityLabel("编辑\(title)")
                        .frame(minHeight: 44)
                }
            }
            .onChange(of: phase) { _, value in if value != .active { editing = false } }
    }
}

@MainActor
struct BudgetCycleSettingsView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var sync = SyncManager.shared
    @State private var budget = ""

    var body: some View {
        Form {
            Section("每月预算") {
                LabeledContent("预算（元）") {
                    PrivateLedgerField("每月预算金额", text: $budget).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).accessibilityLabel("每月预算金额")
                }
                Button("保存预算") {
                    guard let cents = budgetCents else { return }
                    sync.saveMonthlyBudget(cents)
                    budget = LedgerAmount.editableYuan(sync.config.monthlyBudgetCents)
                    LedgerBook.refreshSnapshot(in: context)
                    Task { await LedgerBook.syncIfConfigured(in: context) }
                }
                .disabled(budgetCents == nil || budgetCents == sync.config.monthlyBudgetCents)
            }
            Section {
                Picker("账单起始日", selection: Binding(get: { sync.config.cycleStartDay }, set: { sync.saveCycleStartDay($0) })) {
                    ForEach(1...28, id: \.self) { day in
                        Text(day == 1 ? "每月 1 日（自然月）" : "每月 \(day) 日").tag(day)
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden).background(BuckMeTheme.canvas)
        .navigationTitle("预算与周期").navigationBarTitleDisplayMode(.inline)
        .onAppear { budget = LedgerAmount.editableYuan(sync.config.monthlyBudgetCents) }
        .onChange(of: sync.config.monthlyBudgetCents) { previous, updated in
            if budgetCents == previous { budget = LedgerAmount.editableYuan(updated) }
        }
    }

    private var budgetCents: Int64? { LedgerAmount.cents(budget, allowZero: true) }
}
