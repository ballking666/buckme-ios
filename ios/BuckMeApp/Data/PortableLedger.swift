import Foundation
import SwiftData

// Only portable ledger state belongs here. Device credentials, sync cursors and privacy settings stay local.
struct PortableLedger: Codable {
    struct Settings: Codable {
        let cycleStartDay: Int
        let vaultGoalCents: Int64
        let vaultGoalName: String
        let vaultAdjustmentCents: Int64
        let tutoringEarnedCents: Int64
        let tutoringAllocatedCents: Int64
        let recurringRules: [RecurringRule]
    }

    enum Issue: LocalizedError {
        case invalid, nonempty, connected
        var errorDescription: String? {
            switch self {
            case .invalid: return "备份版本、字段或数据校验失败，未更改本机账本。"
            case .nonempty: return "恢复需要空账本。本机已有流水、固定账或自定义分类，未覆盖任何记录。"
            case .connected: return "请在未连接同步服务的空账本上恢复，核对完成后再设置同步。"
            }
        }
    }

    let version: Int?
    let transactions: [TransactionDTO]
    let categories: [CategoryDTO]
    let monthlyBudgetCents: Int64
    let settings: Settings?

    init(transactions rows: [BuckMeTransaction], categories: [BuckMeCategory], config: SyncConfig,
         rules: [RecurringRule]) throws {
        version = 2
        transactions = rows.map(TransactionDTO.init)
        self.categories = categories.map(CategoryDTO.init)
        monthlyBudgetCents = config.monthlyBudgetCents
        var adjustment = config.offlineVaultAdjustmentCents ?? 0
        if config.lastSyncAt != nil {
            let balance = BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: config.remoteMacFundCents)
            let standalone = BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: nil)
            let delta = balance.subtractingReportingOverflow(standalone)
            guard !delta.overflow else { throw Issue.invalid }
            adjustment = delta.partialValue
        }
        settings = Settings(cycleStartDay: config.cycleStartDay, vaultGoalCents: config.vaultGoalCents,
                            vaultGoalName: config.vaultGoalName, vaultAdjustmentCents: adjustment,
                            tutoringEarnedCents: config.remoteTutoringEarnedCents,
                            tutoringAllocatedCents: config.remoteTutoringAllocatedCents, recurringRules: rules)
        try validate()
    }

    static func read(_ bytes: Data) throws -> Self {
        guard let backup = try? SyncWire.decode(Self.self, from: bytes) else { throw Issue.invalid }
        try backup.validate()
        return backup
    }

    private func validate() throws {
        guard (version == 2 && settings != nil) || (version == nil && settings == nil),
              (0...LedgerAmount.maximum).contains(monthlyBudgetCents),
              Set(transactions.map(\.id)).count == transactions.count,
              Set(categories.map(\.id)).count == categories.count else { throw Issue.invalid }
        var kinds: [String: String] = [:]
        for category in categories {
            guard !category.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !category.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ["expense", "income", "vault"].contains(category.kind),
                  category.sortOrder.magnitude <= UInt(LedgerAmount.maximum) else { throw Issue.invalid }
            kinds[category.id] = category.kind
        }
        func matches(_ type: String, _ category: String) -> Bool {
            guard let kind = BuckMeTxType(rawValue: type) else { return false }
            return kinds[category] == (kind == .vaultIn || kind == .vaultOut ? "vault" : type)
        }
        var total: Int64 = 0
        for row in transactions {
            guard !row.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...LedgerAmount.maximum).contains(row.amountCents), matches(row.type, row.categoryId),
                  ["manual", "shortcut_ocr", "apple_pay", "vessel_tutoring", "vessel_vault"].contains(row.source)
            else { throw Issue.invalid }
            if row.deletedAt == nil {
                let sum = total.addingReportingOverflow(row.amountCents)
                guard !sum.overflow else { throw Issue.invalid }
                total = sum.partialValue
            }
        }
        guard let settings else { return }
        let rules = settings.recurringRules
        guard (1...28).contains(settings.cycleStartDay),
              (10_000...LedgerAmount.maximum).contains(settings.vaultGoalCents),
              !settings.vaultGoalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (0...LedgerAmount.maximum).contains(settings.tutoringEarnedCents),
              (0...LedgerAmount.maximum).contains(settings.tutoringAllocatedCents),
              settings.vaultAdjustmentCents.magnitude <= UInt64(LedgerAmount.maximum),
              total <= Int64.max - 2 * LedgerAmount.maximum,
              Set(rules.map(\.id)).count == rules.count else { throw Issue.invalid }
        let format = ReceiptDraft.dateFormatter()
        for rule in rules {
            guard !rule.id.isEmpty, !rule.title.isEmpty, (1...LedgerAmount.maximum).contains(rule.amountCents),
                  rule.cadence == rule.cadence.clamped, rule.typeRaw != "vault_out", matches(rule.typeRaw, rule.categoryId)
            else { throw Issue.invalid }
            if let key = rule.lastAppliedKey {
                guard let date = format.date(from: key), format.string(from: date) == key else { throw Issue.invalid }
            }
        }
    }

    @MainActor
    func restore(in context: ModelContext, sync: SyncManager, recurring: RecurringStore) throws {
        try validate()
        guard !sync.isSyncing, sync.config.baseURLString.isEmpty else { throw Issue.connected }
        let catalog = try context.fetch(FetchDescriptor<BuckMeCategory>())
        let seeds = Set(BuckMeCategory.defaultSeeds.map(\.id))
        guard try context.fetchCount(FetchDescriptor<BuckMeTransaction>()) == 0, recurring.rules.isEmpty,
              catalog.allSatisfy({ seeds.contains($0.id) && !$0.isArchived && $0.updatedAt == Date(timeIntervalSince1970: 0) })
        else { throw Issue.nonempty }
        let existing = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        for dto in categories {
            let row = existing[dto.id] ?? BuckMeCategory(id: dto.id, name: dto.name, icon: dto.icon, kindRaw: dto.kind)
            row.name = dto.name
            row.icon = dto.icon
            row.kindRaw = dto.kind
            row.colorHex = dto.colorHex
            row.sortOrder = dto.sortOrder
            row.isArchived = dto.isArchived
            row.updatedAt = dto.updatedAt
            row.syncedAt = nil
            if existing[dto.id] == nil { context.insert(row) }
        }
        for dto in transactions {
            context.insert(BuckMeTransaction(id: dto.id, typeRaw: dto.type, amountCents: dto.amountCents,
                categoryId: dto.categoryId, note: dto.note, sourceRaw: dto.source, occurredAt: dto.occurredAt,
                updatedAt: dto.updatedAt, deletedAt: dto.deletedAt, needsSync: true))
        }
        do { try context.save() } catch { context.rollback(); throw error }
        var config = SyncConfig(monthlyBudgetCents: monthlyBudgetCents, pendingBudgetCents: monthlyBudgetCents)
        if let settings {
            config.cycleStartDay = settings.cycleStartDay
            config.vaultGoalCents = settings.vaultGoalCents
            config.vaultGoalName = settings.vaultGoalName
            config.offlineVaultAdjustmentCents = settings.vaultAdjustmentCents
            config.remoteTutoringEarnedCents = settings.tutoringEarnedCents
            config.remoteTutoringAllocatedCents = settings.tutoringAllocatedCents
            recurring.restore(settings.recurringRules)
        }
        sync.config = config
        if let rows = try? context.fetch(FetchDescriptor<BuckMeTransaction>()) { sync.refreshWidget(transactions: rows) }
    }
}
