import SwiftData
import SwiftUI

@MainActor
struct GeminiSettingsView: View {
    @ObservedObject private var settings = GeminiSettings.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @State private var key = ""
    @State private var keyMessage: String?
    @State private var testing = false
    @State private var errorMessage: String?
    @State private var sample = "扣费凭证\n通过零钱扣款\n¥ 4.00\n扣费项目 成都地铁免密支付（乘车码）\n乘车路线 4号线成都西站-8号线净居寺"
    @State private var response: (result: GeminiReceiptResult, latencyMs: Int)?
    @State private var merchantCount = MerchantCategoryMemory.count

    var body: some View {
        Form {
            Section {
                Toggle("快捷指令使用 Gemini 补充分类", isOn: $settings.enabled)
                    .disabled(!settings.isConfigured)
                Picker("模型", selection: $settings.model) {
                    ForEach(GeminiModel.allCases, id: \.self) { model in Text(model.title).tag(model) }
                }
                SecureField("粘贴 Gemini API Key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                HStack {
                    Button("保存 Key") { _ = storeKey(key) }
                        .disabled(trimmedKey.isEmpty)
                    Spacer()
                    Button("清除 Key", role: .destructive) { _ = storeKey("") }
                        .disabled(!settings.isConfigured)
                }
                .buttonStyle(.borderless)
                if let keyMessage { Text(keyMessage).font(.footnote) }
            } footer: {
                Text("保存密钥不会开启自动识别。开启后，快捷指令在分类不明时会向 Google 发送凭证文字和分类。下方手动测试和扫图需单独发起。服务器的 Gemini 由服务器独立配置。")
            }
            .disabled(testing)
            Section("试识别一张凭证") {
                TextEditor(text: $sample).frame(minHeight: 112).font(.body)
                    .accessibilityLabel("凭证文字").disabled(testing)
                Button { Task { await testReceipt() } } label: {
                    HStack {
                        Text(testing ? "正在识别…" : "保存并发送上方文字测试")
                        if testing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(testing || sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let response { resultRows(response.result, latency: response.latencyMs) }
                if let errorMessage { Text(errorMessage).font(.footnote).foregroundStyle(BuckMeTheme.danger) }
            }
            Section("本机商户记忆") {
                HStack {
                    Text("已记住 \(merchantCount) 个常用商户")
                    Spacer()
                    Button("清空", role: .destructive) {
                        MerchantCategoryMemory.clear()
                        merchantCount = MerchantCategoryMemory.count
                        HapticChoreographer.shared.play(.undoSnap)
                    }
                    .buttonStyle(.borderless).disabled(merchantCount == 0)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden).background(BuckMeTheme.canvas)
        .navigationTitle("Gemini 智能分类").navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { merchantCount = MerchantCategoryMemory.count }
        }
    }

    @ViewBuilder
    private func resultRows(_ result: GeminiReceiptResult, latency: Int) -> some View {
        LabeledContent("收支方向", value: result.type == .income ? "收入" : "支出")
        LabeledContent("金额", value: result.amountCents.map { privacy.mask(CurrencyFormat.yuan($0)) } ?? "未识别")
        LabeledContent("分类", value: categories.first { $0.id == result.categoryId }?.name ?? result.categoryId)
        LabeledContent("商户", value: result.merchant.isEmpty ? "未识别" : result.merchant)
        LabeledContent("耗时", value: "\(latency) ms")
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func storeKey(_ value: String) -> Bool {
        do {
            try settings.saveKey(value)
            key = ""
            keyMessage = value.isEmpty ? "Key 已清除" : "Key 已保存"
            response = nil
            errorMessage = nil
            return true
        } catch {
            keyMessage = error.localizedDescription
            return false
        }
    }

    private func testReceipt() async {
        guard !testing else { return }
        response = nil
        errorMessage = nil
        if !trimmedKey.isEmpty, !storeKey(trimmedKey) { return }
        testing = true
        defer { testing = false }
        switch await GeminiClassifier.testConnection(rawText: sample, categories: categories) {
        case let .success(value): response = value
        case let .failure(failure): errorMessage = failure.localizedDescription
        }
    }
}
