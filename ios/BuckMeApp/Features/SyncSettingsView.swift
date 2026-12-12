import Foundation
import SwiftData
import SwiftUI

extension SyncManager {
    var connectionTitle: String {
        if config.baseURLString.isEmpty { return "未配置" }
        if isSyncing { return "同步中" }
        if ledgerReview != nil || budgetConflict != nil || config.remoteMacFundCents < 0 { return "待核对" }
        switch lastConnectionSucceeded {
        case true: return "已连通"
        case false: return "连接失败"
        case nil: return "待连接"
        }
    }

    var connectionColor: Color {
        if isSyncing { return BuckMeTheme.purple }
        switch lastConnectionSucceeded {
        case true: return BuckMeTheme.success
        case false: return BuckMeTheme.danger
        case nil: return BuckMeTheme.muted
        }
    }
}

@MainActor
struct SyncSettingsView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var sync = SyncManager.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @State private var address = ""
    @State private var token = ""
    @State private var tested: SyncConnection?
    @State private var confirming = false
    @State private var runAfterSave = false
    @State private var initialized = false
    @State private var uploadCount = 0
    @State private var confirmMerge = false
    @State private var testing = false
    @State private var connectionMessage: String?

    var body: some View {
        Form {
            if let review = sync.ledgerReview {
                Section("账本待核对") {
                    Text("保留了本机账本和上次同步进度。可先导出备份，或恢复原服务器后重试。")
                    if review == "legacy" {
                        Text("服务端不提供账本身份。请先核对服务器与数据，升级同步服务后再合并。")
                    } else {
                        LabeledContent("当前服务器账本", value: String(review.suffix(8)))
                        if let saved = sync.config.ledgerId { LabeledContent("原账本", value: String(saved.suffix(8))) }
                        Button("核对后合并全部本机记录…") { confirmMerge = true }
                            .disabled(sync.isSyncing || draft.address != sync.config.baseURLString)
                    }
                }
            }
            if let conflict = sync.budgetConflict {
                Section("选择预算") {
                    Button("保留本机 \(privacy.mask(CurrencyFormat.yuan(sync.config.monthlyBudgetCents)))") {
                        resolveBudget(useCloud: false)
                    }
                    Button("采用云端 \(privacy.mask(CurrencyFormat.yuan(conflict.cents)))") {
                        resolveBudget(useCloud: true)
                    }
                }
                .disabled(sync.isSyncing)
            }
            Section {
                TextField("服务器地址", text: Binding(get: { address }, set: { value in
                    let target = SyncConnection(address: value).address
                    if target != draft.address {
                        token = target == sync.config.baseURLString ? sync.loadToken() : ""
                    }
                    address = value
                    tested = nil
                    connectionMessage = nil
                })).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("访问令牌", text: Binding(get: { token }, set: { token = $0; tested = nil; connectionMessage = nil }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(draft.address.isEmpty ? "关闭同步" : "保存同步设置") { prepareSave(syncNow: false) }
                    .disabled(testing || sync.isSyncing || (draft.address.isEmpty && sync.config.baseURLString.isEmpty))
            } footer: {
                Text("测试只检查连接，不保存设置或上传账本。更换服务器需重新输入令牌并通过测试。留空地址可关闭同步。")
                if draft.address.lowercased().hasPrefix("http:") {
                    Text("HTTP 会明文传输令牌和账本，仅在可信局域网使用。").foregroundStyle(.red)
                }
            }
            Section {
                LabeledContent("已保存的连接") {
                    HStack(spacing: 6) {
                        Circle().fill(sync.connectionColor).frame(width: 7, height: 7)
                        Text(sync.connectionTitle)
                    }
                }
                if !sync.config.baseURLString.isEmpty { Text(sync.config.baseURLString).font(.footnote) }
                LabeledContent("上次同步", value: lastSync)
                Button(testing ? "正在测试…" : "测试连接") { Task { await testConnection() } }
                    .disabled(!canConnect)
                Button(sync.isSyncing ? "正在同步…" : "立即同步") {
                    prepareSave(syncNow: true)
                }
                .disabled(!canConnect)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let connectionMessage { Text(connectionMessage) }
                    if !sync.lastStatusMessage.isEmpty { Text(sync.lastStatusMessage) }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden).background(BuckMeTheme.canvas)
        .navigationTitle("云端与电脑同步").navigationBarTitleDisplayMode(.inline)
        .alert("确认合并到当前服务器？", isPresented: $confirmMerge) {
            Button("取消", role: .cancel) {}
            Button("合并全部记录") {
                sync.approveReconciliation()
                Task { await LedgerBook.syncIfConfigured(in: context) }
            }
        } message: {
            Text("将向 \(sync.config.baseURLString) 上传本机全部流水、删除标记、备注及分类。同一记录以较新版本为准。仅存于电脑的汇总仍需电脑重新发布。")
        }
        .alert(draft.address.isEmpty ? "关闭同步？" : "启用此连接并允许上传？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button(draft.address.isEmpty ? "关闭同步" : "确认启用") { saveConnection() }
        } message: {
            if draft.address.isEmpty {
                Text("保留本机账本并移除当前连接的令牌。服务器上的数据不会被删除。")
            } else {
                Text("目标为 \(draft.address)。启用后可自动同步本机 \(uploadCount) 条记录，包括备注、已删除记录、分类和待同步预算。首次同步成功后将采用服务器的金库与课费汇总。请确认这是你的账本。")
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            address = sync.config.baseURLString
            token = sync.loadToken()
        }
    }

    private var canConnect: Bool {
        !testing && !sync.isSyncing && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var draft: SyncConnection { SyncConnection(address: address, token: token) }

    private func resolveBudget(useCloud: Bool) {
        sync.resolveBudget(useCloud: useCloud)
        LedgerBook.refreshSnapshot(in: context)
        Task { await LedgerBook.syncIfConfigured(in: context) }
    }

    private func testConnection() async {
        guard canConnect else { return }
        let candidate = draft
        tested = nil
        testing = true
        defer { testing = false }
        do {
            let message = try await sync.testConnection(candidate)
            guard draft == candidate, !Task.isCancelled else { return }
            tested = candidate
            connectionMessage = message
        } catch {
            if draft == candidate { connectionMessage = error.localizedDescription }
        }
    }

    private var lastSync: String {
        guard let value = sync.config.lastSyncAt else { return "还没同步过" }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "时间待确认" }
        return date.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN")))
    }

    private func prepareSave(syncNow: Bool) {
        guard !testing && !sync.isSyncing else { return }
        runAfterSave = syncNow
        if draft.address == sync.config.baseURLString && draft.token == sync.loadToken() {
            saveConnection()
            return
        }
        guard draft.address.isEmpty || tested == draft else {
            connectionMessage = "请先测试这个地址和令牌，正式连接尚未更改。"
            return
        }
        do {
            uploadCount = try context.fetchCount(FetchDescriptor<BuckMeTransaction>())
            confirming = true
        } catch { connectionMessage = "账本暂时不可用，请稍后再试。" }
    }

    private func saveConnection() {
        do {
            try sync.saveConnection(draft, context: context)
            address = sync.config.baseURLString
            token = sync.loadToken()
            tested = nil
            connectionMessage = nil
            if runAfterSave { Task { await LedgerBook.syncIfConfigured(in: context) } }
        } catch { connectionMessage = error.localizedDescription }
    }
}
