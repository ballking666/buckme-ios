import Foundation
import SwiftData

struct ReceiptDraft: Identifiable {
    let id = UUID()
    var item: GeminiVisionItem
    var rowID: String { "scan-" + id.uuidString }

    static func confirmedDate(_ value: String?, now: Date = .now) -> Date? {
        guard let value, value.utf8.count == 10 else { return nil }
        let formatter = dateFormatter()
        guard let date = formatter.date(from: value), formatter.string(from: date) == value, date <= now else { return nil }
        return Calendar.current.isDate(date, inSameDayAs: now) ? now : date
    }

    static func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }

    var date: Date? { Self.confirmedDate(item.occurredDate) }

    static func possibleDuplicates(_ drafts: [Self], rows: [BuckMeTransaction]) -> Set<UUID> {
        struct Match: Hashable {
            let kind: String
            let cents: Int64
            let day: Date
            let note: String
        }
        func match(_ kind: String, _ cents: Int64, _ date: Date, _ note: String) -> Match {
            Match(kind: kind, cents: cents, day: Calendar.current.startOfDay(for: date),
                  note: note.precomposedStringWithCompatibilityMapping.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var seen = Set(rows.lazy.filter { $0.deletedAt == nil }.map { match($0.typeRaw, $0.amountCents, $0.occurredAt, $0.note) })
        var duplicates = Set<UUID>()
        for draft in drafts {
            guard let date = draft.date else { continue }
            let key = match(draft.item.type.rawValue, draft.item.amountCents, date, draft.item.merchant)
            if !seen.insert(key).inserted { duplicates.insert(draft.id) }
        }
        return duplicates
    }
}

@MainActor
enum ReceiptImport {
    enum Issue: LocalizedError {
        case invalid, alreadySaved, edited
        var errorDescription: String? {
            switch self {
            case .invalid: return "请先核对日期、金额和分类。"
            case .alreadySaved: return "该批次已有记录入账，请核对账单。"
            case .edited: return "本批次已有记录被修改，请在账单逐笔核对。"
            }
        }
    }

    static func save(_ drafts: [ReceiptDraft], categories: [BuckMeCategory], in context: ModelContext,
                     remember: Bool, persist: (@MainActor (ModelContext) throws -> Void)? = nil) throws -> [TransactionDTO] {
        guard !drafts.isEmpty, Set(drafts.map(\.id)).count == drafts.count else { throw Issue.invalid }
        let rows = try drafts.map { draft -> BuckMeTransaction in
            let item = draft.item
            guard let date = draft.date, item.type == .expense || item.type == .income,
                  (1...LedgerAmount.maximum).contains(item.amountCents),
                  categories.contains(where: { $0.id == item.categoryId && $0.kindRaw == item.type.rawValue && !$0.isArchived })
            else { throw Issue.invalid }
            guard try !LedgerBook.contains(id: draft.rowID, in: context) else { throw Issue.alreadySaved }
            return BuckMeTransaction(id: draft.rowID, typeRaw: item.type.rawValue, amountCents: item.amountCents,
                                     categoryId: item.categoryId, note: item.merchant, sourceRaw: "shortcut_ocr", occurredAt: date)
        }
        for row in rows { context.insert(row) }
        do {
            if let persist { try persist(context) } else { try LedgerBook.save(context) }
        } catch { context.rollback(); throw error }
        if remember {
            for draft in drafts where !draft.item.merchant.isEmpty {
                MerchantCategoryMemory.learn(merchantOrNote: draft.item.merchant, categoryId: draft.item.categoryId, type: draft.item.type)
            }
        }
        return rows.map(TransactionDTO.init)
    }

    static func undo(_ batch: [TransactionDTO], in context: ModelContext, sync: Bool = true) throws {
        let ids = batch.map(\.id)
        let rows = try context.fetch(FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { ids.contains($0.id) }))
        guard rows.count == ids.count, rows.allSatisfy({ row in
            batch.contains { $0.id == row.id && row.deletedAt == nil && SyncWire.micros($0.updatedAt) == SyncWire.micros(row.updatedAt)
                && $0.note == row.note && $0.amountCents == row.amountCents && $0.categoryId == row.categoryId && $0.type == row.typeRaw }
        }) else { throw Issue.edited }
        for row in rows {
            row.updatedAt = max(.now, row.updatedAt.addingTimeInterval(0.001))
            row.deletedAt = row.updatedAt
            row.needsSync = true
        }
        try LedgerBook.save(context, sync: sync)
    }
}
