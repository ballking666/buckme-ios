import Foundation
import SwiftData

enum BuckMeTxType: String, Codable, CaseIterable {
    case expense, income, vaultIn = "vault_in", vaultOut = "vault_out"

    static func vaultContribution(type: String, cents: Int64, deleted: Bool) -> Int64 {
        guard !deleted else { return 0 }
        switch BuckMeTxType(rawValue: type) {
        case .vaultIn: return cents
        case .vaultOut: return -cents
        default: return 0
        }
    }
}

@Model final class BuckMeCategory {
    @Attribute(.unique) var id: String
    var name: String
    var icon: String
    var kindRaw: String
    var colorHex: String
    var sortOrder: Int
    var isArchived: Bool
    var updatedAt: Date
    // Category editors set updatedAt. Keep the acknowledged revision independently.
    var syncedAt: Date?

    init(id: String = UUID().uuidString, name: String, icon: String, kindRaw: String,
         colorHex: String = "#6228BA", sortOrder: Int = 0, isArchived: Bool = false,
         updatedAt: Date = .now) {
        self.id = id
        self.name = name
        self.icon = icon
        self.kindRaw = kindRaw
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.isArchived = isArchived
        self.updatedAt = updatedAt
    }

    static let defaultSeeds: [(id: String, name: String, icon: String, kind: String, colorHex: String, sortOrder: Int)] = [
        ("food", "餐饮", "fork.knife", "expense", "#BD684F", 0),
        ("coffee", "奶茶咖啡", "cup.and.saucer.fill", "expense", "#936948", 1),
        ("snacks", "零食便利", "takeoutbag.and.cup.and.straw.fill", "expense", "#D4823B", 2),
        ("transport", "交通", "tram.fill", "expense", "#4276A4", 3),
        ("shopping", "购物", "bag.fill", "expense", "#A75481", 4),
        ("daily", "日用", "house.fill", "expense", "#60794D", 5),
        ("fun", "娱乐", "gamecontroller.fill", "expense", "#8153AB", 6),
        ("digital", "数码订阅", "apps.iphone", "expense", "#4A65C2", 7),
        ("social", "人情社交", "gift.fill", "expense", "#C95B7A", 8),
        ("study", "学习办公", "book.fill", "expense", "#4B7F83", 9),
        ("medical", "医疗", "cross.case.fill", "expense", "#B34459", 10),
        ("other_expense", "其他支出", "ellipsis.circle.fill", "expense", "#7A7485", 11),
        ("tutoring_income", "家教收入", "graduationcap.fill", "income", "#1F8A5B", 12),
        ("other_income", "其他收入", "banknote.fill", "income", "#357D72", 13),
        ("vault_transfer", "锁进金库", "lock.fill", "vault", "#6228BA", 14)
    ]
}

@Model final class BuckMeTransaction {
    @Attribute(.unique) var id: String
    var typeRaw: String
    var amountCents: Int64
    var categoryId: String
    var note: String
    var sourceRaw: String
    var occurredAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool
    // Remote vault totals already include this amount, even if the local row was edited or deleted.
    var syncedVaultContributionCents: Int64 = 0

    init(id: String = UUID().uuidString, typeRaw: String, amountCents: Int64,
         categoryId: String, note: String = "", sourceRaw: String = "manual",
         occurredAt: Date = .now, updatedAt: Date = .now, deletedAt: Date? = nil, needsSync: Bool = true) {
        self.id = id
        self.typeRaw = typeRaw
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.note = note
        self.sourceRaw = sourceRaw
        self.occurredAt = occurredAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.needsSync = needsSync
        if !needsSync { syncedVaultContributionCents = vaultContributionCents }
    }

    var vaultContributionCents: Int64 {
        BuckMeTxType.vaultContribution(type: typeRaw, cents: amountCents, deleted: deletedAt != nil)
    }
}
