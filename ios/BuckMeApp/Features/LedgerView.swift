import Charts
import CoreTransferable
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum LedgerChartMode: String, CaseIterable {
    case breakdown, trend, calendar
}

private enum LedgerRowFilter: String, CaseIterable, Identifiable {
    case all, expense, income, tutoring
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .expense: return "支出"
        case .income: return "收入"
        case .tutoring: return "兼职家教"
        }
    }
}

private enum LedgerSortOrder: String, CaseIterable {
    case recent, amount
    var title: String { self == .recent ? "按时间" : "按金额" }
}

@MainActor
struct LedgerView: View {
    let onBackfillDate: (Date) -> Void
    @ObservedObject private var sync = SyncManager.shared
    @State private var month = Date()

    init(onBackfillDate: @escaping (Date) -> Void) { self.onBackfillDate = onBackfillDate }

    var body: some View {
        let interval = BillingCycle.interval(containing: month, startDay: sync.config.cycleStartDay)
        LedgerPeriodView(month: $month, interval: interval, onBackfillDate: onBackfillDate)
    }
}

@MainActor
private struct LedgerPeriodView: View {
    @Binding var month: Date
    let interval: DateInterval
    let onBackfillDate: (Date) -> Void
    @Environment(\.modelContext) private var context
    @Query private var transactions: [BuckMeTransaction]
    @Query(filter: #Predicate<BuckMeTransaction> {
        $0.typeRaw == "vault_in" || $0.typeRaw == "vault_out" || $0.syncedVaultContributionCents != 0
    }) private var vaultRows: [BuckMeTransaction]
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @ObservedObject private var sync = SyncManager.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @State private var search = ""
    @State private var chartMode = LedgerChartMode.breakdown
    @State private var selectedDay: Date?
    @State private var filterID: String?
    @State private var rowFilter: LedgerRowFilter = .all
    @State private var sortOrder: LedgerSortOrder = .recent
    @State private var editing: BuckMeTransaction?
    @State private var showsReport = false
    @State private var deletions: [UndoDeletion] = []
    @State private var failedToSave = false
    @State private var insufficientVault = false

    init(month: Binding<Date>, interval: DateInterval, onBackfillDate: @escaping (Date) -> Void) {
        _month = month
        self.interval = interval
        self.onBackfillDate = onBackfillDate
        let start = interval.start, end = interval.end
        let maximum = LedgerAmount.maximum, now = Date()
        let filter = #Predicate<BuckMeTransaction> {
            ($0.deletedAt == nil && (($0.occurredAt >= start && $0.occurredAt < end) || $0.occurredAt > now))
                || $0.amountCents < 1 || $0.amountCents > maximum
        }
        _transactions = Query(filter: filter, sort: \BuckMeTransaction.occurredAt, order: .reverse)
    }

    private struct UndoDeletion: Identifiable {
        let id = UUID()
        let row: BuckMeTransaction
        let deletedAt: Date
    }

    private struct DayGroup: Identifiable {
        let id: Date
        let rows: [BuckMeTransaction]
    }

    private func filteredRows(in rows: [BuckMeTransaction], categories: [String: BuckMeCategory]) -> [BuckMeTransaction] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            if let selectedDay, !Calendar.current.isDate(row.occurredAt, inSameDayAs: selectedDay) { return false }
            if let filterID, row.categoryId != filterID || row.typeRaw != BuckMeTxType.expense.rawValue { return false }
            switch rowFilter {
            case .all: break
            case .expense:
                if row.typeRaw != BuckMeTxType.expense.rawValue { return false }
            case .income:
                if row.typeRaw != BuckMeTxType.income.rawValue { return false }
            case .tutoring:
                if row.sourceRaw != "vessel_tutoring" && row.categoryId != "tutoring_income" { return false }
            }
            return query.isEmpty || row.id == query || (!privacy.hideAmounts && row.note.localizedCaseInsensitiveContains(query))
                || categoryName(for: row, category: categories[row.categoryId]).localizedCaseInsensitiveContains(query)
        }
    }

    private func groups(in matches: [BuckMeTransaction]) -> [DayGroup] {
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
        let matches = filteredRows(in: rows, categories: byID)
        let expenses = rows.filter { $0.typeRaw == BuckMeTxType.expense.rawValue }
        let slices = expenseSlices(expenses, categories: byID)
        let cycleTitle = BillingCycle.title(for: interval, startDay: sync.config.cycleStartDay)
        return NavigationStack {
            List {
                Group {
                    reviewRows
                    statement(rows).padding(.top, 4).padding(.bottom, 12)
                    LedgerChart(rows: chartMode == .trend ? matches : rows, slices: slices, interval: interval, filterID: $filterID,
                                mode: $chartMode, selectedDay: $selectedDay, onBackfillDate: onBackfillDate, privacy: privacy)
                        .padding(.bottom, 12)
                    searchBar.padding(.bottom, 8)
                    filterAndSortStrip.padding(.bottom, 6)
                    Text("列表与 CSV 共 \(matches.count) 笔 · 战报按全周期统计")
                        .font(.caption).foregroundStyle(BuckMeTheme.muted).padding(.bottom, 10)
                    matchingRows(matches, byID: byID)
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
            .toolbar { exportTools(matches: matches, cycleTitle: cycleTitle) }
            .onChange(of: rowFilter) { _, value in
                if value == .income || value == .tutoring { filterID = nil }
            }
            .onChange(of: filterID) { _, value in
                if value != nil { rowFilter = .expense }
            }
            .onChange(of: slices.map(\.id)) { _, ids in
                if let filterID, !ids.contains(filterID) { self.filterID = nil }
            }
            .onChange(of: chartMode) { _, mode in
                if mode == .calendar { filterID = nil; rowFilter = .all }
                else { selectedDay = nil }
            }
            .onChange(of: selectedDay) { _, day in
                if day != nil { search = "" }
            }
            .onChange(of: sync.config.cycleStartDay) { _, _ in
                selectedDay = nil
                filterID = nil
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
                    month: month, monthRows: rows, allTransactions: vaultRows,
                    categories: categories, config: sync.config
                ))
            }
            .alert("这笔改动没存上", isPresented: $failedToSave) { Button("知道了") {} }
            .alert("金库余额不足", isPresented: $insufficientVault) {
                Button("知道了") {}
            } message: { Text(LedgerError.insufficientVault.localizedDescription) }
        }
    }

    @ViewBuilder
    private var reviewRows: some View {
        let now = Date()
        let rows = transactions.filter { ($0.deletedAt == nil && $0.occurredAt > now) || !$0.hasValidAmount }
        if !rows.isEmpty {
            DisclosureGroup("待核对 · \(rows.count) 笔") {
                ForEach(rows, id: \.id) { row in
                    Button { editing = row } label: {
                        HStack {
                            Text(row.hasValidAmount ? "未来日期" : (row.deletedAt == nil ? "金额无效" : "已删除 · 金额无效"))
                            Spacer()
                            Text(row.occurredAt.formatted(date: .numeric, time: .omitted))
                            Image(systemName: "chevron.right")
                        }.frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.subheadline).foregroundStyle(BuckMeTheme.danger)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func matchingRows(_ matches: [BuckMeTransaction], byID: [String: BuckMeCategory]) -> some View {
        if matches.isEmpty {
            let filtered = selectedDay != nil || !search.isEmpty || filterID != nil || rowFilter != .all
            ContentUnavailableView(filtered ? "没有符合筛选条件的流水" : "本周期还没开账", systemImage: "list.bullet.rectangle")
            if filtered {
                Button("清除全部筛选") { selectedDay = nil; search = ""; filterID = nil; rowFilter = .all }
            }
        } else if sortOrder == .amount {
            let sorted = matches.sorted { lhs, rhs in
                lhs.amountCents == rhs.amountCents ? lhs.occurredAt > rhs.occurredAt : lhs.amountCents > rhs.amountCents
            }
            amountSortHeader(count: sorted.count)
            ForEach(sorted, id: \.id) { row in
                dayRow(row, category: byID[row.categoryId], last: row.id == sorted.last?.id, showDate: true)
            }
        } else {
            ForEach(groups(in: matches)) { day in
                dayHeader(day)
                ForEach(day.rows, id: \.id) { row in
                    dayRow(row, category: byID[row.categoryId], last: row.id == day.rows.last?.id)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private func exportTools(matches: [BuckMeTransaction], cycleTitle: String) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            let filename = "buckme-" + ReceiptDraft.dateFormatter().string(from: interval.start) + ".csv"
            ShareLink(item: LedgerCSVTransfer(filename: filename, csv: {
                LedgerCSVExporter.export(transactions: matches, categories: categories)
            }), preview: SharePreview("buckme \(cycleTitle) · 当前 \(matches.count) 笔.csv")) {
                Label("CSV \(matches.count) 笔", systemImage: "square.and.arrow.up")
            }
            .disabled(matches.isEmpty || privacy.hideAmounts)
            .accessibilityLabel("导出当前筛选的 \(matches.count) 笔 CSV")
            Button {
                HapticChoreographer.shared.play(.categoryDetent)
                showsReport = true
            } label: { Label("全周期战报", systemImage: "photo.on.rectangle.angled") }
            .accessibilityLabel("生成全周期战报图，忽略列表筛选")
        }
    }

    private func statement(_ rows: [BuckMeTransaction]) -> some View {
        let expense = LedgerBook.total(.expense, in: rows)
        let income = LedgerBook.total(.income, in: rows)
        let isCurrent = BillingCycle.contains(.now, in: interval)
        let budget = isCurrent ? sync.config.monthlyBudgetCents : 0
        let risk = BuckMeLedgerService.riskProfile(monthExpenseCents: expense, budgetCents: budget)
        let statusText = isCurrent ? risk.title : "历史账单"
        return BuckMeHeroCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 4) {
                    monthButton(-1)
                    Text(BillingCycle.title(for: interval, startDay: sync.config.cycleStartDay))
                        .font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    monthButton(1)
                    Spacer(minLength: 2)
                    Text(statusText).font(.caption2.bold()).lineLimit(1)
                        .buckMeHeroCapsule()
                    AmountVisibilityButton(privacy: privacy)
                }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本月支出").font(.caption.weight(.semibold))
                        Text(privacy.mask(CurrencyFormat.groupedYuan(expense)))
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
                    if !BillingCycle.contains(.now, in: interval) { Text("历史预算未留档").font(.caption) }
                    else if budget == 0 { Text("未设预算").font(.caption) }
                    else {
                        Text("月预算 \(privacy.mask(CurrencyFormat.shortYuan(budget)))").font(.caption2.weight(.medium))
                        if !privacy.hideAmounts {
                            BuckMeHeroMeter(value: Double(expense) / Double(budget),
                                            color: risk.mood == .hopeful ? .white : Color(hex: "#FFE2A1"))
                        }
                    }
                }
                if budget > 0 && BillingCycle.contains(.now, in: interval) {
                    let pace = BuckMeLedgerService.safeToSpend(
                        monthExpenseCents: expense,
                        budgetCents: budget,
                        now: .now,
                        cycleStartDay: sync.config.cycleStartDay
                    )
                    HStack(spacing: 6) {
                        let summary = pace.remainingBudgetCents >= 0
                            ? "剩 \(pace.daysRemaining) 天 · 日均安心花 \(privacy.mask(CurrencyFormat.shortYuan(pace.dailySafeCents)))"
                            : "剩 \(pace.daysRemaining) 天 · 已超预算 \(privacy.mask(CurrencyFormat.shortYuan(-pace.remainingBudgetCents)))"
                        Text(summary)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        Text(pace.pacingLabel)
                            .font(.caption2.bold())
                            .foregroundStyle(pace.isAheadOfPace ? Color(hex: "#FFE2A1") : .white.opacity(0.92))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                }
            }
        }
    }

    private func monthButton(_ delta: Int) -> some View {
        Button {
            month = BillingCycle.shift(month, byCycles: delta, startDay: sync.config.cycleStartDay)
            filterID = nil
            selectedDay = nil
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
            Text(privacy.mask(CurrencyFormat.groupedYuan(cents))).font(.subheadline.bold().monospacedDigit())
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

    private var filterAndSortStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(LedgerRowFilter.allCases) { item in
                        let active = rowFilter == item
                        Button {
                            rowFilter = item
                            HapticChoreographer.shared.play(.categoryDetent)
                        } label: {
                            Text(item.title)
                                .font(.caption.weight(active ? .bold : .medium))
                                .foregroundStyle(active ? BuckMeTheme.purpleDark : BuckMeTheme.ink)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(active ? BuckMeTheme.keypadOperator : BuckMeTheme.card, in: Capsule())
                                .overlay { Capsule().strokeBorder(active ? BuckMeTheme.purple : BuckMeTheme.border, lineWidth: 0.8) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollIndicators(.hidden)

            Button {
                sortOrder = sortOrder == .recent ? .amount : .recent
                HapticChoreographer.shared.play(.categoryDetent)
            } label: {
                Label(sortOrder.title, systemImage: "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BuckMeTheme.purpleDark)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(BuckMeTheme.keypadOperator, in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private func amountSortHeader(count: Int) -> some View {
        HStack {
            Text("按金额从高到低").font(.subheadline.bold()).foregroundStyle(BuckMeTheme.ink)
            Spacer()
            LedgerBadge("共 \(count) 笔")
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(BuckMeTheme.card, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
        .accessibilityAddTraits(.isHeader)
    }

    private func dayHeader(_ day: DayGroup) -> some View {
        let date = day.id.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        let weekday = day.id.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
        return HStack {
            Text("\(date) \(weekday)").font(.subheadline.bold()).foregroundStyle(BuckMeTheme.ink)
            Spacer()
            LedgerBadge("支 \(privacy.mask(CurrencyFormat.groupedYuan(LedgerBook.total(.expense, in: day.rows))))")
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(BuckMeTheme.card, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
        .accessibilityAddTraits(.isHeader)
    }

    private func dayRow(_ row: BuckMeTransaction, category: BuckMeCategory?, last: Bool, showDate: Bool = false) -> some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: last ? 16 : 0, bottomTrailingRadius: last ? 16 : 0)
        return Button { editing = row } label: {
            transactionRow(row, category: category, showDate: showDate)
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

    private func transactionRow(_ row: BuckMeTransaction, category: BuckMeCategory?, showDate: Bool = false) -> some View {
        let outgoing = row.typeRaw == BuckMeTxType.expense.rawValue || row.typeRaw == BuckMeTxType.vaultIn.rawValue
        let color = category.map { Color(hex: $0.colorHex) } ?? BuckMeTheme.muted
        return HStack(spacing: 10) {
            Image(systemName: category?.icon ?? "circle.grid.2x2").foregroundStyle(color)
                .frame(width: 36, height: 36).background(color.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(categoryName(for: row, category: category)).font(.subheadline.weight(.semibold))
                    if showDate {
                        Text(row.occurredAt.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(BuckMeTheme.muted)
                    }
                }
                if !privacy.hideAmounts && !row.note.isEmpty { Text(row.note).font(.caption).foregroundStyle(BuckMeTheme.muted).lineLimit(1) }
                HStack(spacing: 3) {
                    if row.amountCents >= 100_000 { LedgerBadge("大出血") }
                    if row.typeRaw == BuckMeTxType.vaultIn.rawValue { LedgerBadge("已锁金库") }
                    if row.id.hasPrefix("rec-") { LedgerBadge("周期固定") }
                    switch row.sourceRaw {
                    case "shortcut_ocr": LedgerBadge("识图/快捷")
                    case "apple_pay": LedgerBadge("钱包支付")
                    case "vessel_tutoring": LedgerBadge("家教同步")
                    case "vessel_vault": LedgerBadge("金库同步")
                    default: EmptyView()
                    }
                }
            }
            Spacer(minLength: 3)
            Text(privacy.mask(CurrencyFormat.groupedYuan(outgoing ? -row.amountCents : row.amountCents, signed: true)))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(outgoing ? BuckMeTheme.ink : BuckMeTheme.success)
                .lineLimit(1).minimumScaleFactor(0.65)
        }
        .foregroundStyle(BuckMeTheme.ink)
        .contentShape(Rectangle())
    }

    private func remove(_ row: BuckMeTransaction) {
        guard row.deletedAt == nil else { return }
        guard LedgerBook.permitsVaultChange(balance: LedgerBook.vaultBalance(in: vaultRows), delta: -row.vaultContributionCents)
        else { insufficientVault = true; return }
        let now = max(Date(), row.updatedAt.addingTimeInterval(0.001))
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
        let change = recent.reduce(Int64(0)) { sum, item in
            sum + BuckMeTxType.vaultContribution(type: item.row.typeRaw, cents: item.row.amountCents, deleted: false)
        }
        guard LedgerBook.permitsVaultChange(balance: LedgerBook.vaultBalance(in: vaultRows), delta: change)
        else { insufficientVault = true; return }
        for deletion in recent {
            deletion.row.deletedAt = nil
            deletion.row.updatedAt = max(now, deletion.row.updatedAt.addingTimeInterval(0.001))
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
    let rows: [BuckMeTransaction]
    let slices: [ExpenseSlice]
    let interval: DateInterval
    @Binding var filterID: String?
    @Binding var mode: LedgerChartMode
    @Binding var selectedDay: Date?
    let onBackfillDate: (Date) -> Void
    @ObservedObject var privacy: PrivacyManager

    private struct DayTotal: Identifiable {
        let id: Date
        var cents: Int64 = 0
        var income = false
        var vault = false

        var compactExpense: String {
            if cents >= 100_000 { return String(format: "¥%.1fK", Double(cents) / 100_000) }
            return String(format: "¥%.0f", Double(cents) / 100)
        }
    }

    private func dailyTotals() -> [DayTotal] {
        let calendar = Calendar.current
        var byDay: [Date: DayTotal] = [:]
        for row in rows {
            let day = calendar.startOfDay(for: row.occurredAt)
            switch BuckMeTxType(rawValue: row.typeRaw) {
            case .expense: byDay[day, default: DayTotal(id: day)].cents += row.amountCents
            case .income: byDay[day, default: DayTotal(id: day)].income = true
            case .vaultIn, .vaultOut: byDay[day, default: DayTotal(id: day)].vault = true
            case nil: break
            }
        }
        return BillingCycle.days(in: interval, calendar: calendar).map { byDay[$0] ?? DayTotal(id: $0) }
    }

    var body: some View {
        let total = LedgerBook.total(.expense, in: rows)
        VStack(alignment: .leading, spacing: 12) {
            Picker("支出图表", selection: $mode) {
                Text("分类占比").tag(LedgerChartMode.breakdown)
                Text("每日趋势").tag(LedgerChartMode.trend)
                Text("日历").tag(LedgerChartMode.calendar)
            }
            .pickerStyle(.segmented)
            Text(mode == .trend ? "仅显示筛选结果中的支出" : "按完整账期显示，不受列表筛选影响")
                .font(.caption).foregroundStyle(BuckMeTheme.muted)
            if mode == .calendar {
                calendarGrid(dailyTotals())
            } else if let focus = slices.first(where: { $0.id == filterID }) ?? slices.first {
                if privacy.hideAmounts { Label("图表金额已隐藏", systemImage: "eye.slash").font(.caption) }
                else if mode == .trend && !rows.contains(where: { $0.typeRaw == "expense" }) {
                    Text("筛选结果中没有支出").font(.subheadline).foregroundStyle(BuckMeTheme.muted)
                } else if mode == .trend { trend }
                else { donut(focus: focus, total: total) }
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        filterButton("全部", id: nil, color: BuckMeTheme.purple)
                        ForEach(slices) { slice in
                            filterButton(privacy.hideAmounts ? slice.name : "\(slice.name) \(slice.share(of: total))", id: slice.id, color: slice.color)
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
                    .accessibilityValue(privacy.mask(CurrencyFormat.groupedYuan(slice.cents)))
            }
            .chartForegroundStyleScale(domain: domain, range: colors)
            .chartLegend(.hidden)
            .accessibilityHidden(privacy.hideAmounts)
            .frame(width: 124, height: 124)
            .overlay {
                VStack(spacing: 2) {
                    Text(focus.name).font(.caption2.weight(.medium)).foregroundStyle(BuckMeTheme.muted)
                    Text(privacy.mask(focus.share(of: total))).font(.system(.title3, design: .rounded, weight: .bold))
                }
                .frame(width: 76).lineLimit(1).minimumScaleFactor(0.65)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Label(filterID == nil ? "最大支出分类" : "已选分类", systemImage: "chart.pie.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(BuckMeTheme.muted)
                Text(privacy.mask(CurrencyFormat.groupedYuan(focus.cents)))
                    .font(.system(.title3, design: .rounded, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("\(focus.name) · \(focus.count) 笔").font(.caption).foregroundStyle(BuckMeTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(BuckMeTheme.ink)
    }

    private var trend: some View {
        return Chart(dailyTotals()) { day in
            BarMark(x: .value("日期", day.id, unit: .day), y: .value("支出（元）", Double(day.cents) / 100))
                .foregroundStyle(BuckMeTheme.purple.gradient).cornerRadius(3)
                .accessibilityValue(privacy.mask(CurrencyFormat.groupedYuan(day.cents)))
        }
        .chartXScale(domain: interval.start...interval.end.addingTimeInterval(-1))
        .chartYAxis(privacy.hideAmounts ? .hidden : .automatic)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in AxisValueLabel(format: .dateTime.day()) }
        }
        .frame(height: 124)
        .accessibilityLabel("每日支出趋势")
        .accessibilityHidden(privacy.hideAmounts)
    }

    private func calendarGrid(_ days: [DayTotal]) -> some View {
        let leading = (Calendar.current.component(.weekday, from: interval.start) + 5) % 7
        return VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 4) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { label in
                    Text(label).font(.caption2.weight(.medium)).foregroundStyle(BuckMeTheme.muted)
                }
                ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 1) }
                ForEach(days) { day in calendarCell(day) }
            }
            if let day = days.first(where: { $0.id == selectedDay }) {
                Divider()
                HStack(spacing: 8) {
                    let summary = day.cents > 0 ? "支 \(privacy.mask(CurrencyFormat.groupedYuan(day.cents)))" : "暂无支出"
                    Text("\(day.id.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))) · \(summary)")
                        .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Button("清除") { selectDay(nil) }.foregroundStyle(BuckMeTheme.muted)
                    Button { onBackfillDate(day.id) } label: {
                        Text("补记这天").foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 7)
                            .background(BuckMeTheme.heroGradient, in: Capsule())
                    }
                    .disabled(day.id > .now)
                }
                .font(.caption.weight(.semibold)).buttonStyle(.plain)
            }
        }
    }

    private func calendarCell(_ day: DayTotal) -> some View {
        let date = Calendar.current.dateComponents([.month, .day], from: day.id)
        let title = date.day == 1 && day.id != interval.start ? "\(date.month!)/1" : "\(date.day!)"
        let selected = day.id == selectedDay
        return Button { selectDay(selected ? nil : day.id) } label: {
            VStack(spacing: 2) {
                Text(title).font(.caption.weight(.semibold))
                Text(day.cents > 0 ? privacy.mask(day.compactExpense) : " ")
                    .font(.system(size: 9).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                HStack(spacing: 2) {
                    if day.income { Circle().fill(BuckMeTheme.success).frame(width: 4, height: 4) }
                    if day.vault { Circle().fill(BuckMeTheme.purple).frame(width: 4, height: 4) }
                }
                .frame(height: 4)
            }
            .foregroundStyle(selected ? BuckMeTheme.purpleDark : BuckMeTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(selected ? BuckMeTheme.keypadOperator : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(date.month!)月\(date.day!)日")
        .accessibilityValue([day.cents > 0 ? "支出 \(privacy.mask(CurrencyFormat.groupedYuan(day.cents)))" : "",
                             day.income ? "有收入" : "", day.vault ? "有金库操作" : ""].filter { !$0.isEmpty }.joined(separator: "，"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selectDay(_ day: Date?) {
        selectedDay = day
        HapticChoreographer.shared.play(.categoryDetent)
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
    @State private var original: TransactionDTO
    @State private var direction: String
    @State private var occurredAt: Date
    @State private var confirmedDate: Bool
    @State private var remember = false

    init(row: BuckMeTransaction, categories: [BuckMeCategory]) {
        self.row = row
        self.categories = categories
        _original = State(initialValue: TransactionDTO(row))
        _direction = State(initialValue: row.typeRaw)
        _occurredAt = State(initialValue: min(row.occurredAt, Date()))
        _confirmedDate = State(initialValue: row.occurredAt <= Date())
        _amount = State(initialValue: LedgerAmount.editableYuan(row.amountCents))
        _categoryID = State(initialValue: row.categoryId)
        _note = State(initialValue: row.note)
    }

    private var kind: String { direction.hasPrefix("vault_") ? "vault" : direction }
    private var choices: [BuckMeCategory] {
        categories.filter { $0.kindRaw == kind && (!$0.isArchived || $0.id == original.categoryId) }
    }

    @ViewBuilder
    private var details: some View {
        if original.deletedAt != nil {
            Text("只更正已删除记录的金额，仍会保留删除标记。").font(.footnote)
        } else {
            if original.allowsDirectionChange {
                Picker("收支类型", selection: $direction) {
                    Text("支出").tag("expense")
                    Text("收入").tag("income")
                }
                .pickerStyle(.segmented)
                .onChange(of: direction) { _, _ in
                    categoryID = direction == original.type ? original.categoryId : ""
                    remember = false
                }
            }
            DatePicker("交易时间", selection: $occurredAt, in: ...Date())
                .onChange(of: occurredAt) { _, _ in confirmedDate = true }
            if !confirmedDate {
                Button("原日期在未来，确认改为上方时间") { confirmedDate = true }
            }
            Picker("分类", selection: $categoryID) {
                if !choices.contains(where: { $0.id == categoryID }) { Text("请选择分类").tag(categoryID) }
                ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
            }
            PrivateLedgerField("备注（选填）", text: $note)
            if original.categoryId != categoryID, !note.isEmpty, kind != "vault" {
                Toggle("记住该商户的分类", isOn: $remember)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("金额（元）") {
                        PrivateLedgerField("金额", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    details
                    if let errorMessage { Text(errorMessage).foregroundStyle(BuckMeTheme.danger) }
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
        guard TransactionDTO(row) == original else { errorMessage = "记录已变更，请关闭后重新核对。"; return }
        if original.deletedAt == nil {
            guard confirmedDate, occurredAt <= .now else { errorMessage = "请核对实际交易时间。"; return }
            guard choices.contains(where: { $0.id == categoryID }) else { errorMessage = "请选择对应的分类。"; return }
        }
        let contribution = BuckMeTxType.vaultContribution(type: direction, cents: cents, deleted: original.deletedAt != nil)
        if contribution != row.vaultContributionCents {
            guard let rows = try? context.fetch(FetchDescriptor<BuckMeTransaction>()),
                  LedgerBook.permitsVaultChange(balance: LedgerBook.vaultBalance(in: rows),
                                                delta: contribution - row.vaultContributionCents)
            else { errorMessage = LedgerError.insufficientVault.localizedDescription; return }
        }
        let oldCategoryID = row.categoryId
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        row.amountCents = cents
        if original.deletedAt == nil {
            row.typeRaw = direction
            row.occurredAt = occurredAt
            row.categoryId = categoryID
            row.note = trimmedNote
        }
        row.updatedAt = max(Date(), row.updatedAt.addingTimeInterval(0.001))
        row.needsSync = true
        do {
            try LedgerBook.save(context)
            if remember, categoryID != oldCategoryID, !trimmedNote.isEmpty, let type = BuckMeTxType(rawValue: row.typeRaw),
               type == .expense || type == .income {
                MerchantCategoryMemory.learn(merchantOrNote: trimmedNote, categoryId: categoryID, type: type)
            }
            dismiss()
        }
        catch { errorMessage = "改动没存上，再试一次" }
    }
}

private struct LedgerCSVTransfer: Transferable {
    let filename: String
    let csv: @MainActor @Sendable () -> String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { (item: LedgerCSVTransfer) in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(item.filename)
            let text = await item.csv()
            try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            return SentTransferredFile(url)
        }
    }
}
