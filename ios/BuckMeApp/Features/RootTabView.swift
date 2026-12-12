import Foundation
import SwiftData
import SwiftUI

@MainActor
struct RootTabView: View {
    @Binding var selectedTab: Int
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var quickLogPresetDate: Date?
    @State private var recurringNotice: String?
    @ObservedObject private var lock = AppLockManager.shared

    private var visibleNotice: String? {
        scenePhase == .active && !lock.isLocked ? recurringNotice : nil
    }

    init(selectedTab: Binding<Int>) { _selectedTab = selectedTab }

    var body: some View {
        TabView(selection: $selectedTab) {
            QuickLogView(quickLogPresetDate: $quickLogPresetDate)
                .tabItem { Label("记一笔", systemImage: "plus.circle.fill") }
                .tag(0)
            LedgerView { day in
                quickLogPresetDate = day
                selectedTab = 0
            }
                .tabItem { Label("账单", systemImage: "list.bullet.rectangle") }
                .tag(1)
            VaultView()
                .tabItem { Label("金库", systemImage: "lock.square.stack.fill") }
                .tag(2)
        }
        .tint(BuckMeTheme.purple)
        .overlay(alignment: .top) {
            if let visibleNotice {
                Text(visibleNotice).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .foregroundStyle(BuckMeTheme.canvas).background(BuckMeTheme.ink, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .task(id: visibleNotice) {
            guard visibleNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            recurringNotice = nil
        }
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .onAppear { LedgerBook.appContainer = context.container }
        .onChange(of: selectedTab) { _, _ in
            HapticChoreographer.shared.play(.categoryDetent)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { activate() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if scenePhase == .active { activate() }
        }
    }

    private func activate() {
        let count = RecurringStore.shared.applyDue(in: context)
        if let error = RecurringStore.shared.lastError {
            recurringNotice = error
        } else if count > 0 {
            recurringNotice = "已自动记入 \(count) 笔固定账"
            HapticChoreographer.shared.play(.expenseConfirm)
        } else {
            LedgerBook.refreshSnapshot(in: context)
            Task { await LedgerBook.syncIfConfigured(in: context) }
        }
    }
}

@MainActor
enum LedgerBook {
    static weak var appContainer: ModelContainer?

    static func periodQuery(_ interval: DateInterval, now: Date = .now) -> FetchDescriptor<BuckMeTransaction> {
        let start = interval.start, end = interval.end
        let maximum = LedgerAmount.maximum, minimum: Int64 = 1
        let filter = #Predicate<BuckMeTransaction> { row in
            (row.deletedAt == nil && ((row.occurredAt >= start && row.occurredAt < end) || row.occurredAt > now))
                || row.amountCents < minimum || row.amountCents > maximum
        }
        return FetchDescriptor(predicate: filter, sortBy: [SortDescriptor(\.occurredAt, order: .reverse)])
    }

    static func vaultQuery() -> FetchDescriptor<BuckMeTransaction> {
        let kinds = ["vault_in", "vault_out"]
        let zero: Int64 = 0
        let filter = #Predicate<BuckMeTransaction> { row in
            kinds.contains(row.typeRaw) || row.syncedVaultContributionCents != zero
        }
        return FetchDescriptor(predicate: filter)
    }

    static func monthRows(_ rows: [BuckMeTransaction], containing date: Date, startDay: Int? = nil,
                          now: Date = .now) -> [BuckMeTransaction] {
        let cycle = BillingCycle.interval(containing: date, startDay: startDay ?? SyncManager.shared.config.cycleStartDay)
        return rows.filter { $0.deletedAt == nil && $0.hasValidAmount && $0.occurredAt <= now && BillingCycle.contains($0.occurredAt, in: cycle) }
    }

    static func total(_ type: BuckMeTxType, in rows: [BuckMeTransaction]) -> Int64 {
        rows.reduce(0) { sum, row in
            row.deletedAt == nil && row.hasValidAmount && row.typeRaw == type.rawValue ? sum + row.amountCents : sum
        }
    }

    static func vaultBalance(in rows: [BuckMeTransaction]) -> Int64 {
        let config = SyncManager.shared.config
        return BuckMeLedgerService.macFundBalanceCents(
            from: rows, remoteBaseCents: config.lastSyncAt == nil ? nil : config.remoteMacFundCents
        ) + (config.lastSyncAt == nil ? config.offlineVaultAdjustmentCents ?? 0 : 0)
    }

    static func permitsVaultChange(balance: Int64, delta: Int64) -> Bool {
        let (after, overflow) = balance.addingReportingOverflow(delta)
        return !overflow && after >= min(0, balance) && after <= max(balance, LedgerAmount.maximum)
    }

    // Keep an explicit deletion excluded even when an older aggregate still includes the lesson.
    static func tutoringCoverage(in rows: [BuckMeTransaction], earned: Int64) -> (unitemized: Int64, review: Bool) {
        let lessons = rows.filter { $0.hasValidAmount && $0.sourceRaw == "vessel_tutoring" && $0.typeRaw == BuckMeTxType.income.rawValue }
        let gross = lessons.reduce(Int64(0)) { $0 + $1.amountCents }
        return (max(0, earned - gross), !lessons.isEmpty && earned > 0
            && (gross != earned || lessons.contains { $0.deletedAt != nil }))
    }

    static func checkingBalance(in rows: [BuckMeTransaction], tutoringEarned: Int64, tutoringAllocated: Int64) -> Int64 {
        // 电脑可能只发家教汇总，也可能发逐节课的收入。已划进储蓄的课费不能再算活期。
        let now = Date()
        let actual = rows.filter { $0.occurredAt <= now }
        let coverage = tutoringCoverage(in: actual, earned: tutoringEarned)
        let income = total(.income, in: actual) + coverage.unitemized
        return income - tutoringAllocated - total(.expense, in: actual) - total(.vaultIn, in: actual) + total(.vaultOut, in: actual)
    }

    static func contains(id: String, in context: ModelContext) throws -> Bool {
        var descriptor = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try !context.fetch(descriptor).isEmpty
    }

    static func record(_ type: BuckMeTxType, cents: Int64, categoryID: String, note: String,
                       source: String = "manual", date: Date = .now,
                       in context: ModelContext, sync: Bool = true, id: String = UUID().uuidString) throws {
        guard (1...LedgerAmount.maximum).contains(cents) else { throw LedgerError.invalidAmount }
        if type == .vaultOut || type == .vaultIn {
            let rows = try context.fetch(vaultQuery())
            guard permitsVaultChange(balance: vaultBalance(in: rows), delta: type == .vaultIn ? cents : -cents)
            else { throw LedgerError.insufficientVault }
        }
        let row = BuckMeTransaction(id: id, typeRaw: type.rawValue, amountCents: cents, categoryId: categoryID,
                                    note: note, sourceRaw: source, occurredAt: date)
        context.insert(row)
        try save(context, sync: sync)
    }

    static func save(_ context: ModelContext, sync: Bool = true) throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        refreshSnapshot(in: context)
        if sync { Task { await syncIfConfigured(in: context) } }
    }

    static func refreshSnapshot(in context: ModelContext) {
        let sync = SyncManager.shared
        guard !BuckMeWidgetSnapshot.sharedIsPrivate else { return }
        sync.refreshWidget(in: context)
    }

    static func syncIfConfigured(in context: ModelContext) async {
        let manager = SyncManager.shared
        guard !manager.config.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = await manager.syncNow(context: context)
    }
}

enum LedgerError: LocalizedError {
    case invalidAmount, insufficientVault

    var errorDescription: String? {
        switch self {
        case .invalidAmount: return "金额超出可记账范围，请核对后重试。"
        case .insufficientVault: return "改动后金库余额不足，请先核对存取记录。"
        }
    }
}

enum LedgerAmount {
    static let maximum: Int64 = 9_007_199_254_740_991
    static func cents(_ text: String, allowZero: Bool = false) -> Int64? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !value.isEmpty, parts.count <= 2,
              value.contains(where: { $0 >= "0" && $0 <= "9" }),
              parts.allSatisfy({ $0.allSatisfy { $0 >= "0" && $0 <= "9" } }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2 else { return nil }
        let digits = String(parts[0]) + fraction + String(repeating: "0", count: 2 - fraction.count)
        guard let cents = Int64(digits), cents <= maximum, cents > 0 || allowZero else { return nil }
        return cents
    }

    static func editableYuan(_ cents: Int64) -> String {
        String(format: "%lld.%02lld", cents / 100, cents % 100)
    }
}
