import Foundation
import SwiftData
import SwiftUI

extension SyncManager {
    var connectionTitle: String {
        if config.baseURLString.isEmpty { return "未配置" }
        if isSyncing { return "同步中" }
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
    @State private var address = ""
    @State private var token = ""
    @State private var editedToken = false
    @State private var testing = false
    @State private var connectionMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("服务器地址", text: $address).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("访问令牌", text: Binding(get: { token }, set: { token = $0; editedToken = true }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("保存同步设置") { _ = saveConnection() }
            } footer: {
                Text("可填 Cloudflare 云端地址，或同一网络下的电脑局域网地址。令牌保存在本机钥匙串。")
            }
            Section {
                LabeledContent("连接状态") {
                    HStack(spacing: 6) {
                        Circle().fill(testing ? BuckMeTheme.purple : sync.connectionColor).frame(width: 7, height: 7)
                        Text(testing ? "测试中" : sync.connectionTitle)
                    }
                }
                LabeledContent("上次同步", value: lastSync)
                Button(testing ? "正在测试…" : "测试连接") { Task { await testConnection() } }
                    .disabled(!canConnect)
                Button(sync.isSyncing ? "正在同步…" : "立即同步") {
                    guard saveConnection() else { return }
                    connectionMessage = nil
                    Task { await LedgerBook.syncIfConfigured(in: context) }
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
        .onAppear {
            address = sync.config.baseURLString
            token = sync.loadToken()
        }
    }

    private var canConnect: Bool {
        !testing && !sync.isSyncing && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func testConnection() async {
        guard canConnect, saveConnection() else { return }
        testing = true
        defer { testing = false }
        switch await sync.testConnection() {
        case let .success(message): connectionMessage = message
        case let .failure(failure): connectionMessage = failure.localizedDescription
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
}
