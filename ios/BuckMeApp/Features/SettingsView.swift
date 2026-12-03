import CoreTransferable
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var haptics = HapticChoreographer.shared
    @ObservedObject private var sync = SyncManager.shared
    @State private var budget = ""
    @State private var address = ""
    @State private var token = ""
    @State private var editedToken = false
    @State private var loaded = false
    @State private var testing = false
    @State private var connectionMessage: String?
    @State private var taglineIndex: Int?

    private let taglines = [
        "钱没长腿。上次也是你点的付款。",
        "全福银行看了你的账本，默默收起了贷款传单。",
        "今天最划算的一笔，是没花出去的那笔。"
    ]

    var body: some View {
        Form {
            Section("触感与声音") {
                VStack(alignment: .leading) {
                    Text("按键手感").font(.subheadline)
                    Picker("按键手感", selection: $haptics.hapticLevel) {
                        ForEach(HapticLevel.allCases) { Text(hapticName($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading) {
                    Text("提示音量").font(.subheadline)
                    Picker("提示音量", selection: $haptics.soundLevel) {
                        ForEach(SoundLevel.allCases) { Text(soundName($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            Section("试音台") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(BuckMeCue.allCases) { cue in
                        Button { haptics.play(cue) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Label(cue.titleZh, systemImage: "waveform").font(.caption.bold())
                                Text(cue.subtitleZh).font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            Section("月度软预算") {
                LabeledContent("预算（元）") {
                    TextField("3000.00", text: $budget).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).accessibilityLabel("每月预算金额")
                }
                Button("保存预算") {
                    guard let cents = LedgerAmount.cents(budget, allowZero: true) else { return }
                    sync.saveMonthlyBudget(cents)
                    budget = LedgerAmount.editableYuan(sync.config.monthlyBudgetCents)
                    LedgerBook.refreshSnapshot(in: context)
                    Task { await LedgerBook.syncIfConfigured(in: context) }
                }
                .disabled(LedgerAmount.cents(budget, allowZero: true) == nil
                          || LedgerAmount.cents(budget, allowZero: true) == sync.config.monthlyBudgetCents)
                NavigationLink("管理分类") { CategoryManagerView() }
            }
            syncSection
            Section("数据备份") {
                ShareLink(item: backup(.csv), preview: SharePreview("buckme 账单.csv")) {
                    Label("导出账单表格（CSV）", systemImage: "tablecells")
                }
                ShareLink(item: backup(.json), preview: SharePreview("buckme 账本.json")) {
                    Label("导出完整账本（JSON）", systemImage: "square.and.arrow.up")
                }
            }
            Section {
                Button("关于 buckme（全福银行推荐替代品）") {
                    taglineIndex = ((taglineIndex ?? -1) + 1) % taglines.count
                }
                .font(.footnote)
                if let taglineIndex { Text(taglines[taglineIndex]).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        .onAppear {
            guard !loaded else { return }
            budget = LedgerAmount.editableYuan(sync.config.monthlyBudgetCents)
            address = sync.config.baseURLString
            token = sync.loadToken()
            loaded = true
        }
        .onChange(of: sync.config.monthlyBudgetCents) { previous, updated in
            if LedgerAmount.cents(budget, allowZero: true) == previous { budget = LedgerAmount.editableYuan(updated) }
        }
    }

    private var syncSection: some View {
        Section {
            TextField("服务器地址", text: $address).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("访问令牌", text: Binding(get: { token }, set: { token = $0; editedToken = true }))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("保存同步设置") { _ = saveConnection() }
            HStack {
                Button(testing ? "正在测试…" : "测试连接") {
                    guard saveConnection() else { return }
                    testing = true
                    Task {
                        defer { testing = false }
                        switch await sync.testConnection() {
                        case let .success(message): connectionMessage = message
                        case .failure: connectionMessage = "连接失败，请检查地址、令牌和网络"
                        }
                    }
                }
                Spacer()
                Button(sync.isSyncing ? "正在同步…" : "立即同步") {
                    guard saveConnection() else { return }
                    connectionMessage = nil
                    Task { await LedgerBook.syncIfConfigured(in: context) }
                }
            }
            .buttonStyle(.borderless)
            .disabled(testing || sync.isSyncing || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let connectionMessage { Text(connectionMessage).font(.footnote) }
            if !sync.lastStatusMessage.isEmpty {
                Text(sync.lastStatusMessage).font(.footnote).foregroundStyle(.secondary)
            }
            LabeledContent("上次同步", value: lastSync).font(.footnote)
        } header: {
            Text("双端同步")
        } footer: {
            Text("填入电脑的局域网地址、隧道地址或云端地址。访问令牌保存在本机钥匙串中。")
        }
    }

    private var lastSync: String {
        guard let value = sync.config.lastSyncAt else { return "还没同步过" }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "时间待确认" }
        return date.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN")))
    }

    private func saveConnection() -> Bool {
        var url = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        if !url.isEmpty {
            guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
                connectionMessage = "地址要写全，开头用 https:// 或 http://"
                return false
            }
        }
        if url != sync.config.baseURLString {
            sync.saveBaseURL(url)
            guard sync.config.baseURLString == url else {
                connectionMessage = sync.lastStatusMessage
                return false
            }
            if !editedToken { token = sync.loadToken() }
        }
        let credential = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if credential != sync.loadToken() {
            sync.saveToken(credential)
            guard sync.loadToken() == credential else {
                connectionMessage = "访问令牌没存进钥匙串，请解锁后再试"
                return false
            }
        }
        editedToken = false
        address = url
        connectionMessage = url.isEmpty ? "已关闭双端同步" : "同步设置已保存"
        return true
    }

    private func hapticName(_ level: HapticLevel) -> String {
        switch level {
        case .full: return "满血"
        case .crisp: return "清脆"
        case .soft: return "柔和"
        case .off: return "静音"
        }
    }

    private func soundName(_ level: SoundLevel) -> String {
        switch level {
        case .normal: return "适中"
        case .subtle: return "轻柔"
        case .off: return "静音"
        }
    }

    private func backup(_ format: LedgerBackup.Format) -> LedgerBackup {
        let container = context.container
        return LedgerBackup(format: format) {
            let context = container.mainContext
            let rows = try context.fetch(FetchDescriptor<BuckMeTransaction>())
            let categories = try context.fetch(FetchDescriptor<BuckMeCategory>())
            switch format {
            case .csv:
                return Data(BuckMeLedgerService.exportCSV(transactions: rows, categories: categories).utf8)
            case .json:
                return try BuckMeLedgerService.exportJSON(transactions: rows, categories: categories,
                                                          budgetCents: SyncManager.shared.config.monthlyBudgetCents)
            }
        }
    }
}

private struct LedgerBackup: Transferable {
    enum Format: Sendable { case csv, json }
    let format: Format
    let contents: @MainActor @Sendable () throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { (backup: LedgerBackup) in try await backup.file() }
            .exportingCondition { $0.format == .csv }
        FileRepresentation(exportedContentType: .json) { (backup: LedgerBackup) in try await backup.file() }
            .exportingCondition { $0.format == .json }
    }

    private func file() async throws -> SentTransferredFile {
        let data = try await contents()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(format == .csv ? "buckme-账单.csv" : "buckme-账本.json")
        try data.write(to: url, options: .atomic)
        return SentTransferredFile(url)
    }
}
