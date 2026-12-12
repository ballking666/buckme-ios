import Foundation
import SwiftData
import SwiftUI

@MainActor
struct QuickLogView: View {
    @Binding var quickLogPresetDate: Date?
    @Environment(\.modelContext) private var context
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @State private var spent: Int64 = 0
    @State private var templates: [QuickLogTemplate] = []
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var sync = SyncManager.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @State private var type = BuckMeTxType.expense
    @State private var categoryID: String?
    @State private var engine = CalculatorEngine()
    @State private var note = ""
    @State private var customDate: Date?
    @State private var showsDate = false
    @State private var showsSettings = false
    @State private var showsCategories = false
    @State private var showsReceiptScan = false
    @State private var notice: Notice?
    @FocusState private var editingNote: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let keySymbols = ["⌫": "delete.left", "+": "plus", "-": "minus", "=": "equal"]

    init(quickLogPresetDate: Binding<Date?>) { _quickLogPresetDate = quickLogPresetDate }

    private struct Notice: Identifiable {
        let id = UUID()
        let text: String
        var batch: [TransactionDTO] = []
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

    private func refreshMetrics() {
        let now = Date()
        let start = BillingCycle.interval(containing: now, startDay: sync.config.cycleStartDay).start
        let recent = Calendar.current.date(byAdding: .day, value: -45, to: now) ?? start
        let cutoff = min(start, recent)
        let descriptor = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate {
            $0.deletedAt == nil && $0.occurredAt >= cutoff && $0.occurredAt <= now
        })
        guard let rows = try? context.fetch(descriptor) else { return }
        spent = LedgerBook.total(.expense, in: LedgerBook.monthRows(rows, containing: now, now: now))
        let kind = type.rawValue
        let active = Set(choices.map(\.id))
        let count = rows.lazy.filter { $0.typeRaw == kind && $0.occurredAt >= recent && active.contains($0.categoryId) }.prefix(2).count
        var candidates = rows
        if count < 2 {
            let all = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { $0.deletedAt == nil && $0.typeRaw == kind })
            candidates = (try? context.fetch(all)) ?? rows
        }
        templates = BuckMeLedgerService.frequentTemplates(from: candidates, categories: categories, type: type, now: now)
    }

    private var date: Date { customDate ?? .now }

    private var projectedSpend: Int64 {
        let cycle = BillingCycle.interval(containing: .now, startDay: sync.config.cycleStartDay)
        guard type == .expense, BillingCycle.contains(date, in: cycle) else { return spent }
        let (sum, overflow) = spent.addingReportingOverflow(max(0, engine.currentCents))
        return overflow ? .max : sum
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        header
                        terminal
                        categoryGrid
                        frequentStrip
                    }
                    .padding(.horizontal, 16).padding(.bottom, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                noteAndDate.padding(.horizontal, 16).padding(.vertical, 6)
                if !editingNote { keypad }
            }
            .background(BuckMeTheme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editingNote = false }
                }
            }
            .overlay(alignment: .top) {
                if let notice {
                    HStack {
                        Text(notice.text)
                        if !notice.batch.isEmpty {
                            Button("撤销") { undoImport(notice.batch) }
                                .foregroundStyle(.white).underline().frame(minHeight: 44)
                        }
                    }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .foregroundStyle(BuckMeTheme.canvas)
                        .background(BuckMeTheme.ink, in: Capsule())
                        .padding(.top, 4)
                        .id(notice.id)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(!notice.batch.isEmpty)
                }
            }
            .task(id: notice?.id) {
                guard let current = notice else { return }
                do { try await Task.sleep(for: .seconds(current.batch.isEmpty ? 2.5 : 12)) } catch { return }
                withAnimation { notice = nil }
            }
            .sheet(isPresented: $showsSettings) { NavigationStack { SettingsView() } }
            .sheet(isPresented: $showsReceiptScan) {
                ReceiptScanSheet(
                    categories: categories,
                    onPrefill: applyVisionItem,
                    onCommitted: { message, batch in
                        withAnimation(.easeOut(duration: 0.18)) {
                            notice = Notice(text: message, batch: batch)
                        }
                    }
                )
            }
            .sheet(isPresented: $showsCategories) {
                NavigationStack {
                    CategoryManagerView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("关闭") { showsCategories = false } }
                        }
                }
            }
            .sheet(isPresented: $showsDate) {
                NavigationStack {
                    DatePicker("记账日期", selection: Binding(get: { date }, set: {
                        customDate = Calendar.current.isDateInToday($0) ? nil : $0
                    }), in: ...Date.now, displayedComponents: .date)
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
        .onAppear { refreshMetrics() }
        .onChange(of: type) { _, _ in refreshMetrics() }
        .onChange(of: sync.config.cycleStartDay) { _, _ in refreshMetrics() }
        .onChange(of: phase) { _, value in if value == .active { refreshMetrics() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshMetrics() }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in
            refreshMetrics()
        }
        .onChange(of: quickLogPresetDate, initial: true) { _, day in
            guard let day else { return }
            guard day <= .now else { quickLogPresetDate = nil; notice = Notice(text: "未来日期不能记为实付"); return }
            customDate = day
            quickLogPresetDate = nil
            let title = day.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
            withAnimation { notice = Notice(text: "已切换至 \(title)") }
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "buckme", url.host?.lowercased() == "quick-add" else { return }
            editingNote = false
            showsSettings = false
            showsCategories = false
            showsReceiptScan = false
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
            Button {
                editingNote = false
                showsReceiptScan = true
                HapticChoreographer.shared.play(.categoryDetent)
            } label: {
                Label("扫图", systemImage: "viewfinder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BuckMeTheme.purpleDark)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(BuckMeTheme.keypadOperator, in: Capsule())
            }
            .buttonStyle(BuckMePressStyle())
            .accessibilityLabel("扫图识账")
            Button {
                editingNote = false
                showsCategories = true
                HapticChoreographer.shared.play(.categoryDetent)
            } label: {
                Image(systemName: "square.grid.2x2").frame(width: 44, height: 44)
            }
            .accessibilityLabel("管理分类")
            Button { showsSettings = true } label: {
                Image(systemName: "gearshape").frame(width: 44, height: 44)
            }
            .accessibilityLabel("设置")
        }
    }

    private var terminal: some View {
        let budget = sync.config.monthlyBudgetCents
        let projected = projectedSpend
        let risk = BuckMeLedgerService.riskProfile(monthExpenseCents: projected, budgetCents: budget)
        let pace = BuckMeLedgerService.safeToSpend(
            monthExpenseCents: projected,
            budgetCents: budget,
            now: .now,
            cycleStartDay: sync.config.cycleStartDay
        )
        return BuckMeHeroCard(padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        typeButton(.expense, title: "支出")
                        typeButton(.income, title: "收入")
                    }
                    .padding(3).background(.black.opacity(0.20), in: Capsule())
                    Spacer(minLength: 0)
                    if type == .expense && engine.currentCents >= 100_000 && !privacy.hideAmounts {
                        HStack(spacing: 2) {
                            Image(systemName: "flame.fill")
                                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                            Text("大出血")
                        }
                        .font(.caption2.bold()).foregroundStyle(Color(hex: "#FFE2A1"))
                        .fixedSize()
                    }
                    if let category = selection {
                        HStack(spacing: 4) {
                            Circle().fill(Color(hex: category.colorHex)).frame(width: 8, height: 8)
                                .overlay { Circle().strokeBorder(.white.opacity(0.65), lineWidth: 0.75) }
                            Image(systemName: category.icon)
                            Text(category.name).lineLimit(1)
                        }
                        .font(.caption.weight(.semibold)).buckMeHeroCapsule()
                    }
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        if hasOperator && !privacy.hideAmounts {
                            Text(engine.expression.replacingOccurrences(of: "+", with: " + ")
                                .replacingOccurrences(of: "-", with: " − "))
                                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1).minimumScaleFactor(0.65)
                        }
                        Text(engine.isOutOfRange ? "金额超限" : privacy.mask(displayAmount))
                            .font(.system(size: 46, weight: .heavy, design: .rounded).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.48)
                            .accessibilityLabel("金额").accessibilityValue(engine.isOutOfRange ? "金额超限" : privacy.mask(CurrencyFormat.groupedYuan(engine.currentCents)))
                    }
                    Spacer(minLength: 2)
                    BuckMeMascotView(mood: risk.mood, size: 56).accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("本月 \(privacy.mask(CurrencyFormat.shortYuan(projected))) / \(privacy.mask(CurrencyFormat.shortYuan(budget)))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .accessibilityLabel("本月预计支出 \(privacy.mask(CurrencyFormat.groupedYuan(projected)))，预算 \(privacy.mask(CurrencyFormat.groupedYuan(budget)))")
                        if budget > 0 && !privacy.hideAmounts {
                            BuckMeHeroMeter(value: Double(projected) / Double(budget),
                                            color: risk.mood == .hopeful ? .white : Color(hex: "#FFE2A1"))
                        }
                        HStack(spacing: 6) {
                            if budget > 0 {
                                let safeText = pace.remainingBudgetCents >= 0
                                    ? "剩 \(pace.daysRemaining) 天 · 日均安心花 \(privacy.mask(CurrencyFormat.shortYuan(pace.dailySafeCents)))"
                                    : "剩 \(pace.daysRemaining) 天 · 已超支 \(privacy.mask(CurrencyFormat.shortYuan(-pace.remainingBudgetCents)))"
                                Text(safeText)
                                    .font(.caption2.weight(.medium).monospacedDigit())
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                Spacer(minLength: 2)
                                Text(pace.pacingLabel)
                                    .font(.caption2.bold())
                                    .foregroundStyle(pace.isAheadOfPace ? Color(hex: "#FFE2A1") : .white.opacity(0.92))
                                    .fixedSize()
                            } else {
                                Text(risk.title).font(.caption2.weight(.medium))
                            }
                        }
                    }
                    AmountVisibilityButton(privacy: privacy)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func typeButton(_ kind: BuckMeTxType, title: String) -> some View {
        let active = type == kind
        return Button {
            if type != kind { type = kind; categoryID = nil }
            HapticChoreographer.shared.play(.categoryDetent)
        } label: {
            Text(title).font(.caption.bold())
                .foregroundStyle(active ? BuckMeTheme.heroStart : .white)
                .frame(minWidth: 42, minHeight: 27)
                .background(active ? Color.white : .clear, in: Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var displayAmount: String {
        if hasOperator { return CurrencyFormat.groupedYuan(engine.currentCents) }
        let input = engine.displayText
        return input.hasPrefix("-") ? "-¥" + String(input.dropFirst()) : "¥" + input
    }

    private var categoryGrid: some View {
        let active = choices
        let selectedID = selection?.id
        let columns = type == .income ? min(4, max(2, active.count)) : 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(active, id: \.id) { category in
                let selected = selectedID == category.id
                Button {
                    categoryID = category.id
                    HapticChoreographer.shared.play(.categoryDetent)
                } label: {
                    categoryTile(category.name, icon: category.icon, color: Color(hex: category.colorHex), selected: selected)
                }
                .buttonStyle(BuckMePressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func categoryTile(_ title: String, icon: String, color: Color, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(color)
            Text(title).font(.caption2.weight(selected ? .bold : .medium))
                .foregroundStyle(BuckMeTheme.ink).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .background {
            ZStack {
                shape.fill(selected ? BuckMeTheme.cardElevated : BuckMeTheme.card)
                if selected { shape.fill(color.opacity(0.15)) }
            }
        }
        .overlay { shape.strokeBorder(selected ? color : BuckMeTheme.border, lineWidth: selected ? 1.5 : 0.75) }
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(BuckMeTheme.ink).padding(5)
            }
        }
        .shadow(color: selected ? color.opacity(0.24) : .clear, radius: 3, y: 2)
    }

    @ViewBuilder
    private var frequentStrip: some View {
        if !templates.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("高频常用")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(BuckMeTheme.muted)
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(templates) { template in
                            let color = Color(hex: template.colorHex)
                            Button {
                                applyTemplate(template)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: template.icon)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(color)
                                    Text(privacy.hideAmounts || template.note.isEmpty ? template.categoryName : template.note)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(BuckMeTheme.ink)
                                        .lineLimit(1)
                                    Text(privacy.mask(CurrencyFormat.shortYuan(template.typicalCents)))
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(BuckMeTheme.purpleDark)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(BuckMeTheme.card, in: Capsule())
                                .overlay { Capsule().strokeBorder(BuckMeTheme.border, lineWidth: 0.75) }
                            }
                            .buttonStyle(BuckMePressStyle())
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func applyTemplate(_ template: QuickLogTemplate) {
        guard (1...LedgerAmount.maximum).contains(template.typicalCents) else {
            notice = Notice(text: "该笔金额超限，请在账单中更正")
            return
        }
        categoryID = template.categoryId
        note = template.note
        engine.expression = Self.cleanExpression(from: template.typicalCents)
        HapticChoreographer.shared.play(.categoryDetent)
    }

    private func undoImport(_ batch: [TransactionDTO]) {
        do {
            try ReceiptImport.undo(batch, in: context)
            notice = Notice(text: "已撤销本批识图记录")
        } catch { notice = Notice(text: "无法撤销，请在账单核对") }
    }

    private func applyVisionItem(_ item: GeminiVisionItem) {
        guard let parsedDate = ReceiptDraft.confirmedDate(item.occurredDate) else { return }
        type = item.type
        categoryID = item.categoryId
        note = item.merchant
        engine.expression = Self.cleanExpression(from: item.amountCents)
        customDate = Calendar.current.isDateInToday(parsedDate) ? nil : parsedDate
        withAnimation(.easeOut(duration: 0.18)) {
            notice = Notice(text: "已回填识图结果，核对后点「记一笔」")
        }
    }

    private static func cleanExpression(from cents: Int64) -> String {
        let clamped = max(0, cents)
        let units = clamped / 100
        let fraction = clamped % 100
        if fraction == 0 { return String(units) }
        if fraction.isMultiple(of: 10) { return "\(units).\(fraction / 10)" }
        return String(format: "%lld.%02lld", units, fraction)
    }

    private var noteAndDate: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil.line").foregroundStyle(BuckMeTheme.muted)
            Group {
                if privacy.hideAmounts { SecureField("备注（已隐藏）", text: $note) }
                else { TextField("备注（选填）", text: $note, prompt: Text("备注（选填）").foregroundColor(BuckMeTheme.muted)) }
            }
                .foregroundStyle(BuckMeTheme.ink)
                .focused($editingNote).submitLabel(.done)
                .onSubmit { editingNote = false }
            Button {
                editingNote = false
                showsDate = true
            } label: {
                Label(Calendar.current.isDateInToday(date) ? "今天" : date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))),
                      systemImage: "calendar")
                    .font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6)
                    .foregroundStyle(BuckMeTheme.purpleDark).background(BuckMeTheme.keypadOperator, in: Capsule())
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain).accessibilityLabel("选择记账日期")
        }
        .font(.subheadline).padding(.leading, 12).padding(.trailing, 7)
        .background(BuckMeTheme.card, in: Capsule())
        .overlay { Capsule().strokeBorder(BuckMeTheme.border, lineWidth: 0.75).allowsHitTesting(false) }
    }

    private var keypad: some View {
        let keys = ["7", "8", "9", "⌫", "4", "5", "6", "+", "1", "2", "3", "-", ".", "0", "00", hasOperator ? "=" : "记一笔"]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
            ForEach(keys, id: \.self) { key in
                keycap(key)
            }
        }
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 9)
    }

    private func keycap(_ key: String) -> some View {
        let primary = key == "记一笔" || key == "="
        let symbol = Self.keySymbols[key]
        let disabled = key == "记一笔" && (engine.currentCents <= 0 || selection == nil)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button { tap(key) } label: {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                } else {
                    Text(key).font(primary ? .headline : .system(.title3, design: .rounded, weight: .bold).monospacedDigit())
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(primary ? .white : (symbol == nil ? BuckMeTheme.ink : BuckMeTheme.purpleDark))
            .background {
                if primary { shape.fill(BuckMeTheme.heroGradient) }
                else { shape.fill(symbol == nil ? BuckMeTheme.keypadKey : BuckMeTheme.keypadOperator) }
            }
            .overlay { shape.strokeBorder(primary ? .white.opacity(0.50) : BuckMeTheme.border, lineWidth: 0.8) }
            .background { shape.fill(primary ? BuckMeTheme.heroStart : BuckMeTheme.stone).offset(y: 2) }
            .contentShape(shape)
        }
        .buttonStyle(BuckMePressStyle())
        .disabled(disabled).opacity(disabled ? 0.70 : 1)
        .accessibilityLabel(key == "⌫" ? "退一格" : key == "=" ? "计算结果" : key)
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
        guard customDate.map({ $0 <= .now }) ?? true else { notice = Notice(text: "未来日期不能记为实付"); return }
        let crossedBudget = budget > 0 && type == .expense && spent <= budget && projectedSpend > budget
        do {
            try LedgerBook.record(type, cents: amount, categoryID: category.id,
                                  note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                  date: date, in: context)
        } catch {
            withAnimation { notice = Notice(text: "这笔没存上，再试一次") }
            return
        }
        HapticChoreographer.shared.play(crossedBudget ? .budgetWall : (type == .income ? .incomeConfirm : .expenseConfirm))
        let signed = CurrencyFormat.groupedYuan(type == .income ? amount : -amount, signed: true)
        withAnimation(.easeOut(duration: 0.18)) {
            notice = Notice(text: privacy.hideAmounts ? "已记一笔" : crossedBudget ? "已记 \(signed) · 本月已爆仓" : "已记 \(signed) · \(category.name)")
            engine.clear()
            note = ""
            customDate = nil
        }
    }
}

@MainActor
struct AmountVisibilityButton: View {
    @ObservedObject var privacy: PrivacyManager

    var body: some View {
        Button(action: privacy.toggle) {
            Image(systemName: privacy.hideAmounts ? "eye.slash" : "eye")
                .font(.caption.weight(.semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(privacy.hideAmounts ? "显示金额" : "隐藏金额")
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
