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
            guard phase == .active else { return }
            let count = RecurringStore.shared.applyDue(in: context)
            if count > 0 {
                recurringNotice = "已自动记入 \(count) 笔固定账"
                HapticChoreographer.shared.play(.expenseConfirm)
            } else {
                LedgerBook.refreshSnapshot(in: context)
                Task { await LedgerBook.syncIfConfigured(in: context) }
            }
        }
    }
}

@MainActor
enum LedgerBook {
    static weak var appContainer: ModelContainer?

    static func monthRows(_ rows: [BuckMeTransaction], containing date: Date, startDay: Int? = nil) -> [BuckMeTransaction] {
        let cycle = BillingCycle.interval(containing: date, startDay: startDay ?? SyncManager.shared.config.cycleStartDay)
        return rows.filter { $0.deletedAt == nil && BillingCycle.contains($0.occurredAt, in: cycle) }
    }

    static func total(_ type: BuckMeTxType, in rows: [BuckMeTransaction]) -> Int64 {
        rows.reduce(0) { sum, row in
            row.deletedAt == nil && row.typeRaw == type.rawValue ? sum + row.amountCents : sum
        }
    }

    static func vaultBalance(in rows: [BuckMeTransaction]) -> Int64 {
        let config = SyncManager.shared.config
        return BuckMeLedgerService.macFundBalanceCents(
            from: rows, remoteBaseCents: config.lastSyncAt == nil ? nil : config.remoteMacFundCents
        )
    }

    static func checkingBalance(in rows: [BuckMeTransaction], tutoringEarned: Int64, tutoringAllocated: Int64) -> Int64 {
        // 电脑可能只发家教汇总，也可能发逐节课的收入。已划进储蓄的课费不能再算活期。
        let hasTutoringRows = rows.contains { $0.sourceRaw == "vessel_tutoring" && $0.typeRaw == BuckMeTxType.income.rawValue }
        let income = total(.income, in: rows) + (hasTutoringRows ? 0 : tutoringEarned)
        return income - tutoringAllocated - total(.expense, in: rows) - total(.vaultIn, in: rows) + total(.vaultOut, in: rows)
    }

    static func record(_ type: BuckMeTxType, cents: Int64, categoryID: String, note: String,
                       source: String = "manual", date: Date = .now,
                       in context: ModelContext, sync: Bool = true) throws {
        let row = BuckMeTransaction(typeRaw: type.rawValue, amountCents: cents, categoryId: categoryID,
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
        guard let rows = try? context.fetch(FetchDescriptor<BuckMeTransaction>()) else { return }
        SyncManager.shared.refreshWidget(transactions: rows)
    }

    static func syncIfConfigured(in context: ModelContext) async {
        let manager = SyncManager.shared
        guard !manager.config.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = await manager.syncNow(context: context)
    }
}

enum LedgerAmount {
    static func cents(_ text: String, allowZero: Bool = false) -> Int64? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !value.isEmpty, parts.count <= 2,
              value.contains(where: { $0 >= "0" && $0 <= "9" }),
              parts.allSatisfy({ $0.allSatisfy { $0 >= "0" && $0 <= "9" } }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2 else { return nil }
        let digits = String(parts[0]) + fraction + String(repeating: "0", count: 2 - fraction.count)
        guard let cents = Int64(digits), cents > 0 || allowZero else { return nil }
        return cents
    }

    static func editableYuan(_ cents: Int64) -> String {
        String(format: "%lld.%02lld", cents / 100, cents % 100)
    }
}
