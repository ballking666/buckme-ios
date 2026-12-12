import Combine
import Foundation
import SwiftData

struct SyncConfig: Codable {
    var baseURLString = ""
    var monthlyBudgetCents: Int64 = 300_000
    var cycleStartDay: Int = 1
    var lastSyncAt: String?
    var ledgerId: String?
    var lastTransactionMs: Int64?
    var budgetUpdatedAt: String?
    var offlineVaultAdjustmentCents: Int64?
    var remoteMacFundCents: Int64 = 0
    var remoteTutoringEarnedCents: Int64 = 0
    var remoteTutoringAllocatedCents: Int64 = 0
    var pendingBudgetCents: Int64?
    var vaultGoalCents: Int64 = 2_500_000
    var vaultGoalName: String = "储备金库"

    enum CodingKeys: String, CodingKey {
        case baseURLString, monthlyBudgetCents, lastSyncAt, remoteMacFundCents
        case ledgerId, lastTransactionMs, budgetUpdatedAt, offlineVaultAdjustmentCents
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

    func vaultAdjustment(for rows: [BuckMeTransaction]) throws -> Int64 {
        guard lastSyncAt != nil else { return offlineVaultAdjustmentCents ?? 0 }
        let balance = BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: remoteMacFundCents)
        let standalone = BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: nil)
        let delta = balance.subtractingReportingOverflow(standalone)
        guard !delta.overflow else { throw SyncFailure.vaultConflict }
        return delta.partialValue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURLString = (try? c.decodeIfPresent(String.self, forKey: .baseURLString)) ?? ""
        monthlyBudgetCents = (try? c.decodeIfPresent(Int64.self, forKey: .monthlyBudgetCents)) ?? 300_000
        cycleStartDay = BillingCycle.clampedStartDay((try? c.decode(Int.self, forKey: .cycleStartDay)) ?? 1)
        lastSyncAt = try? c.decodeIfPresent(String.self, forKey: .lastSyncAt)
        ledgerId = try c.decodeIfPresent(String.self, forKey: .ledgerId)
        lastTransactionMs = try c.decodeIfPresent(Int64.self, forKey: .lastTransactionMs)
        budgetUpdatedAt = try c.decodeIfPresent(String.self, forKey: .budgetUpdatedAt)
        offlineVaultAdjustmentCents = try c.decodeIfPresent(Int64.self, forKey: .offlineVaultAdjustmentCents)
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

    var allowsDirectionChange: Bool {
        deletedAt == nil && (type == "expense" || type == "income") && (source == "manual" || source == "shortcut_ocr")
    }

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
    var transactions: [TransactionDTO]
    let categories: [CategoryDTO]
    let vault: VaultSummary
    let ledgerId: String?
    let lastTransactionMs: Int64?
    let budgetUpdatedAt: String?
    let hasTransactions: Bool?
    let nextPage: String?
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
    case ledgerChanged, budgetChanged, conflict, vaultConflict, vaultRange, invalidAmount(String)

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
        case .ledgerChanged: return "待核对。服务器账本已更换、回退或缺少记录。已暂停同步并保留本机数据。"
        case .budgetChanged: return "云端和本机预算都改过，请选择要保留的预算。"
        case .vaultConflict: return "记录已合并，金库出现负余额。请在账单核对存取记录并补正。"
        case .vaultRange: return "金库合计超出精确记账范围，已暂停同步。请核对存取金额和电脑快照。"
        case .conflict: return "云端数据刚有变化，请重新同步并核对。"
        case let .invalidAmount(id): return "记录 \(id) 的金额无效，已跳过。请在账单的「待核对」中更正。"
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
    @Published private(set) var ledgerReview: String?
    @Published private(set) var budgetConflict: (cents: Int64, version: String)?
    private var approvedReplacement: String?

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

    func saveConnection(_ draft: SyncConnection, context: ModelContext) throws {
        guard !isSyncing else { throw SyncFailure.credentialsChanged }
        guard draft.address.isEmpty || draft.url != nil else { throw SyncFailure.address }
        let switching = draft.address != config.baseURLString
        var adjustment = config.offlineVaultAdjustmentCents
        if switching, config.lastSyncAt != nil {
            let rows = try context.fetch(LedgerBook.vaultQuery())
            adjustment = try config.vaultAdjustment(for: rows)
        }
        // The old connection and cursor stay live until the new credential has been stored.
        if !draft.address.isEmpty {
            if !switching, try readToken(account) == draft.token { return }
            try writeToken(draft.token, draft.address)
        } else if switching {
            try writeToken("", account)
        }
        connectionVersion += 1
        lastConnectionSucceeded = nil
        ledgerReview = nil
        approvedReplacement = nil
        budgetConflict = nil
        lastStatusMessage = draft.address.isEmpty ? "已关闭双端同步" : "同步设置已保存"
        guard switching else { return }
        var next = config
        next.baseURLString = draft.address
        next.lastSyncAt = nil
        next.ledgerId = nil
        next.lastTransactionMs = nil
        next.budgetUpdatedAt = nil
        next.remoteMacFundCents = 0
        next.offlineVaultAdjustmentCents = adjustment
        config = next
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
        if let context = LedgerBook.appContainer?.mainContext { refreshWidget(in: context) }
    }

    func saveMonthlyBudget(_ cents: Int64) {
        guard cents >= 0, config.monthlyBudgetCents != cents else { return }
        var next = config
        next.monthlyBudgetCents = cents
        next.pendingBudgetCents = cents
        config = next
    }

    private func request(_ action: String, base: URL, token: String, since: String? = nil, page: String? = nil, probe: Bool = false,
                         body: Data? = nil, head: PullReply? = nil) async throws -> Data {
        let url = base.appendingPathComponent("api/buckme").appendingPathComponent(action == "health" ? action : "sync/" + action)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw SyncFailure.address }
        var query: [URLQueryItem] = []
        if let since { query.append(URLQueryItem(name: "since", value: since)) }
        if action == "pull" { query.append(URLQueryItem(name: "limit", value: "500")) }
        if probe { query.append(URLQueryItem(name: "probe", value: "1")) }
        if let page { query.append(URLQueryItem(name: "page", value: page)) }
        if !query.isEmpty { parts.queryItems = query }
        guard let endpoint = parts.url else { throw SyncFailure.address }
        var request = URLRequest(url: endpoint)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "X-BuckMe-Protocol")
        if let head, let ledger = head.ledgerId {
            request.setValue(ledger, forHTTPHeaderField: "X-BuckMe-Ledger")
            request.setValue(head.budgetUpdatedAt, forHTTPHeaderField: "X-BuckMe-Budget")
            request.setValue(head.lastTransactionMs.map { String($0) }, forHTTPHeaderField: "X-BuckMe-Last-Transaction")
        }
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
        if http.statusCode == 409 {
            struct Detail: Decodable { let code: String? }
            if (try? JSONDecoder().decode(Detail.self, from: data))?.code == "vault_range" { throw SyncFailure.vaultRange }
            throw SyncFailure.conflict
        }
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

    func approveReconciliation() {
        guard !isSyncing, let review = ledgerReview, review != "legacy" else { return }
        if config.pendingBudgetCents == nil { config.pendingBudgetCents = config.monthlyBudgetCents }
        approvedReplacement = ledgerReview
    }

    func resolveBudget(useCloud: Bool) {
        guard !isSyncing, let conflict = budgetConflict else { return }
        var next = config
        if useCloud {
            next.monthlyBudgetCents = conflict.cents
            next.pendingBudgetCents = nil
        }
        next.budgetUpdatedAt = conflict.version
        config = next
        budgetConflict = nil
    }

    private func pull(base: URL, token: String, since: String?, probe: Bool = false) async throws -> PullReply {
        var page: String?
        var received: PullReply?
        var pages = Set<String>()
        repeat {
            let data = try await request("pull", base: base, token: token, since: since, page: page, probe: probe)
            let part = try await Task.detached { try SyncWire.decode(PullReply.self, from: data) }.value
            guard part.vault.macFundCents.magnitude <= UInt64(LedgerAmount.maximum) else { throw SyncFailure.vaultRange }
            guard part.ok, SyncWire.date(part.serverTime) != nil,
                  (0...LedgerAmount.maximum).contains(part.vault.monthlyBudgetCents),
                  (0...LedgerAmount.maximum).contains(part.vault.tutoringEarnedCents),
                  (0...LedgerAmount.maximum).contains(part.vault.tutoringAllocatedCents),
                  part.transactions.allSatisfy({ (1...LedgerAmount.maximum).contains($0.amountCents) && BuckMeTxType(rawValue: $0.type) != nil })
            else { throw SyncFailure.response }
            if let ledger = part.ledgerId {
                guard !ledger.isEmpty, ledger.count <= 128, ledger.allSatisfy({ $0.isHexDigit || $0 == "-" }),
                      part.lastTransactionMs != nil, part.hasTransactions != nil,
                      let version = part.budgetUpdatedAt, SyncWire.date(version) != nil else { throw SyncFailure.response }
            }
            if received == nil {
                received = part
            } else {
                guard part.ledgerId == received?.ledgerId, part.serverTime == received?.serverTime else { throw SyncFailure.conflict }
                received?.transactions.append(contentsOf: part.transactions)
            }
            page = part.nextPage
            if let page, !pages.insert(page).inserted { throw SyncFailure.response }
        } while page != nil
        guard let result = received else { throw SyncFailure.response }
        return result
    }

    private func checkLedger(_ remote: PullReply, context: ModelContext, approval: String?) throws {
        let id = remote.ledgerId ?? "legacy"
        if approval == id, remote.ledgerId != nil { return }
        let replaced = config.ledgerId != nil && remote.ledgerId != config.ledgerId
        let rolledBack = (remote.lastTransactionMs ?? 0) < (config.lastTransactionMs ?? 0)
            || (config.lastSyncAt.flatMap(SyncWire.date) ?? .distantPast) > (SyncWire.date(remote.serverTime) ?? .distantPast)
        var missing = false
        if config.lastSyncAt != nil, config.ledgerId != nil, remote.hasTransactions == false, !rolledBack {
            var known = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { !$0.needsSync })
            known.fetchLimit = 1
            missing = try !context.fetch(known).isEmpty
        }
        if config.lastSyncAt != nil && config.ledgerId == nil {
            // On the first upgrade or against an unversioned server compare the full set, including tombstones.
            let ids = Set(remote.transactions.map(\.id))
            let known = try context.fetch(FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { !$0.needsSync }))
            missing = known.contains { !ids.contains($0.id) } || (ids.isEmpty && remote.vault.macFundCents == 0
                && config.remoteMacFundCents != 0)
        }
        if replaced || rolledBack || missing || (approval != nil && approval != id) {
            ledgerReview = id
            throw SyncFailure.ledgerChanged
        }
    }

    private func syncOnce(context: ModelContext) async throws -> Bool {
        guard let base = SyncConnection(address: config.baseURLString).url else { throw SyncFailure.address }
        let token = try readToken(account)
        let version = connectionVersion
        let approval = approvedReplacement
        approvedReplacement = nil
        var cursor = approval == nil ? config.lastSyncAt : nil
        let budget = config.pendingBudgetCents
        if context.hasChanges { try context.save() }
        var descriptor = FetchDescriptor<BuckMeTransaction>()
        if cursor != nil { descriptor.predicate = #Predicate { $0.needsSync } }
        let txs = try context.fetch(descriptor)
        let cats = try context.fetch(FetchDescriptor<BuckMeCategory>())
        let invalid = Set(txs.filter { !(1...LedgerAmount.maximum).contains($0.amountCents) }.map(\.id))
        for row in txs where invalid.contains(row.id) && !row.needsSync { row.needsSync = true }
        let sent = SyncPush(transactions: txs.filter { !invalid.contains($0.id) }.map(TransactionDTO.init),
                            categories: cats.filter { cursor == nil || $0.syncedAt != $0.updatedAt }.map(CategoryDTO.init),
                            monthlyBudgetCents: budget)
        let writing = !sent.transactions.isEmpty || !sent.categories.isEmpty || budget != nil
        let legacyCheck = config.ledgerId == nil && cursor != nil
        let head = try await pull(base: base, token: token, since: legacyCheck ? nil : cursor,
                                  probe: writing && !legacyCheck)
        guard version == connectionVersion else { throw SyncFailure.credentialsChanged }
        try checkLedger(head, context: context, approval: approval)
        if let budget, budget != head.vault.monthlyBudgetCents, let remote = head.budgetUpdatedAt,
           config.budgetUpdatedAt != remote, remote != "1970-01-01T00:00:00.000Z" {
            budgetConflict = (head.vault.monthlyBudgetCents, remote)
            throw SyncFailure.budgetChanged
        }
        var acceptedTx = Set<String>(), acceptedCats = Set<String>()
        if writing {
            // Stable row IDs make a retry safe even if an earlier page was committed before disconnection.
            let count = sent.transactions.count
            let size = head.ledgerId == nil ? max(1, count) : 500
            for start in stride(from: 0, to: max(1, count), by: size) {
                let batch = SyncPush(transactions: Array(sent.transactions[start..<min(start + size, count)]),
                                     categories: start == 0 ? sent.categories : [],
                                     monthlyBudgetCents: start == 0 ? budget : nil)
                let body = try await Task.detached { try SyncWire.encode(batch) }.value
                try Task.checkCancellation()
                let data = try await request("push", base: base, token: token, body: body, head: head)
                let ack = try SyncWire.decode(PushReply.self, from: data)
                guard ack.ok, Set(ack.acceptedTxIds).isSubset(of: batch.transactions.map(\.id)),
                      Set(ack.acceptedCategoryIds).isSubset(of: batch.categories.map(\.id)) else { throw SyncFailure.response }
                acceptedTx.formUnion(ack.acceptedTxIds)
                acceptedCats.formUnion(ack.acceptedCategoryIds)
            }
            // A rejected stale local row may predate the cursor. Fetch the winner in that case.
            if sent.transactions.contains(where: { !acceptedTx.contains($0.id) }) ||
               sent.categories.contains(where: { !acceptedCats.contains($0.id) }) { cursor = nil }
        }
        guard version == connectionVersion else { throw SyncFailure.credentialsChanged }
        let pull = writing ? try await self.pull(base: base, token: token, since: legacyCheck ? nil : cursor) : head
        guard version == connectionVersion else { throw SyncFailure.credentialsChanged }
        guard pull.ledgerId == head.ledgerId else { throw SyncFailure.ledgerChanged }
        if writing { try checkLedger(pull, context: context, approval: approval) }
        if acceptedTx.count < sent.transactions.count || acceptedCats.count < sent.categories.count {
            guard Set(sent.transactions.map(\.id)).isSubset(of: acceptedTx.union(pull.transactions.map(\.id))),
                  Set(sent.categories.map(\.id)).isSubset(of: acceptedCats.union(pull.categories.map(\.id)))
            else { throw SyncFailure.response }
        }
        if let budget, budget != pull.vault.monthlyBudgetCents, let remote = pull.budgetUpdatedAt {
            budgetConflict = (pull.vault.monthlyBudgetCents, remote)
            throw SyncFailure.budgetChanged
        }

        // Re-fetch only touched IDs after the network wait. An edit in flight must survive its earlier acknowledgement.
        if context.hasChanges { try context.save() }
        var rows: [String: BuckMeTransaction] = [:]
        let ids = Array(acceptedTx.union(pull.transactions.map(\.id)))
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            let filter = #Predicate<BuckMeTransaction> { chunk.contains($0.id) }
            for row in try context.fetch(FetchDescriptor(predicate: filter)) { rows[row.id] = row }
        }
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
                if invalid.contains(row.id) { continue }
                let staleRestore = row.deletedAt != nil && tx.deletedAt == nil && SyncWire.micros(tx.updatedAt) == SyncWire.micros(row.updatedAt)
                if staleRestore { row.needsSync = true }
                else if wins(tx.updatedAt, row.updatedAt, edited: editedTx.contains(tx.id)) { tx.apply(to: row) }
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
        if context.hasChanges {
            do { try context.save() } catch { context.rollback(); throw error }
        }
        var next = config
        next.lastSyncAt = pull.serverTime
        next.offlineVaultAdjustmentCents = nil
        next.ledgerId = pull.ledgerId
        next.lastTransactionMs = pull.lastTransactionMs
        next.budgetUpdatedAt = pull.budgetUpdatedAt
        next.remoteMacFundCents = pull.vault.macFundCents
        next.remoteTutoringEarnedCents = pull.vault.tutoringEarnedCents
        next.remoteTutoringAllocatedCents = pull.vault.tutoringAllocatedCents
        if next.pendingBudgetCents == budget {
            next.monthlyBudgetCents = pull.vault.monthlyBudgetCents
            next.pendingBudgetCents = nil
        }
        let refresh = !ids.isEmpty || config.remoteMacFundCents != next.remoteMacFundCents
            || config.monthlyBudgetCents != next.monthlyBudgetCents || config.lastSyncAt == nil
        config = next
        ledgerReview = nil
        budgetConflict = nil
        if refresh { refreshWidget(in: context) }
        if pull.vault.macFundCents < 0 { throw SyncFailure.vaultConflict }
        if let id = invalid.sorted().first { throw SyncFailure.invalidAmount(id) }
        return next.pendingBudgetCents != nil || rows.values.contains(where: \.needsSync)
            || categories.values.contains(where: { $0.syncedAt != $0.updatedAt })
    }

    func refreshWidget(in context: ModelContext) {
        guard !BuckMeWidgetSnapshot.sharedIsPrivate else { return }
        let now = Date()
        let start = BillingCycle.interval(containing: now, startDay: config.cycleStartDay).start
        let remote = config.lastSyncAt != nil
        let query = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate {
            ($0.typeRaw == "expense" && $0.deletedAt == nil && $0.occurredAt >= start && $0.occurredAt <= now)
                || (remote && $0.needsSync) || (!remote && ($0.typeRaw == "vault_in" || $0.typeRaw == "vault_out"))
        })
        if let rows = try? context.fetch(query) { refreshWidget(transactions: rows) }
    }

    func refreshWidget(transactions: [BuckMeTransaction]) {
        var stats = BuckMeStoreStats(transactions: transactions,
            remoteBaseCents: config.lastSyncAt == nil ? nil : config.remoteMacFundCents, cycleStartDay: config.cycleStartDay)
        if config.lastSyncAt == nil { stats.macFundCents += config.offlineVaultAdjustmentCents ?? 0 }
        let budget = config.monthlyBudgetCents
        let mood = BuckMeLedgerService.riskProfile(monthExpenseCents: stats.monthExpenseCents, budgetCents: budget).mood
        BuckMeLedgerService.writeWidgetSnapshot(todayExpenseCents: stats.todayExpenseCents,
            monthExpenseCents: stats.monthExpenseCents, budgetCents: budget, macFundCents: stats.macFundCents,
            vaultGoalCents: config.vaultGoalCents, vaultGoalName: config.vaultGoalName, cycleStartDay: config.cycleStartDay, mood: mood)
    }
}
