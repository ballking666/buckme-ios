import Charts
import Foundation
import SwiftData
import SwiftUI

@MainActor
struct LedgerView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BuckMeTransaction.occurredAt, order: .reverse) private var transactions: [BuckMeTransaction]
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @State private var month = Date()
    @State private var search = ""
    @State private var showsTrend = false
    @State private var editing: BuckMeTransaction?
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

    private var monthRows: [BuckMeTransaction] { LedgerBook.monthRows(transactions, containing: month) }
    private var names: [String: String] { Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) }) }

    private func groups(in rows: [BuckMeTransaction], names: [String: String]) -> [DayGroup] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = rows.filter {
            query.isEmpty || $0.note.localizedCaseInsensitiveContains(query)
                || categoryName(for: $0, names: names).localizedCaseInsensitiveContains(query)
        }
        return Dictionary(grouping: matches) { Calendar.current.startOfDay(for: $0.occurredAt) }
            .map { DayGroup(id: $0.key, rows: $0.value) }.sorted { $0.id > $1.id }
    }

    var body: some View {
        let rows = monthRows
        let categoryNames = names
        let days = groups(in: rows, names: categoryNames)
        NavigationStack {
            List {
                Section {
                    monthSwitcher
                    summary(rows)
                    LedgerChart(rows: rows, month: month, names: categoryNames, showsTrend: $showsTrend)
                }
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索备注或分类", text: $search)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !search.isEmpty {
                            Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).accessibilityLabel("清除搜索")
                        }
                    }
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.rows, id: \.id) { row in
                            Button { editing = row } label: {
                                transactionRow(row, name: categoryName(for: row, names: categoryNames))
                            }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button(role: .destructive) { remove(row) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        let dayLabel = day.id.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
                        let weekday = day.id.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
                        Text("\(dayLabel) \(weekday) · 支 \(CurrencyFormat.yuan(LedgerBook.total(.expense, in: day.rows)))")
                    }
                }
                if days.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "这个月还没开账" : "没找到这笔账",
                                           systemImage: "list.bullet.rectangle")
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("账单")
            .navigationBarTitleDisplayMode(.inline)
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
            .alert("这笔改动没存上", isPresented: $failedToSave) { Button("知道了") {} }
        }
    }

    private var monthSwitcher: some View {
        HStack {
            Button { moveMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 36) }
                .accessibilityLabel("上个月")
            Spacer()
            Text(month.formatted(.dateTime.year().month().locale(Locale(identifier: "zh_CN"))))
                .font(.headline.monospacedDigit())
            Spacer()
            Button { moveMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 36) }
                .accessibilityLabel("下个月")
        }
        .buttonStyle(.borderless)
    }

    private func moveMonth(_ delta: Int) {
        let start = Calendar.current.dateInterval(of: .month, for: month)?.start ?? month
        month = Calendar.current.date(byAdding: .month, value: delta, to: start) ?? start
    }

    private func summary(_ rows: [BuckMeTransaction]) -> some View {
        let expense = LedgerBook.total(.expense, in: rows)
        let income = LedgerBook.total(.income, in: rows)
        return HStack(alignment: .top, spacing: 5) {
            totalCell("本月支出", cents: expense)
            totalCell("本月收入", cents: income)
            totalCell("结余", cents: income - expense)
        }
    }

    private func totalCell(_ label: String, cents: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(CurrencyFormat.yuan(cents)).font(.subheadline.bold().monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func categoryName(for row: BuckMeTransaction, names: [String: String]) -> String {
        if row.typeRaw == BuckMeTxType.vaultOut.rawValue { return "从金库取出" }
        return names[row.categoryId] ?? "未分类"
    }

    private func transactionRow(_ row: BuckMeTransaction, name: String) -> some View {
        let outgoing = row.typeRaw == BuckMeTxType.expense.rawValue || row.typeRaw == BuckMeTxType.vaultIn.rawValue
        let icon = categories.first { $0.id == row.categoryId }?.icon ?? "circle.grid.2x2"
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(BuckMeTheme.purple)
                .frame(width: 36, height: 36).background(BuckMeTheme.purple.opacity(0.08), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(.semibold))
                if !row.note.isEmpty { Text(row.note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 3) {
                    if row.amountCents >= 100_000 { LedgerBadge("大额直付") }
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
            Text(CurrencyFormat.yuan(outgoing ? -row.amountCents : row.amountCents, signed: true))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(outgoing ? Color.primary : BuckMeTheme.success)
                .lineLimit(1).minimumScaleFactor(0.65)
        }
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

private struct LedgerChart: View {
    let rows: [BuckMeTransaction]
    let month: Date
    let names: [String: String]
    @Binding var showsTrend: Bool

    private struct Slice: Identifiable {
        let id: String
        let cents: Int64
    }

    private func makeSlices(_ expenses: [BuckMeTransaction]) -> [Slice] {
        let grouped: [String: [BuckMeTransaction]] = Dictionary(grouping: expenses, by: \.categoryId)
        var result: [Slice] = []
        result.reserveCapacity(grouped.count)
        for (key, items) in grouped {
            let total: Int64 = items.reduce(Int64(0)) { $0 + $1.amountCents }
            result.append(Slice(id: key, cents: total))
        }
        return result.sorted { $0.cents == $1.cents ? $0.id < $1.id : $0.cents > $1.cents }
    }

    var body: some View {
        let expenses = rows.filter { $0.typeRaw == BuckMeTxType.expense.rawValue }
        VStack(alignment: .leading, spacing: 10) {
            Picker("支出图表", selection: $showsTrend) {
                Text("分类占比").tag(false)
                Text("每日趋势").tag(true)
            }
            .pickerStyle(.segmented)
            if expenses.isEmpty {
                Text("这个月还没有支出").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 70)
            } else if showsTrend {
                let totals = Dictionary(grouping: expenses) { Calendar.current.startOfDay(for: $0.occurredAt) }
                    .mapValues { $0.reduce(Int64(0)) { $0 + $1.amountCents } }
                let interval = Calendar.current.dateInterval(of: .month, for: month)
                let first = interval?.start ?? month
                let last = interval?.end.addingTimeInterval(-1) ?? month
                Chart(totals.keys.sorted(), id: \.self) { day in
                    BarMark(x: .value("日期", day, unit: .day),
                            y: .value("支出（元）", Double(totals[day] ?? 0) / 100))
                        .foregroundStyle(BuckMeTheme.purple.gradient).cornerRadius(3)
                }
                .chartXScale(domain: first...last)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisValueLabel(format: .dateTime.day())
                    }
                }
                .frame(height: 110)
                .accessibilityLabel("每日支出趋势")
            } else {
                let slices = makeSlices(expenses)
                Chart(slices) { slice in
                    SectorMark(angle: .value("支出", Double(slice.cents)), innerRadius: .ratio(0.64), angularInset: 1)
                        .foregroundStyle(by: .value("分类", names[slice.id] ?? "未分类"))
                        .accessibilityLabel(names[slice.id] ?? "未分类")
                        .accessibilityValue(CurrencyFormat.yuan(slice.cents))
                }
                .chartLegend(position: .trailing, alignment: .center, spacing: 8)
                .frame(minHeight: 120, idealHeight: 130)
                .accessibilityLabel("支出分类占比")
            }
        }
        .padding(.vertical, 4)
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
                LabeledContent("金额（元）") {
                    TextField("金额", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
                Picker("分类", selection: $categoryID) {
                    if !choices.contains(where: { $0.id == categoryID }) { Text("原分类").tag(categoryID) }
                    ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
                }
                TextField("备注（选填）", text: $note, axis: .vertical)
                if let errorMessage { Text(errorMessage).foregroundStyle(BuckMeTheme.danger) }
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
        row.amountCents = cents
        row.categoryId = categoryID
        row.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        row.updatedAt = .now
        row.needsSync = true
        do { try LedgerBook.save(context); dismiss() }
        catch { errorMessage = "改动没存上，再试一次" }
    }
}
