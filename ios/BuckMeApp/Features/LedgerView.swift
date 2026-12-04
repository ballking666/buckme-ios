import Charts
import Foundation
import SwiftData
import SwiftUI

@MainActor
struct LedgerView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BuckMeTransaction.occurredAt, order: .reverse) private var transactions: [BuckMeTransaction]
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @ObservedObject private var sync = SyncManager.shared
    @State private var month = Date()
    @State private var search = ""
    @State private var showsTrend = false
    @State private var filterID: String?
    @State private var editing: BuckMeTransaction?
    @State private var showsReport = false
    @State private var deletions: [UndoDeletion] = []
    @State private var failedToSave = false

    private struct UndoDeletion: Identifiable {
        let id = UUID()
        let row: BuckMeTransaction
        let deletedAt: Date
    }

    private struct DayGroup: Identifiable {
        let id: Date
        let rows: [BuckMeTransaction]
    }

    private func groups(in rows: [BuckMeTransaction], categories: [String: BuckMeCategory]) -> [DayGroup] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = rows.filter { row in
            if let filterID, row.categoryId != filterID || row.typeRaw != BuckMeTxType.expense.rawValue { return false }
            return query.isEmpty || row.note.localizedCaseInsensitiveContains(query)
                || categoryName(for: row, category: categories[row.categoryId]).localizedCaseInsensitiveContains(query)
        }
        let grouped = Dictionary(grouping: matches) { Calendar.current.startOfDay(for: $0.occurredAt) }
        return grouped.map { DayGroup(id: $0.key, rows: $0.value) }.sorted { $0.id > $1.id }
    }

    private func expenseSlices(_ expenses: [BuckMeTransaction], categories: [String: BuckMeCategory]) -> [ExpenseSlice] {
        let grouped = Dictionary(grouping: expenses, by: \.categoryId)
        var slices: [ExpenseSlice] = []
        for (id, rows) in grouped {
            let category = categories[id]
            slices.append(ExpenseSlice(id: id, name: category?.name ?? "未分类",
                                       color: category.map { Color(hex: $0.colorHex) } ?? BuckMeTheme.muted,
                                       cents: LedgerBook.total(.expense, in: rows), count: rows.count))
        }
        return slices.sorted { $0.cents == $1.cents ? $0.id < $1.id : $0.cents > $1.cents }
    }

    var body: some View {
        let rows = LedgerBook.monthRows(transactions, containing: month)
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let days = groups(in: rows, categories: byID)
        let expenses = rows.filter { $0.typeRaw == BuckMeTxType.expense.rawValue }
        let slices = expenseSlices(expenses, categories: byID)
        return NavigationStack {
            List {
                Group {
                    statement(rows).padding(.top, 4).padding(.bottom, 12)
                    LedgerChart(expenses: expenses, slices: slices, month: month, filterID: $filterID,
                                showsTrend: $showsTrend)
                        .padding(.bottom, 12)
                    searchBar.padding(.bottom, 12)
                    ForEach(days) { day in
                        dayHeader(day)
                        ForEach(day.rows, id: \.id) { row in
                            dayRow(row, category: byID[row.categoryId], last: row.id == day.rows.last?.id)
                        }
                    }
                    if days.isEmpty {
                        ContentUnavailableView(search.isEmpty && filterID == nil ? "这个月还没开账" : "没找到这笔账",
                                               systemImage: "list.bullet.rectangle")
                    }
                    Color.clear.frame(height: 28).accessibilityHidden(true)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            .environment(\.defaultMinListRowHeight, 0)
            .listStyle(.plain).scrollContentBackground(.hidden)
            .background(BuckMeTheme.canvas)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("月度对账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HapticChoreographer.shared.play(.categoryDetent)
                        showsReport = true
                    } label: {
                        Label("战报", systemImage: "photo.on.rectangle.angled")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("生成月度战报图")
                }
            }
            .onChange(of: slices.map(\.id)) { _, ids in
                if let filterID, !ids.contains(filterID) { self.filterID = nil }
            }
            .safeAreaInset(edge: .bottom) {
                if !deletions.isEmpty {
                    HStack {
                        Text(deletions.count == 1 ? "已删除这笔账" : "已删除 \(deletions.count) 笔账")
                        Spacer()
                        Button("撤销") { restore() }.fontWeight(.bold)
                    }
                    .font(.subheadline).padding(.horizontal, 16).frame(minHeight: 44)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal)
                }
            }
            .task(id: deletions.first?.id) {
                guard let first = deletions.first else { return }
                let remaining = max(0, first.deletedAt.addingTimeInterval(4).timeIntervalSinceNow)
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                deletions.removeAll { $0.id == first.id || $0.deletedAt.addingTimeInterval(4) <= Date() }
            }
            .sheet(item: $editing) { row in
                LedgerEditView(row: row, categories: categories)
            }
            .sheet(isPresented: $showsReport) {
                MonthlyReportSheet(data: MonthlyReportData.build(
                    month: month, monthRows: rows, allTransactions: transactions,
                    categories: categories, config: sync.config
                ))
            }
            .alert("这笔改动没存上", isPresented: $failedToSave) { Button("知道了") {} }
        }
    }

    private func statement(_ rows: [BuckMeTransaction]) -> some View {
        let expense = LedgerBook.total(.expense, in: rows)
        let income = LedgerBook.total(.income, in: rows)
        let budget = sync.config.monthlyBudgetCents
        let risk = BuckMeLedgerService.riskProfile(monthExpenseCents: expense, budgetCents: budget)
        let statusText = risk.isOverBudget ? "彻底爆仓" : (risk.mood == .glum ? "濒临红线" : "财务稳健")
        return BuckMeHeroCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 4) {
                    monthButton(-1)
                    Text(month.formatted(.dateTime.year().month().locale(Locale(identifier: "zh_CN"))))
                        .font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    monthButton(1)
                    Spacer(minLength: 2)
                    Text(statusText).font(.caption2.bold()).lineLimit(1)
                        .buckMeHeroCapsule()
                }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本月支出").font(.caption.weight(.semibold))
                        Text(CurrencyFormat.groupedYuan(expense))
                            .font(.system(size: 40, weight: .heavy, design: .rounded).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.45)
                    }
                    Spacer(minLength: 0)
                    BuckMeMascotView(mood: risk.mood, size: 54).accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    totalCell("本月收入", cents: income)
                    Rectangle().fill(.white.opacity(0.23)).frame(width: 1, height: 25)
                    totalCell("月结余", cents: income - expense)
                    Rectangle().fill(.white.opacity(0.23)).frame(width: 1, height: 25)
                    totalCell("本月锁入", cents: LedgerBook.total(.vaultIn, in: rows))
                }
                .padding(9).background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                HStack(spacing: 8) {
                    Text("月预算 \(CurrencyFormat.shortYuan(budget))").font(.caption2.weight(.medium))
                    BuckMeHeroMeter(value: Double(expense) / Double(max(1, budget)),
                                    color: risk.mood == .hopeful ? .white : Color(hex: "#FFE2A1"))
                }
            }
        }
    }

    private func monthButton(_ delta: Int) -> some View {
        Button {
            let start = Calendar.current.dateInterval(of: .month, for: month)?.start ?? month
            month = Calendar.current.date(byAdding: .month, value: delta, to: start) ?? start
            filterID = nil
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.caption.bold()).frame(width: 30, height: 30)
                .background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(delta < 0 ? "上个月" : "下个月")
    }

    private func totalCell(_ label: String, cents: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.85))
            Text(CurrencyFormat.groupedYuan(cents)).font(.subheadline.bold().monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(BuckMeTheme.muted)
            TextField("搜索备注或分类", text: $search)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).accessibilityLabel("清除搜索")
            }
        }
        .font(.subheadline).foregroundStyle(BuckMeTheme.ink)
        .padding(.horizontal, 13).frame(minHeight: 44)
        .background(BuckMeTheme.card, in: Capsule())
        .overlay { Capsule().strokeBorder(BuckMeTheme.border, lineWidth: 0.75) }
    }

    private func dayHeader(_ day: DayGroup) -> some View {
        let date = day.id.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        let weekday = day.id.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
        return HStack {
            Text("\(date) \(weekday)").font(.subheadline.bold()).foregroundStyle(BuckMeTheme.ink)
            Spacer()
            LedgerBadge("支 \(CurrencyFormat.groupedYuan(LedgerBook.total(.expense, in: day.rows)))")
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(BuckMeTheme.card, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
        .accessibilityAddTraits(.isHeader)
    }

    private func dayRow(_ row: BuckMeTransaction, category: BuckMeCategory?, last: Bool) -> some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: last ? 16 : 0, bottomTrailingRadius: last ? 16 : 0)
        return Button { editing = row } label: {
            transactionRow(row, category: category)
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(BuckMeTheme.card, in: shape)
                .overlay(alignment: .top) {
                    Rectangle().fill(BuckMeTheme.border).frame(height: 0.5).padding(.horizontal, 13)
                }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) { remove(row) } label: { Label("删除", systemImage: "trash") }
        }
        .padding(.bottom, last ? 12 : 0)
    }

    private func categoryName(for row: BuckMeTransaction, category: BuckMeCategory?) -> String {
        if row.typeRaw == BuckMeTxType.vaultOut.rawValue { return "从金库取出" }
        return category?.name ?? "未分类"
    }

    private func transactionRow(_ row: BuckMeTransaction, category: BuckMeCategory?) -> some View {
        let outgoing = row.typeRaw == BuckMeTxType.expense.rawValue || row.typeRaw == BuckMeTxType.vaultIn.rawValue
        let color = category.map { Color(hex: $0.colorHex) } ?? BuckMeTheme.muted
        return HStack(spacing: 10) {
            Image(systemName: category?.icon ?? "circle.grid.2x2").foregroundStyle(color)
                .frame(width: 36, height: 36).background(color.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(categoryName(for: row, category: category)).font(.subheadline.weight(.semibold))
                if !row.note.isEmpty { Text(row.note).font(.caption).foregroundStyle(BuckMeTheme.muted).lineLimit(1) }
                HStack(spacing: 3) {
                    if row.amountCents >= 100_000 { LedgerBadge("大出血") }
                    if row.typeRaw == BuckMeTxType.vaultIn.rawValue { LedgerBadge("已锁金库") }
                    switch row.sourceRaw {
                    case "shortcut_ocr": LedgerBadge("快捷指令")
                    case "apple_pay": LedgerBadge("钱包支付")
                    case "vessel_tutoring": LedgerBadge("家教同步")
                    case "vessel_vault": LedgerBadge("金库同步")
                    default: EmptyView()
                    }
                }
            }
            Spacer(minLength: 3)
            Text(CurrencyFormat.groupedYuan(outgoing ? -row.amountCents : row.amountCents, signed: true))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(outgoing ? BuckMeTheme.ink : BuckMeTheme.success)
                .lineLimit(1).minimumScaleFactor(0.65)
        }
        .foregroundStyle(BuckMeTheme.ink)
        .contentShape(Rectangle())
    }

    private func remove(_ row: BuckMeTransaction) {
        let now = Date()
        row.deletedAt = now
        row.updatedAt = now
        row.needsSync = true
        do {
            try LedgerBook.save(context)
            deletions.append(UndoDeletion(row: row, deletedAt: now))
            HapticChoreographer.shared.play(.undoSnap)
        } catch { failedToSave = true }
    }

    private func restore() {
        let now = Date()
        let recent = deletions.filter { deletion in
            guard deletion.deletedAt.addingTimeInterval(4) >= now, let stamp = deletion.row.deletedAt else { return false }
            // 同步回来的时间戳可能只保留毫秒。
            return abs(stamp.timeIntervalSince(deletion.deletedAt)) < 0.001
        }
        guard !recent.isEmpty else { deletions.removeAll(); return }
        for deletion in recent {
            deletion.row.deletedAt = nil
            deletion.row.updatedAt = now
            deletion.row.needsSync = true
        }
        do {
            try LedgerBook.save(context)
            deletions.removeAll()
            HapticChoreographer.shared.play(.undoSnap)
        } catch { failedToSave = true }
    }
}

private struct ExpenseSlice: Identifiable {
    let id: String
    let name: String
    let color: Color
    let cents: Int64
    let count: Int

    func share(of total: Int64) -> String {
        let ratio = Double(cents) / Double(max(1, total))
        return ratio.formatted(.percent.precision(.fractionLength(0)))
    }
}

@MainActor
private struct LedgerChart: View {
    let expenses: [BuckMeTransaction]
    let slices: [ExpenseSlice]
    let month: Date
    @Binding var filterID: String?
    @Binding var showsTrend: Bool

    private struct DayTotal: Identifiable {
        let id: Date
        let cents: Int64
    }

    private func dailyTotals() -> [DayTotal] {
        let byDay = Dictionary(grouping: expenses) { Calendar.current.startOfDay(for: $0.occurredAt) }
        return byDay.map { DayTotal(id: $0.key, cents: LedgerBook.total(.expense, in: $0.value)) }
            .sorted { $0.id < $1.id }
    }

    var body: some View {
        let total = LedgerBook.total(.expense, in: expenses)
        VStack(alignment: .leading, spacing: 12) {
            Picker("支出图表", selection: $showsTrend) {
                Text("分类占比").tag(false)
                Text("每日趋势").tag(true)
            }
            .pickerStyle(.segmented)
            if let focus = slices.first(where: { $0.id == filterID }) ?? slices.first {
                if showsTrend { trend }
                else { donut(focus: focus, total: total) }
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        filterButton("全部", id: nil, color: BuckMeTheme.purple)
                        ForEach(slices) { slice in
                            filterButton("\(slice.name) \(slice.share(of: total))", id: slice.id, color: slice.color)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            } else {
                Text("这个月还没有支出").font(.subheadline).foregroundStyle(BuckMeTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 76)
            }
        }
        .padding(14)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(BuckMeTheme.border, lineWidth: 0.75) }
    }

    private func donut(focus: ExpenseSlice, total: Int64) -> some View {
        let domain: [String] = slices.map(\.id)
        let colors: [Color] = slices.map(\.color)
        return HStack(spacing: 20) {
            Chart(slices) { slice in
                SectorMark(angle: .value("支出", Double(slice.cents)), innerRadius: .ratio(0.72), angularInset: 1.2)
                    .foregroundStyle(by: .value("分类", slice.id))
                    .opacity(filterID == nil || slice.id == filterID ? 1 : 0.45)
                    .accessibilityLabel(slice.name)
                    .accessibilityValue(CurrencyFormat.groupedYuan(slice.cents))
            }
            .chartForegroundStyleScale(domain: domain, range: colors)
            .chartLegend(.hidden)
            .frame(width: 124, height: 124)
            .overlay {
                VStack(spacing: 2) {
                    Text(focus.name).font(.caption2.weight(.medium)).foregroundStyle(BuckMeTheme.muted)
                    Text(focus.share(of: total)).font(.system(.title3, design: .rounded, weight: .bold))
                }
                .frame(width: 76).lineLimit(1).minimumScaleFactor(0.65)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Label(filterID == nil ? "最大支出分类" : "已选分类", systemImage: "chart.pie.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(BuckMeTheme.muted)
                Text(CurrencyFormat.groupedYuan(focus.cents))
                    .font(.system(.title3, design: .rounded, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("\(focus.name) · \(focus.count) 笔").font(.caption).foregroundStyle(BuckMeTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(BuckMeTheme.ink)
    }

    private var trend: some View {
        let interval = Calendar.current.dateInterval(of: .month, for: month)
        let first = interval?.start ?? month
        let last = interval?.end.addingTimeInterval(-1) ?? month
        return Chart(dailyTotals()) { day in
            BarMark(x: .value("日期", day.id, unit: .day), y: .value("支出（元）", Double(day.cents) / 100))
                .foregroundStyle(BuckMeTheme.purple.gradient).cornerRadius(3)
                .accessibilityValue(CurrencyFormat.groupedYuan(day.cents))
        }
        .chartXScale(domain: first...last)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in AxisValueLabel(format: .dateTime.day()) }
        }
        .frame(height: 124)
        .accessibilityLabel("每日支出趋势")
    }

    private func filterButton(_ title: String, id: String?, color: Color) -> some View {
        let active = id == filterID
        return Button {
            filterID = active ? nil : id
            HapticChoreographer.shared.play(.categoryDetent)
        } label: {
            HStack(spacing: 5) {
                if id != nil { Circle().fill(color).frame(width: 7, height: 7) }
                Text(title).font(.caption.weight(active ? .bold : .medium))
            }
            .foregroundStyle(active ? BuckMeTheme.purpleDark : BuckMeTheme.ink)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(active ? BuckMeTheme.keypadOperator : BuckMeTheme.canvas, in: Capsule())
            .overlay { Capsule().strokeBorder(active ? BuckMeTheme.purple : BuckMeTheme.border, lineWidth: 0.8) }
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor
private struct LedgerEditView: View {
    let row: BuckMeTransaction
    let categories: [BuckMeCategory]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var amount: String
    @State private var categoryID: String
    @State private var note: String
    @State private var errorMessage: String?

    init(row: BuckMeTransaction, categories: [BuckMeCategory]) {
        self.row = row
        self.categories = categories
        _amount = State(initialValue: LedgerAmount.editableYuan(row.amountCents))
        _categoryID = State(initialValue: row.categoryId)
        _note = State(initialValue: row.note)
    }

    var body: some View {
        let kind = row.typeRaw.hasPrefix("vault_") ? "vault" : row.typeRaw
        let choices = categories.filter { $0.kindRaw == kind && (!$0.isArchived || $0.id == row.categoryId) }
        NavigationStack {
            Form {
                Section {
                    LabeledContent("金额（元）") {
                        TextField("金额", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    Picker("分类", selection: $categoryID) {
                        if !choices.contains(where: { $0.id == categoryID }) { Text("原分类").tag(categoryID) }
                        ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    TextField("备注（选填）", text: $note, axis: .vertical)
                    if let errorMessage { Text(errorMessage).foregroundStyle(BuckMeTheme.danger) }
                } footer: {
                    if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && kind == "expense" {
                        Text("修改分类后，同商户下次截屏记账会自动归入这个分类。")
                    }
                }
            }
            .navigationTitle("编辑账单").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(LedgerAmount.cents(amount) == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let cents = LedgerAmount.cents(amount) else { return }
        guard row.deletedAt == nil else { errorMessage = "这笔账已经删除"; return }
        let oldCategoryID = row.categoryId
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        row.amountCents = cents
        row.categoryId = categoryID
        row.note = trimmedNote
        row.updatedAt = .now
        row.needsSync = true
        do {
            try LedgerBook.save(context)
            if row.typeRaw == BuckMeTxType.expense.rawValue && categoryID != oldCategoryID && !trimmedNote.isEmpty {
                MerchantCategoryMemory.learn(merchantOrNote: trimmedNote, categoryId: categoryID)
            }
            dismiss()
        }
        catch { errorMessage = "改动没存上，再试一次" }
    }
}
