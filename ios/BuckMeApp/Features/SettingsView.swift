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
    @ObservedObject private var privacy = PrivacyManager.shared
    @ObservedObject private var lock = AppLockManager.shared
    @State private var settingLock = false
    @State private var budget = ""
    @State private var address = ""
    @State private var token = ""
    @State private var editedToken = false
    @State private var loaded = false
    @State private var testing = false
    @State private var connectionMessage: String?
    @State private var connectionOK: Bool?
    @State private var selectedCue: BuckMeCue?
    @State private var auditionCount = 0
    @State private var learnedMerchantCount = MerchantCategoryMemory.count

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                Section {
                    levels
                    soundboard
                } header: {
                    enginePanel.padding(.vertical, 4).background(BuckMeTheme.canvas)
                }
                budgetCard
                controlCard("隐私与安全", symbol: "lock.shield") {
                    Toggle("启动时隐藏金额", isOn: $privacy.hideOnLaunch)
                    Divider()
                    Toggle("Face ID 锁定", isOn: Binding(get: { lock.lockEnabled }, set: { enabled in
                        settingLock = true
                        Task {
                            _ = await lock.setLockEnabled(enabled)
                            settingLock = false
                        }
                    }))
                    .disabled(settingLock)
                    if let message = lock.authError, !lock.lockEnabled {
                        Text(message).font(.caption).foregroundStyle(BuckMeTheme.muted)
                    }
                }
                syncSection
                controlCard("数据备份", symbol: "externaldrive.fill") {
                    ShareLink(item: backup(.csv), preview: SharePreview("buckme 账单.csv")) {
                        Label("导出账单表格（CSV）", systemImage: "tablecells")
                    }
                    Divider()
                    ShareLink(item: backup(.json), preview: SharePreview("buckme 账本.json")) {
                        Label("导出完整账本（JSON）", systemImage: "square.and.arrow.up")
                    }
                }
                controlCard("关于 buckme", symbol: "info.circle.fill") {
                    Text("零广告，不推理财，不收全福银行式手续费。")
                        .font(.footnote).foregroundStyle(BuckMeTheme.muted)
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(BuckMeTheme.canvas)
        .tint(BuckMeTheme.purpleDark)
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

    private var enginePanel: some View {
        BuckMeHeroCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    BuckMeMascotView(mood: selectedCue?.mascotMood ?? .hopeful, size: 58)
                        .id(auditionCount).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Label("buckme · 声触实验室", systemImage: "waveform")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                        Text(selectedCue?.titleZh ?? "声触引擎已就位")
                            .font(.system(.title3, design: .rounded, weight: .heavy))
                        Text(selectedCue?.subtitleZh ?? "48kHz 音效 · 线性马达同步").font(.caption)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    statusChip("手感 · \(haptics.hapticLevel.titleZh)")
                    statusChip("音量 · \(haptics.soundLevel.titleZh)")
                    statusChip(syncStatus.title)
                }
            }
        }
    }

    private func statusChip(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            .buckMeHeroCapsule()
    }

    private func controlCard<Content: View>(_ title: String, symbol: String,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.headline).foregroundStyle(BuckMeTheme.ink)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).foregroundStyle(BuckMeTheme.ink)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(BuckMeTheme.border, lineWidth: 0.75) }
    }

    private var levels: some View {
        controlCard("手感与音量", symbol: "slider.horizontal.3") {
            Text("按键手感").font(.subheadline.weight(.medium))
            Picker("按键手感", selection: $haptics.hapticLevel) {
                ForEach(HapticLevel.allCases) { Text($0.titleZh).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("提示音量").font(.subheadline.weight(.medium))
            Picker("提示音量", selection: $haptics.soundLevel) {
                ForEach(SoundLevel.allCases) { Text($0.titleZh).tag($0) }
            }
            .pickerStyle(.segmented)
            Divider()
            Toggle("跟随机身静音", isOn: $haptics.respectSilentMode)
                .font(.subheadline.weight(.medium))
            Text("关闭时，即使手机开了静音模式也能听到记账音效，不会打断正在播放的音乐。")
                .font(.caption).foregroundStyle(BuckMeTheme.muted)
        }
    }

    private var soundboard: some View {
        controlCard("声触试音台", symbol: "square.grid.2x2.fill") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(BuckMeCue.allCases.filter { $0 != .milestoneBurst }) { cue in pad(cue) }
            }
            pad(.milestoneBurst)
        }
    }

    private func pad(_ cue: BuckMeCue) -> some View {
        let finale = cue == .milestoneBurst
        let selected = selectedCue == cue
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            selectedCue = cue
            auditionCount += 1
            haptics.play(cue)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: cue.symbolName).font(.subheadline.bold())
                    .frame(width: 29, height: 29)
                    .foregroundStyle(finale ? .white : BuckMeTheme.purpleDark)
                    .background(finale ? .white.opacity(0.17) : BuckMeTheme.keypadOperator, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(cue.titleZh).font(.subheadline.bold())
                    Text(cue.subtitleZh).font(.caption2)
                        .foregroundStyle(finale ? .white.opacity(0.86) : BuckMeTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if finale {
                    Spacer(minLength: 0)
                    Image(systemName: "waveform").font(.title2).foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
            .padding(8)
            .foregroundStyle(finale ? .white : BuckMeTheme.ink)
            .background {
                if finale { shape.fill(BuckMeTheme.heroGradient) }
                else { shape.fill(selected ? BuckMeTheme.keypadOperator : BuckMeTheme.cardElevated) }
            }
            .overlay {
                shape.strokeBorder(selected ? BuckMeTheme.purpleGlow : (finale ? .white.opacity(0.4) : BuckMeTheme.border),
                                   lineWidth: selected ? 2 : 0.8)
            }
            .contentShape(shape)
        }
        .buttonStyle(BuckMePressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var budgetCard: some View {
        controlCard("预算与周期", symbol: "yensign.circle") {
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
            Divider()
            HStack {
                Text("账单起始日")
                Spacer()
                Picker("账单起始日", selection: Binding(get: { sync.config.cycleStartDay }, set: { sync.saveCycleStartDay($0) })) {
                    ForEach(1...28, id: \.self) { day in
                        Text(day == 1 ? "每月 1 日（自然月）" : "每月 \(day) 日").tag(day)
                    }
                }
                .labelsHidden().pickerStyle(.menu)
            }
            Divider()
            NavigationLink { RecurringRulesView() } label: {
                HStack {
                    Label("周期固定账", systemImage: "repeat")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .contentShape(Rectangle())
            }
            Divider()
            NavigationLink { CategoryManagerView() } label: {
                HStack {
                    Label("管理分类", systemImage: "square.grid.2x2")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .contentShape(Rectangle())
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("智能分类记忆").font(.subheadline.weight(.medium))
                    Text(learnedMerchantCount == 0
                         ? "编辑账单改分类后，会自动记住同商户偏好"
                         : "已记住 \(learnedMerchantCount) 个常用商户分类")
                        .font(.caption).foregroundStyle(BuckMeTheme.muted)
                }
                Spacer()
                if learnedMerchantCount > 0 {
                    Button("清空", role: .destructive) {
                        MerchantCategoryMemory.clear()
                        learnedMerchantCount = 0
                        HapticChoreographer.shared.play(.undoSnap)
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
    }

    private var syncStatus: (title: String, color: Color) {
        if testing { return ("测试中", BuckMeTheme.purple) }
        if sync.isSyncing { return ("同步中", BuckMeTheme.purple) }
        if sync.config.baseURLString.isEmpty { return ("同步未配置", BuckMeTheme.muted) }
        if let connectionOK {
            return connectionOK ? ("测试已连通", BuckMeTheme.success) : ("连接失败", BuckMeTheme.danger)
        }
        return ("同步已配置", BuckMeTheme.purple)
    }

    private var syncSection: some View {
        controlCard("双端同步", symbol: "arrow.triangle.2.circlepath") {
            HStack(spacing: 6) {
                Circle().fill(syncStatus.color).frame(width: 8, height: 8)
                Text(syncStatus.title).font(.caption.weight(.semibold))
            }
            Text("同一网络填电脑的局域网地址，出门用隧道或云端地址。令牌保存在本机钥匙串。")
                .font(.footnote).foregroundStyle(BuckMeTheme.muted)
            TextField("服务器地址", text: $address).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            SecureField("访问令牌", text: Binding(get: { token }, set: { token = $0; editedToken = true }))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            Button("保存同步设置") { _ = saveConnection() }
            HStack {
                Button(testing ? "正在测试…" : "测试连接") {
                    guard saveConnection() else { return }
                    testing = true
                    Task {
                        defer { testing = false }
                        switch await sync.testConnection() {
                        case let .success(message):
                            connectionOK = true
                            connectionMessage = message
                        case .failure:
                            connectionOK = false
                            connectionMessage = "连接失败，请检查地址、令牌和网络"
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
            .buttonStyle(.bordered)
            .disabled(testing || sync.isSyncing || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let connectionMessage { Text(connectionMessage).font(.footnote) }
            if !sync.lastStatusMessage.isEmpty {
                Text(sync.lastStatusMessage).font(.footnote).foregroundStyle(BuckMeTheme.muted)
            }
            LabeledContent("上次同步", value: lastSync).font(.footnote)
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
        connectionOK = nil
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
