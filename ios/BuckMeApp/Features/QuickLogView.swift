import Foundation
import SwiftData
import SwiftUI

@MainActor
struct QuickLogView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @Query private var transactions: [BuckMeTransaction]
    @ObservedObject private var sync = SyncManager.shared
    @State private var type = BuckMeTxType.expense
    @State private var categoryID: String?
    @State private var engine = CalculatorEngine()
    @State private var note = ""
    @State private var customDate: Date?
    @State private var showsDate = false
    @State private var showsSettings = false
    @State private var notice: Notice?
    @FocusState private var editingNote: Bool

    private struct Notice: Identifiable {
        let id = UUID()
        let text: String
    }

    private var choices: [BuckMeCategory] {
        categories.filter { !$0.isArchived && $0.kindRaw == type.rawValue }
    }

    private var selection: BuckMeCategory? {
        choices.first { $0.id == categoryID } ?? choices.first
    }

    private var hasOperator: Bool {
        engine.expression.dropFirst().contains { $0 == "+" || $0 == "-" }
    }

    private var spent: Int64 {
        LedgerBook.total(.expense, in: LedgerBook.monthRows(transactions, containing: .now))
    }

    private var date: Date { customDate ?? .now }

    private var projectedSpend: Int64 {
        guard type == .expense, Calendar.current.isDate(date, equalTo: .now, toGranularity: .month) else { return spent }
        let (sum, overflow) = spent.addingReportingOverflow(max(0, engine.currentCents))
        return overflow ? .max : sum
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    budgetBar
                    Picker("收支类型", selection: $type) {
                        Text("支出").tag(BuckMeTxType.expense)
                        Text("收入").tag(BuckMeTxType.income)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: type) { _, _ in
                        categoryID = nil
                        HapticChoreographer.shared.play(.categoryDetent)
                    }
                    amountDisplay
                    categoryGrid
                    noteAndDate
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !editingNote { keypad }
            }
            .background(BuckMeTheme.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editingNote = false }
                }
            }
            .overlay(alignment: .top) {
                if let notice {
                    Text(notice.text)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(BuckMeTheme.ink, in: Capsule())
                        .padding(.top, 4)
                        .id(notice.id)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .task(id: notice?.id) {
                guard notice != nil else { return }
                do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
                withAnimation { notice = nil }
            }
            .sheet(isPresented: $showsSettings) { NavigationStack { SettingsView() } }
            .sheet(isPresented: $showsDate) {
                NavigationStack {
                    DatePicker("记账日期", selection: Binding(get: { date }, set: {
                        customDate = Calendar.current.isDateInToday($0) ? nil : $0
                    }), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .padding(.horizontal)
                        .navigationTitle("这笔算哪天")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("完成") { showsDate = false } }
                        }
                }
                .presentationDetents([.medium, .large])
            }
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "buckme", url.host?.lowercased() == "quick-add" else { return }
            editingNote = false
            showsSettings = false
            showsDate = false
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            BuckMeLogoMark(size: 30)
            Text(verbatim: "buckme")
                .font(.system(size: 27, weight: .black, design: .rounded))
                .foregroundStyle(BuckMeTheme.ink)
            Spacer()
            Button { showsSettings = true } label: {
                Image(systemName: "gearshape").frame(width: 44, height: 44)
            }
            .accessibilityLabel("设置")
        }
    }

    private var budgetBar: some View {
        let budget = sync.config.monthlyBudgetCents
        let profile = BuckMeLedgerService.riskProfile(monthExpenseCents: projectedSpend, budgetCents: budget)
        let color = profile.isOverBudget ? BuckMeTheme.danger : BuckMeTheme.purple
        return HStack(spacing: 10) {
            BuckMeMascotView(mood: profile.mood, size: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("本月预算").font(.caption2.weight(.medium))
                    Spacer()
                    Text("\(CurrencyFormat.yuan(projectedSpend)) / \(CurrencyFormat.yuan(budget))")
                        .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(BuckMeTheme.muted)
                ProgressView(value: min(Double(projectedSpend) / Double(max(budget, 1)), 1))
                    .tint(color)
                Text(profile.title).font(.caption.weight(.semibold)).foregroundStyle(BuckMeTheme.ink)
            }
        }
        .padding(10)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(BuckMeTheme.border) }
    }

    private var amountDisplay: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                if hasOperator {
                    Text(engine.expression.replacingOccurrences(of: "+", with: " + ")
                        .replacingOccurrences(of: "-", with: " − "))
                        .font(.caption.monospacedDigit()).foregroundStyle(BuckMeTheme.muted)
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                Text(hasOperator ? CurrencyFormat.yuan(engine.currentCents) : "¥" + engine.displayText)
                    .font(.system(size: 42, weight: .bold, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .foregroundStyle(BuckMeTheme.purpleDark)
                    .accessibilityLabel("金额")
                    .accessibilityValue(CurrencyFormat.yuan(engine.currentCents))
            }
            Spacer(minLength: 4)
            if engine.currentCents >= 100_000 { LedgerBadge("大额直付") }
        }
    }

    private var categoryGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 5) {
            ForEach(choices, id: \.id) { category in
                let selected = selection?.id == category.id
                Button {
                    categoryID = category.id
                    HapticChoreographer.shared.play(.categoryDetent)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: category.icon).font(.body)
                        Text(category.name).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(selected ? BuckMeTheme.purpleDark : BuckMeTheme.ink)
                    .background(selected ? BuckMeTheme.purple.opacity(0.11) : BuckMeTheme.card,
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        if selected { RoundedRectangle(cornerRadius: 10).strokeBorder(BuckMeTheme.purple.opacity(0.5)) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(minHeight: 44)
        .overlay {
            if choices.isEmpty {
                Button("去设置里添加分类") { showsSettings = true }.font(.caption)
            }
        }
    }

    private var noteAndDate: some View {
        HStack {
            Image(systemName: "pencil.line").foregroundStyle(BuckMeTheme.muted)
            TextField("备注（选填）", text: $note, prompt: Text("备注（选填）").foregroundColor(BuckMeTheme.muted))
                .foregroundStyle(BuckMeTheme.ink)
                .focused($editingNote).submitLabel(.done)
                .onSubmit { editingNote = false }
            Divider().frame(height: 18)
            Button {
                editingNote = false
                showsDate = true
            } label: {
                Label(Calendar.current.isDateInToday(date) ? "今天" : date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))),
                      systemImage: "calendar")
                    .font(.caption.weight(.semibold)).frame(minHeight: 44)
            }
            .accessibilityLabel("选择记账日期")
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private var keypad: some View {
        let keys = ["7", "8", "9", "⌫", "4", "5", "6", "+", "1", "2", "3", "-", ".", "0", "00", hasOperator ? "=" : "记一笔"]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 6) {
            ForEach(keys, id: \.self) { key in
                let action = key == "记一笔" || key == "="
                Button { tap(key) } label: {
                    Text(key)
                        .font(action ? .headline : .title3.weight(.semibold).monospacedDigit())
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(action ? .white : BuckMeTheme.ink)
                        .background(action ? BuckMeTheme.purple : BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 11))
                        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(BuckMeTheme.border.opacity(action ? 0 : 1)) }
                }
                .buttonStyle(.plain)
                .disabled(key == "记一笔" && (engine.currentCents <= 0 || selection == nil))
                .accessibilityLabel(key == "⌫" ? "退一格" : key == "=" ? "计算结果" : key)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(BuckMeTheme.canvas)
    }

    private func tap(_ key: String) {
        let haptics = HapticChoreographer.shared
        switch key {
        case "记一笔": save()
        case "⌫":
            haptics.play(.keypadBack)
            engine.backspace()
        case "+", "-":
            haptics.play(.categoryDetent)
            engine.inputOperator(key == "+" ? "+" : "-")
        case "=":
            haptics.play(.keypadTick)
            _ = engine.evaluateInPlace()
        case ".":
            haptics.play(.keypadTick)
            engine.inputDot()
        default:
            haptics.play(.keypadTick)
            for digit in key { engine.inputDigit(String(digit)) }
        }
    }

    private func save() {
        guard let category = selection, engine.currentCents > 0 else { return }
        let amount = engine.currentCents
        let budget = sync.config.monthlyBudgetCents
        let crossedBudget = type == .expense && spent <= budget && projectedSpend > budget
        do {
            try LedgerBook.record(type, cents: amount, categoryID: category.id,
                                  note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                  date: date, in: context)
        } catch {
            withAnimation { notice = Notice(text: "这笔没存上，再试一次") }
            return
        }
        HapticChoreographer.shared.play(crossedBudget ? .budgetWall : (type == .income ? .incomeConfirm : .expenseConfirm))
        let signed = CurrencyFormat.yuan(type == .income ? amount : -amount, signed: true)
        withAnimation(.easeOut(duration: 0.18)) {
            notice = Notice(text: crossedBudget ? "全福经理正在摇头 · 已超本月预算" : "已记 \(signed) · \(category.name)")
            engine.clear()
            note = ""
            customDate = nil
        }
    }
}

struct LedgerBadge: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.caption2.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(BuckMeTheme.purpleDark)
            .background(BuckMeTheme.purple.opacity(0.1), in: Capsule())
    }
}
