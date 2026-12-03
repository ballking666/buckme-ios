import Combine
import Foundation
import SwiftData

struct SyncConfig: Codable {
    var baseURLString = ""
    var monthlyBudgetCents: Int64 = 300_000
    var lastSyncAt: String?
    var remoteMacFundCents: Int64 = 0
    var remoteTutoringEarnedCents: Int64 = 0
    var remoteTutoringAllocatedCents: Int64 = 0
    var pendingBudgetCents: Int64?
}

enum SyncWire {
    // Vessel may use microseconds, while the worker also accepts whole seconds and milliseconds.
    static func micros(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000_000).rounded()) }

    static func timestamp(_ date: Date) -> String {
        let microseconds = micros(date)
        let fraction = (microseconds % 1_000_000 + 1_000_000) % 1_000_000
        let seconds = (microseconds - fraction) / 1_000_000
        let whole = Date(timeIntervalSince1970: Double(seconds)).formatted(.iso8601)
        return whole.dropLast() + String(format: ".%06dZ", Int(fraction))
    }

    static func date(_ text: String) -> Date? {
        let format = Date.ISO8601FormatStyle(timeZoneSeparator: .colon)
        guard let point = text.firstIndex(of: ".") else { return try? format.parse(text) }
        let tail = text[text.index(after: point)...]
        let digits = tail.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count), let fraction = Double("0." + digits),
              let second = try? format.parse(String(text[..<point]) + tail.dropFirst(digits.count)) else { return nil }
        return second.addingTimeInterval(fraction)
    }

    static func encode<T: Encodable>(_ value: T, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(timestamp(date))
        }
        if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = date(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "时间戳格式有误")
            }
            return date
        }
        return try decoder.decode(type, from: data)
    }
}

struct CategoryDTO: Codable, Equatable {
    let id, name, icon, kind, colorHex: String
    let sortOrder: Int
    let isArchived: Bool
    let updatedAt: Date

    init(_ row: BuckMeCategory) {
        id = row.id
        name = row.name
        icon = row.icon
        kind = row.kindRaw
        colorHex = row.colorHex
        sortOrder = row.sortOrder
        isArchived = row.isArchived
        updatedAt = row.updatedAt
    }

    fileprivate func apply(to row: BuckMeCategory) {
        row.name = name
        row.icon = icon
        row.kindRaw = kind
        row.colorHex = colorHex
        row.sortOrder = sortOrder
        row.isArchived = isArchived
        row.updatedAt = updatedAt
        row.syncedAt = updatedAt
    }
}

struct TransactionDTO: Codable, Equatable {
    let id, type: String
    let amountCents: Int64
    let categoryId, note, source: String
    let occurredAt, updatedAt: Date
    let deletedAt: Date?

    init(_ row: BuckMeTransaction) {
        id = row.id
        type = row.typeRaw
        amountCents = row.amountCents
        categoryId = row.categoryId
        note = row.note
        source = row.sourceRaw
        occurredAt = row.occurredAt
        updatedAt = row.updatedAt
        deletedAt = row.deletedAt
    }

    func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: CodingKeys.self)
        try data.encode(id, forKey: .id)
        try data.encode(type, forKey: .type)
        try data.encode(amountCents, forKey: .amountCents)
        try data.encode(categoryId, forKey: .categoryId)
        try data.encode(note, forKey: .note)
        try data.encode(source, forKey: .source)
        try data.encode(occurredAt, forKey: .occurredAt)
        try data.encode(updatedAt, forKey: .updatedAt)
        try data.encode(deletedAt, forKey: .deletedAt)
    }

    fileprivate var vaultContribution: Int64 {
        BuckMeTxType.vaultContribution(type: type, cents: amountCents, deleted: deletedAt != nil)
    }

    fileprivate func apply(to row: BuckMeTransaction) {
        row.typeRaw = type
        row.amountCents = amountCents
        row.categoryId = categoryId
        row.note = note
        row.sourceRaw = source
        row.occurredAt = occurredAt
        row.updatedAt = updatedAt
        row.deletedAt = deletedAt
        row.needsSync = false
        row.syncedVaultContributionCents = vaultContribution
    }
}

struct SyncPush: Encodable {
    let transactions: [TransactionDTO]
    let categories: [CategoryDTO]
    let monthlyBudgetCents: Int64?
}

private struct PushReply: Decodable {
    let ok: Bool
    let acceptedTxIds, acceptedCategoryIds: [String]
}

private struct VaultSummary: Decodable {
    let macFundCents, tutoringEarnedCents, tutoringAllocatedCents, monthlyBudgetCents: Int64
    let updatedAt: Date
}

private struct PullReply: Decodable {
    let ok: Bool
    let serverTime: String
    let transactions: [TransactionDTO]
    let categories: [CategoryDTO]
    let vault: VaultSummary
}

private enum SyncFailure: LocalizedError {
    case address, credentialsChanged, unauthorized, offline, timeout, connection, server(Int), response

    var errorDescription: String? {
        switch self {
        case .address: return "先填好服务器地址，局域网也可以。"
        case .credentialsChanged: return "连接设置已更改，请用新设置同步。"
        case .unauthorized: return "服务器没认出这把钥匙，请核对令牌。"
        case .offline: return "现在没网，这几笔先留在手机里。"
        case .timeout: return "服务器回话慢了点，稍后再试。"
        case .connection: return "没连上服务器，请看看地址和网络。"
        case let .server(status): return "服务器暂时没能处理这笔同步（\(status)）。"
        case .response: return "服务器回传的账本格式有误，本地记录仍然保留。"
        }
    }
}

private final class SyncRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url, next = request.url
        let sameOrigin = original?.scheme == next?.scheme && original?.host == next?.host && original?.port == next?.port
        completionHandler(sameOrigin ? request : nil)
    }
}

@MainActor final class SyncManager: ObservableObject {
    static let shared = SyncManager()
    @Published var config: SyncConfig {
        didSet {
            if let bytes = try? JSONEncoder().encode(config) { UserDefaults.standard.set(bytes, forKey: Self.configKey) }
        }
    }
    @Published var isSyncing = false
    @Published var lastStatusMessage = "账本已就位"

    private static let configKey = "buckme.sync.config"
    private let session: URLSession
    private var connectionVersion = 0
    private var activeSync: Task<Bool, Never>?
    private var syncAgain = false
    private var account: String { config.baseURLString.isEmpty ? "unconfigured" : config.baseURLString }

    private init() {
        let bytes = UserDefaults.standard.data(forKey: Self.configKey)
        config = bytes.flatMap { try? JSONDecoder().decode(SyncConfig.self, from: $0) } ?? SyncConfig()
        let settings = URLSessionConfiguration.ephemeral
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.httpShouldSetCookies = false
        settings.timeoutIntervalForRequest = 20
        session = URLSession(configuration: settings, delegate: SyncRedirects(), delegateQueue: nil)
    }

    func saveToken(_ token: String) {
        do {
            try KeychainStore.write(token.trimmingCharacters(in: .whitespacesAndNewlines), account: account)
            connectionVersion += 1
        } catch { lastStatusMessage = error.localizedDescription }
    }

    func loadToken() -> String { (try? KeychainStore.read(account: account)) ?? "" }

    func saveBaseURL(_ url: String) {
        var address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        guard address != config.baseURLString else { return }
        guard address.isEmpty || Self.baseURL(address) != nil else {
            lastStatusMessage = SyncFailure.address.localizedDescription
            return
        }
        if config.baseURLString.isEmpty, !address.isEmpty {
            do {
                let staged = try KeychainStore.read(account: account)
                if !staged.isEmpty {
                    try KeychainStore.write(staged, account: address)
                    try KeychainStore.write("", account: account)
                }
            } catch {
                lastStatusMessage = error.localizedDescription
                return
            }
        }
        connectionVersion += 1
        var next = SyncConfig()
        next.baseURLString = address
        next.monthlyBudgetCents = config.monthlyBudgetCents
        next.pendingBudgetCents = config.pendingBudgetCents
        config = next
    }

    func saveMonthlyBudget(_ cents: Int64) {
        guard cents >= 0, config.monthlyBudgetCents != cents else { return }
        var next = config
        next.monthlyBudgetCents = cents
        next.pendingBudgetCents = cents
        config = next
        let cached = BuckMeWidgetSnapshot.loadShared()
        let calendar = Calendar.current
        let today = calendar.isDateInToday(cached.updatedAt) ? cached.todayExpenseCents : 0
        let month = calendar.isDate(cached.updatedAt, equalTo: .now, toGranularity: .month) ? cached.monthExpenseCents : 0
        let mood = BuckMeLedgerService.riskProfile(monthExpenseCents: month, budgetCents: cents).mood
        BuckMeLedgerService.writeWidgetSnapshot(todayExpenseCents: today, monthExpenseCents: month,
            budgetCents: cents, macFundCents: cached.macFundCents, mood: mood)
    }

    private static func baseURL(_ text: String) -> URL? {
        guard let parts = URLComponents(string: text), ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        return parts.url
    }

    private func request(_ action: String, base: URL, token: String, since: String? = nil, body: Data? = nil) async throws -> Data {
        let url = base.appendingPathComponent("api/buckme/sync").appendingPathComponent(action)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw SyncFailure.address }
        if let since { parts.queryItems = [URLQueryItem(name: "since", value: since)] }
        guard let endpoint = parts.url else { throw SyncFailure.address }
        var request = URLRequest(url: endpoint)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet: throw SyncFailure.offline
            case .timedOut: throw SyncFailure.timeout
            default: throw SyncFailure.connection
            }
        }
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.response }
        if [401, 403].contains(http.statusCode) { throw SyncFailure.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw SyncFailure.server(http.statusCode) }
        return data
    }

    func testConnection() async -> Result<String, Error> {
        do {
            guard let base = Self.baseURL(config.baseURLString) else { throw SyncFailure.address }
            let version = connectionVersion
            let data = try await request("pull", base: base, token: KeychainStore.read(account: account), since: config.lastSyncAt)
            guard version == connectionVersion else { throw SyncFailure.credentialsChanged }
            let reply = try SyncWire.decode(PullReply.self, from: data)
            guard reply.ok, SyncWire.date(reply.serverTime) != nil else { throw SyncFailure.response }
            return .success("连上了，两端可以对账。")
        } catch is DecodingError { return .failure(SyncFailure.response) }
        catch { return .failure(error) }
    }

    func syncNow(context: ModelContext) async -> Bool {
        if let activeSync {
            syncAgain = true
            return await activeSync.value
        }
        isSyncing = true
        let task = Task { @MainActor in
            var success: Bool
            repeat {
                syncAgain = false
                do {
                    let pending = try await syncOnce(context: context)
                    lastStatusMessage = pending ? "已收到服务器账本，本地还有改动待上传" : "账本已对齐"
                    success = true
                } catch {
                    if error is DecodingError { lastStatusMessage = SyncFailure.response.localizedDescription }
                    else if let known = error as? LocalizedError, let message = known.errorDescription { lastStatusMessage = message }
                    else { lastStatusMessage = "这次没能对上账，请稍后再试。" }
                    success = false
                }
            } while syncAgain
            activeSync = nil
            isSyncing = false
            return success
        }
        activeSync = task
        return await task.value
    }

    private func syncOnce(context: ModelContext) async throws -> Bool {
        guard let base = Self.baseURL(config.baseURLString) else { throw SyncFailure.address }
        let token = try KeychainStore.read(account: account)
        let version = connectionVersion
        var cursor = config.lastSyncAt
        let budget = config.pendingBudgetCents
        if context.hasChanges { try context.save() }
        let txs = try context.fetch(FetchDescriptor<BuckMeTransaction>())
        let cats = try context.fetch(FetchDescriptor<BuckMeCategory>())
        let sent = SyncPush(transactions: txs.filter { cursor == nil || $0.needsSync }.map(TransactionDTO.init),
                            categories: cats.filter { cursor == nil || $0.syncedAt != $0.updatedAt }.map(CategoryDTO.init),
                            monthlyBudgetCents: budget)
        var acceptedTx = Set<String>(), acceptedCats = Set<String>()
        if !sent.transactions.isEmpty || !sent.categories.isEmpty || budget != nil {
            let data = try await request("push", base: base, token: token, body: SyncWire.encode(sent))
            let ack = try SyncWire.decode(PushReply.self, from: data)
            guard ack.ok else { throw SyncFailure.response }
            acceptedTx = Set(ack.acceptedTxIds)
            acceptedCats = Set(ack.acceptedCategoryIds)
            // A rejected stale local row may predate the cursor. Fetch the winner in that case.
            if sent.transactions.contains(where: { !acceptedTx.contains($0.id) }) ||
               sent.categories.contains(where: { !acceptedCats.contains($0.id) }) { cursor = nil }
        }
        guard version == connectionVersion else { throw SyncFailure.credentialsChanged }
        let data = try await request("pull", base: base, token: token, since: cursor)
        let pull = try SyncWire.decode(PullReply.self, from: data)
        guard version == connectionVersion else { throw SyncFailure.credentialsChanged }
        guard pull.ok, SyncWire.date(pull.serverTime) != nil, pull.vault.monthlyBudgetCents >= 0,
              pull.transactions.allSatisfy({ $0.amountCents > 0 && BuckMeTxType(rawValue: $0.type) != nil })
        else { throw SyncFailure.response }

        // A save may have happened while either request was in flight. Re-fetch before acknowledging.
        if context.hasChanges { try context.save() }
        var rows = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<BuckMeTransaction>()).map { ($0.id, $0) })
        var categories = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<BuckMeCategory>()).map { ($0.id, $0) })
        var editedTx = Set<String>(), editedCats = Set<String>()
        for tx in sent.transactions where acceptedTx.contains(tx.id) {
            guard let row = rows[tx.id] else { continue }
            row.syncedVaultContributionCents = tx.vaultContribution
            row.needsSync = TransactionDTO(row) != tx
            if row.needsSync { editedTx.insert(tx.id) }
        }
        for cat in sent.categories where acceptedCats.contains(cat.id) {
            guard let row = categories[cat.id] else { continue }
            if CategoryDTO(row) == cat { row.syncedAt = row.updatedAt }
            else { row.syncedAt = nil; editedCats.insert(cat.id) }
        }
        // At the same wire timestamp, an edit made after upload still needs its own push.
        func wins(_ remote: Date, _ local: Date, edited: Bool) -> Bool {
            let incoming = SyncWire.micros(remote), current = SyncWire.micros(local)
            return incoming > current || (incoming == current && !edited)
        }
        for tx in pull.transactions {
            if let row = rows[tx.id] {
                row.syncedVaultContributionCents = tx.vaultContribution
                if wins(tx.updatedAt, row.updatedAt, edited: editedTx.contains(tx.id)) { tx.apply(to: row) }
            } else {
                let row = BuckMeTransaction(id: tx.id, typeRaw: tx.type, amountCents: tx.amountCents, categoryId: tx.categoryId)
                tx.apply(to: row)
                context.insert(row)
                rows[tx.id] = row
            }
        }
        for cat in pull.categories {
            if let row = categories[cat.id] {
                if wins(cat.updatedAt, row.updatedAt, edited: editedCats.contains(cat.id)) { cat.apply(to: row) }
            } else {
                let row = BuckMeCategory(id: cat.id, name: cat.name, icon: cat.icon, kindRaw: cat.kind)
                cat.apply(to: row)
                context.insert(row)
                categories[cat.id] = row
            }
        }
        do { try context.save() } catch { context.rollback(); throw error }
        var next = config
        next.lastSyncAt = pull.serverTime
        next.remoteMacFundCents = pull.vault.macFundCents
        next.remoteTutoringEarnedCents = pull.vault.tutoringEarnedCents
        next.remoteTutoringAllocatedCents = pull.vault.tutoringAllocatedCents
        if next.pendingBudgetCents == budget {
            next.monthlyBudgetCents = pull.vault.monthlyBudgetCents
            next.pendingBudgetCents = nil
        }
        config = next
        refreshWidget(transactions: Array(rows.values))
        return next.pendingBudgetCents != nil || rows.values.contains(where: \.needsSync)
            || categories.values.contains(where: { $0.syncedAt != $0.updatedAt })
    }

    func refreshWidget(transactions: [BuckMeTransaction]) {
        let stats = BuckMeStoreStats(transactions: transactions,
            remoteBaseCents: config.lastSyncAt == nil ? nil : config.remoteMacFundCents)
        let budget = config.monthlyBudgetCents
        let mood = BuckMeLedgerService.riskProfile(monthExpenseCents: stats.monthExpenseCents, budgetCents: budget).mood
        BuckMeLedgerService.writeWidgetSnapshot(todayExpenseCents: stats.todayExpenseCents,
            monthExpenseCents: stats.monthExpenseCents, budgetCents: budget, macFundCents: stats.macFundCents, mood: mood)
    }
}
