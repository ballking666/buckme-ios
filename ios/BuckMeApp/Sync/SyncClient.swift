import Combine
import Foundation
import SwiftData

struct SyncConfig: Codable {
    var baseURLString = ""
    var monthlyBudgetCents: Int64 = 300_000
    var cycleStartDay: Int = 1
    var lastSyncAt: String?
    var remoteMacFundCents: Int64 = 0
    var remoteTutoringEarnedCents: Int64 = 0
    var remoteTutoringAllocatedCents: Int64 = 0
    var pendingBudgetCents: Int64?
    var vaultGoalCents: Int64 = 2_500_000
    var vaultGoalName: String = "储备金库"

    enum CodingKeys: String, CodingKey {
        case baseURLString, monthlyBudgetCents, lastSyncAt, remoteMacFundCents
        case remoteTutoringEarnedCents, remoteTutoringAllocatedCents, pendingBudgetCents
        case vaultGoalCents, vaultGoalName, cycleStartDay
    }

    init(baseURLString: String = "", monthlyBudgetCents: Int64 = 300_000, lastSyncAt: String? = nil,
         remoteMacFundCents: Int64 = 0, remoteTutoringEarnedCents: Int64 = 0,
         remoteTutoringAllocatedCents: Int64 = 0, pendingBudgetCents: Int64? = nil,
         vaultGoalCents: Int64 = 2_500_000, vaultGoalName: String = "储备金库", cycleStartDay: Int = 1) {
        self.baseURLString = baseURLString
        self.monthlyBudgetCents = monthlyBudgetCents
        self.cycleStartDay = BillingCycle.clampedStartDay(cycleStartDay)
        self.lastSyncAt = lastSyncAt
        self.remoteMacFundCents = remoteMacFundCents
        self.remoteTutoringEarnedCents = remoteTutoringEarnedCents
        self.remoteTutoringAllocatedCents = remoteTutoringAllocatedCents
        self.pendingBudgetCents = pendingBudgetCents
        self.vaultGoalCents = max(10_000, vaultGoalCents)
        let trimmed = vaultGoalName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.vaultGoalName = trimmed.isEmpty ? "储备金库" : trimmed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURLString = (try? c.decodeIfPresent(String.self, forKey: .baseURLString)) ?? ""
        monthlyBudgetCents = (try? c.decodeIfPresent(Int64.self, forKey: .monthlyBudgetCents)) ?? 300_000
        cycleStartDay = BillingCycle.clampedStartDay((try? c.decode(Int.self, forKey: .cycleStartDay)) ?? 1)
        lastSyncAt = try? c.decodeIfPresent(String.self, forKey: .lastSyncAt)
        remoteMacFundCents = (try? c.decodeIfPresent(Int64.self, forKey: .remoteMacFundCents)) ?? 0
        remoteTutoringEarnedCents = (try? c.decodeIfPresent(Int64.self, forKey: .remoteTutoringEarnedCents)) ?? 0
        remoteTutoringAllocatedCents = (try? c.decodeIfPresent(Int64.self, forKey: .remoteTutoringAllocatedCents)) ?? 0
        pendingBudgetCents = try? c.decodeIfPresent(Int64.self, forKey: .pendingBudgetCents)
        vaultGoalCents = max(10_000, (try? c.decodeIfPresent(Int64.self, forKey: .vaultGoalCents)) ?? 2_500_000)
        let decodedName = (try? c.decodeIfPresent(String.self, forKey: .vaultGoalName)) ?? "储备金库"
        let trimmed = decodedName.trimmingCharacters(in: .whitespacesAndNewlines)
        vaultGoalName = trimmed.isEmpty ? "储备金库" : trimmed
    }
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
        // Older sync servers may still send the original epoch-zero defaults.
        row.migrateLegacyDefault()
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

struct SyncConnection: Equatable {
    var address: String
    var token: String

    init(address: String = "", token: String = "") {
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while self.address.hasSuffix("/") { self.address.removeLast() }
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var url: URL? {
        guard let parts = URLComponents(string: address), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        switch parts.scheme?.lowercased() {
        case "https": return parts.url
        case "http":
            let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
            let lan = octets.count == 4 && host == octets.map { String($0) }.joined(separator: ".")
                && (octets[0] == 10 || octets[0] == 127 || (octets[0] == 192 && octets[1] == 168)
                    || (octets[0] == 172 && (16...31).contains(octets[1])))
            return lan || host == "localhost" || host.hasSuffix(".local") || host == "[::1]" ? parts.url : nil
        default: return nil
        }
    }
}

private enum SyncFailure: LocalizedError {
    case address, credentialsChanged, unauthorized, offline, timeout, connection, server(Int), response

    var errorDescription: String? {
        switch self {
        case .address: return "请填写完整的 HTTPS 地址。HTTP 仅支持本机、局域网 IPv4 或 .local 地址。"
        case .credentialsChanged: return "连接设置已更改，请重新同步。"
        case .unauthorized: return "访问令牌无效，请核对后重试。"
        case .offline: return "当前无网络，记录已保存在本机。"
        case .timeout: return "服务器响应超时，请稍后再试。"
        case .connection: return "无法连接服务器，请检查地址和网络。"
        case let .server(status): return "同步失败（HTTP \(status)）。"
        case .response: return "服务器返回格式有误，本地记录未受影响。"
        }
    }
}

final class SameOriginRedirects: NSObject, URLSessionTaskDelegate {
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
            if let bytes = try? JSONEncoder().encode(config) { defaults.set(bytes, forKey: Self.configKey) }
        }
    }
    @Published var isSyncing = false
    @Published var lastStatusMessage = "就绪"
    @Published private(set) var lastConnectionSucceeded: Bool?

    private static let configKey = "buckme.sync.config"
    private let defaults: UserDefaults
    private let readToken: (String) throws -> String
    private let writeToken: (String, String) throws -> Void
    private let send: (URLRequest) async throws -> (Data, URLResponse)
    private var connectionVersion = 0
    private var activeSync: Task<Bool, Never>?
    private var syncAgain = false
    private var account: String { config.baseURLString.isEmpty ? "unconfigured" : config.baseURLString }

    init(defaults: UserDefaults = .standard,
         readToken: @escaping (String) throws -> String = KeychainStore.read(account:),
         writeToken: @escaping (String, String) throws -> Void = KeychainStore.write(_:account:),
         transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil) {
        self.defaults = defaults
        self.readToken = readToken
        self.writeToken = writeToken
        let bytes = defaults.data(forKey: Self.configKey)
        config = bytes.flatMap { try? JSONDecoder().decode(SyncConfig.self, from: $0) } ?? SyncConfig()
        if let transport {
            send = transport
        } else {
            let settings = URLSessionConfiguration.ephemeral
            settings.requestCachePolicy = .reloadIgnoringLocalCacheData
            settings.httpShouldSetCookies = false
            settings.timeoutIntervalForRequest = 20
            let session = URLSession(configuration: settings, delegate: SameOriginRedirects(), delegateQueue: nil)
            send = { try await session.data(for: $0) }
        }
        if config.lastSyncAt != nil { lastConnectionSucceeded = true }
    }

    func loadToken() -> String { config.baseURLString.isEmpty ? "" : (try? readToken(account)) ?? "" }

    func saveConnection(_ draft: SyncConnection) throws {
        guard !isSyncing else { throw SyncFailure.credentialsChanged }
        guard draft.address.isEmpty || draft.url != nil else { throw SyncFailure.address }
        let switching = draft.address != config.baseURLString
        // The old connection and cursor stay live until the new credential has been stored.
        if !draft.address.isEmpty {
            if !switching, try readToken(account) == draft.token { return }
            try writeToken(draft.token, draft.address)
        } else if switching {
            try writeToken("", account)
        }
        connectionVersion += 1
        lastConnectionSucceeded = nil
        lastStatusMessage = draft.address.isEmpty ? "已关闭双端同步" : "同步设置已保存"
        guard switching else { return }
        config = SyncConfig(baseURLString: draft.address, monthlyBudgetCents: config.monthlyBudgetCents,
                            pendingBudgetCents: config.pendingBudgetCents, vaultGoalCents: config.vaultGoalCents,
                            vaultGoalName: config.vaultGoalName, cycleStartDay: config.cycleStartDay)
    }

    func saveCycleStartDay(_ day: Int) {
        let start = BillingCycle.clampedStartDay(day)
        guard config.cycleStartDay != start else { return }
        config.cycleStartDay = start
        if let context = LedgerBook.appContainer?.mainContext { LedgerBook.refreshSnapshot(in: context) }
    }

    func saveVaultGoal(name: String, cents: Int64) {
        guard cents >= 10_000 else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = trimmed.isEmpty ? "储备金库" : String(trimmed.prefix(12))
        var next = config
        next.vaultGoalName = cleanName
        next.vaultGoalCents = cents
        config = next
        let cached = BuckMeWidgetSnapshot.loadShared()
        let calendar = Calendar.current
        let today = calendar.isDateInToday(cached.updatedAt) ? cached.todayExpenseCents : 0
        let month = cached.monthExpense(on: .now)
        let mood = BuckMeLedgerService.riskProfile(monthExpenseCents: month, budgetCents: config.monthlyBudgetCents).mood
        BuckMeLedgerService.writeWidgetSnapshot(todayExpenseCents: today, monthExpenseCents: month,
            budgetCents: config.monthlyBudgetCents, macFundCents: cached.macFundCents,
            vaultGoalCents: cents, vaultGoalName: cleanName, cycleStartDay: config.cycleStartDay, mood: mood)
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
        let month = cached.monthExpense(on: .now)
        let mood = BuckMeLedgerService.riskProfile(monthExpenseCents: month, budgetCents: cents).mood
        BuckMeLedgerService.writeWidgetSnapshot(todayExpenseCents: today, monthExpenseCents: month,
            budgetCents: cents, macFundCents: cached.macFundCents,
            vaultGoalCents: config.vaultGoalCents, vaultGoalName: config.vaultGoalName, cycleStartDay: config.cycleStartDay, mood: mood)
    }

    private func request(_ action: String, base: URL, token: String, since: String? = nil, body: Data? = nil) async throws -> Data {
        let url = base.appendingPathComponent("api/buckme").appendingPathComponent(action == "health" ? action : "sync/" + action)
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
        do { (data, response) = try await send(request) }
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

    func testConnection(_ draft: SyncConnection) async throws -> String {
        guard let base = draft.url else { throw SyncFailure.address }
        struct Health: Decodable {
            let ok: Bool
            let geminiConfigured: Bool?
        }
        do {
            let data = try await request("health", base: base, token: draft.token)
            guard let reply = try? SyncWire.decode(Health.self, from: data), reply.ok else { throw SyncFailure.response }
            let ai = reply.geminiConfigured.map { $0 ? "已配置" : "未配置" } ?? "状态未知"
            return "测试通过，服务器 Gemini \(ai)。尚未更改设置。"
        } catch SyncFailure.server(404) {
            // Older desktop servers may only expose pull and push.
            let data = try await request("pull", base: base, token: draft.token, since: SyncWire.timestamp(.now))
            guard let reply = try? SyncWire.decode(PullReply.self, from: data),
                  reply.ok, SyncWire.date(reply.serverTime) != nil else { throw SyncFailure.response }
            return "测试通过，旧版服务未提供 Gemini 状态。尚未更改设置。"
        }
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
                let version = connectionVersion
                do {
                    let pending = try await syncOnce(context: context)
                    lastStatusMessage = pending ? "已拉取远端更新，本地尚有记录待上传" : "同步完成"
                    success = true
                } catch {
                    if error is DecodingError { lastStatusMessage = SyncFailure.response.localizedDescription }
                    else if let known = error as? LocalizedError, let message = known.errorDescription { lastStatusMessage = message }
                    else { lastStatusMessage = "同步失败，请稍后再试。" }
                    success = false
                }
                if version == connectionVersion { lastConnectionSucceeded = success }
            } while syncAgain
            activeSync = nil
            isSyncing = false
            return success
        }
        activeSync = task
        return await task.value
    }

    private func syncOnce(context: ModelContext) async throws -> Bool {
        guard let base = SyncConnection(address: config.baseURLString).url else { throw SyncFailure.address }
        let token = try readToken(account)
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
            remoteBaseCents: config.lastSyncAt == nil ? nil : config.remoteMacFundCents, cycleStartDay: config.cycleStartDay)
        let budget = config.monthlyBudgetCents
        let mood = BuckMeLedgerService.riskProfile(monthExpenseCents: stats.monthExpenseCents, budgetCents: budget).mood
        BuckMeLedgerService.writeWidgetSnapshot(todayExpenseCents: stats.todayExpenseCents,
            monthExpenseCents: stats.monthExpenseCents, budgetCents: budget, macFundCents: stats.macFundCents,
            vaultGoalCents: config.vaultGoalCents, vaultGoalName: config.vaultGoalName, cycleStartDay: config.cycleStartDay, mood: mood)
    }
}
