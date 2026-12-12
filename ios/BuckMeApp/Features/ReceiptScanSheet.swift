import Foundation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit

@MainActor
struct ReceiptScanSheet: View {
    let categories: [BuckMeCategory]
    let onPrefill: (GeminiVisionItem) -> Void
    let onCommitted: (String, [TransactionDTO]) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var gemini = GeminiSettings.shared
    @ObservedObject private var privacy = PrivacyManager.shared

    @State private var selectedPhoto: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var lastJPEGData: Data?
    @State private var isRecognizing = false
    @State private var errorMessage: String?
    @State private var drafts: [ReceiptDraft] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var showsGeminiSettings = false

    @State private var work: Task<Void, Never>?
    @State private var duplicates = Set<UUID>()
    @State private var warning: String?
    @State private var confirmDuplicates = false
    @State private var remember = false
    @State private var saved = false

    private var selectableIDs: Set<UUID> {
        Set(drafts.filter { $0.date != nil && !duplicates.contains($0.id) }.map(\.id))
    }

    private var categoryByID: [String: BuckMeCategory] {
        Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    }

    private var selectedDrafts: [ReceiptDraft] {
        drafts.filter { selectedIDs.contains($0.id) }
    }

    private var allSelected: Bool {
        !selectedIDs.isEmpty && selectableIDs.isSubset(of: selectedIDs)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !gemini.isConfigured {
                        unconfiguredCard
                    } else {
                        pickerCard
                        if isRecognizing {
                            recognizingCard
                        } else if let errorMessage {
                            errorCard(errorMessage)
                        }
                        if !drafts.isEmpty {
                            resultsSection
                        }
                    }
                }
                .padding(16)
            }
            .background(BuckMeTheme.canvas.ignoresSafeArea())
            .navigationTitle("扫图识账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if gemini.isConfigured {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showsGeminiSettings = true
                        } label: {
                            Image(systemName: "sparkles")
                        }
                        .accessibilityLabel("Gemini 设置")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !selectedDrafts.isEmpty && !isRecognizing {
                    actionBar
                }
            }
            .sheet(isPresented: $showsGeminiSettings) {
                NavigationStack {
                    GeminiSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showsGeminiSettings = false }
                            }
                        }
                }
            }
            .onChange(of: selectedPhoto) { _, item in
                work?.cancel()
                lastJPEGData = nil
                previewImage = nil
                isRecognizing = false
                errorMessage = nil
                warning = nil
                drafts = []
                selectedIDs = []
                duplicates = []
                guard let item else { return }
                work = Task { await loadPhoto(item) }
            }
            .onDisappear { work?.cancel() }
            .alert("仍要记入疑似重复的交易？", isPresented: $confirmDuplicates) {
                Button("取消", role: .cancel) {}
                Button("确认这是不同交易") { commitSelected() }
            } message: {
                Text("所选记录中有 \(selectedIDs.intersection(duplicates).count) 笔与账本或截图内其他交易的日期、金额、方向和备注相同。")
            }
        }
    }

    private var unconfiguredCard: some View {
        BuckMeHeroCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").font(.title3.weight(.bold))
                    Text("开启 Gemini 扫图识账").font(.headline)
                }
                Text("支持单张小票、外卖截图，也支持微信/支付宝账单列表一次批量识别入账。先配置你的 Gemini API Key 即可使用。")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                Button {
                    showsGeminiSettings = true
                } label: {
                    Label("前往配置 Gemini Key", systemImage: "key.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(BuckMeTheme.heroStart)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(BuckMePressStyle())
            }
        }
    }

    private var pickerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("Gemini 视觉识别", systemImage: "viewfinder")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(BuckMeTheme.ink)
                Spacer()
                Text(gemini.model.shortName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(BuckMeTheme.purpleDark)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(BuckMeTheme.keypadOperator, in: Capsule())
            }
            if let previewImage {
                HStack(spacing: 12) {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFit()
                        .blur(radius: privacy.hideAmounts ? 15 : 0)
                        .privacySensitive()
                        .frame(width: 84, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(BuckMeTheme.border, lineWidth: 0.75)
                        }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(drafts.isEmpty ? "已选好截图" : "识别出 \(drafts.count) 笔交易")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BuckMeTheme.ink)
                        Text("将发送整张压缩图和分类给 Google Gemini。请先裁掉账号等无关信息。仅选图不会发送。")
                            .font(.caption)
                            .foregroundStyle(BuckMeTheme.muted)
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label("换一张截图", systemImage: "photo.on.rectangle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(BuckMeTheme.purpleDark)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(BuckMeTheme.keypadOperator, in: Capsule())
                        }
                    }
                    Spacer(minLength: 0)
                }
                if drafts.isEmpty && !isRecognizing && lastJPEGData != nil && errorMessage == nil {
                    Button("发送此图给 Gemini 识别") { startRecognition() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.viewfinder.fill")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(BuckMeTheme.purple)
                        Text("从相册选一张小票 / 账单截图")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(BuckMeTheme.ink)
                        Text("每张最多识别 20 笔，长账单请分段截图")
                            .font(.caption)
                            .foregroundStyle(BuckMeTheme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26).padding(.horizontal, 12)
                    .background(BuckMeTheme.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(BuckMeTheme.purple.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [6, 4]))
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(BuckMeTheme.border, lineWidth: 0.75)
        }
    }

    private var recognizingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(BuckMeTheme.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text("Gemini 正在逐行解析账单…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BuckMeTheme.ink)
                Text("正在匹配实付金额、商户名称与你的本地分类")
                    .font(.caption)
                    .foregroundStyle(BuckMeTheme.muted)
            }
            Spacer()
        }
        .padding(14)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(BuckMeTheme.border, lineWidth: 0.75)
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("识别未完成", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(BuckMeTheme.danger)
            Text(message)
                .font(.caption)
                .foregroundStyle(BuckMeTheme.muted)
            if lastJPEGData != nil && drafts.isEmpty {
                Button {
                    startRecognition()
                } label: {
                    Label("重新发送此图识别", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(BuckMeTheme.heroGradient, in: Capsule())
                }
                .buttonStyle(BuckMePressStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(BuckMeTheme.danger.opacity(0.35), lineWidth: 0.9)
        }
    }

    private var resultsSection: some View {
        let expenseTotal = selectedDrafts
            .filter { $0.item.type == .expense }
            .reduce(Int64(0)) { $0 + $1.item.amountCents }
        let incomeTotal = selectedDrafts
            .filter { $0.item.type == .income }
            .reduce(Int64(0)) { $0 + $1.item.amountCents }

        return VStack(alignment: .leading, spacing: 10) {
            if let warning { Text(warning).font(.footnote).foregroundStyle(BuckMeTheme.danger) }
            if !duplicates.isEmpty {
                Text("有 \(duplicates.count) 笔疑似重复，默认未选。请核对后逐笔勾选。").font(.footnote)
            }
            if drafts.contains(where: { $0.date == nil }) {
                Text("日期不明或在未来的交易不会自动入账，请先选择日期。").font(.footnote)
            }
            Toggle("保存后记住已核对的商户分类", isOn: $remember).font(.footnote)
            HStack {
                Text("识别明细（已选 \(selectedDrafts.count)/\(drafts.count)）")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(BuckMeTheme.ink)
                Spacer()
                Button(allSelected ? "取消全选" : "选择已核对项") {
                    if allSelected {
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs = selectableIDs
                    }
                    HapticChoreographer.shared.play(.categoryDetent)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(BuckMeTheme.purpleDark)
            }

            if expenseTotal > 0 || incomeTotal > 0 {
                HStack(spacing: 8) {
                    if expenseTotal > 0 {
                        LedgerBadge("支出 \(privacy.mask(CurrencyFormat.groupedYuan(expenseTotal)))")
                    }
                    if incomeTotal > 0 {
                        LedgerBadge("收入 \(privacy.mask(CurrencyFormat.groupedYuan(incomeTotal)))")
                    }
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(drafts.enumerated()), id: \.element.id) { index, draft in
                    draftRow(draft).disabled(draft.date == nil)
                    dateEditor(draft)
                    if index < drafts.count - 1 {
                        Divider().padding(.leading, 48)
                    }
                }
            }
            .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(BuckMeTheme.border, lineWidth: 0.75)
            }
        }
    }

    private func draftRow(_ draft: ReceiptDraft) -> some View {
        let checked = selectedIDs.contains(draft.id)
        let category = categoryByID[draft.item.categoryId]
        let color = category.map { Color(hex: $0.colorHex) } ?? BuckMeTheme.purple
        let isIncome = draft.item.type == .income
        let title = privacy.hideAmounts || draft.item.merchant.isEmpty ? (category?.name ?? "未分类") : draft.item.merchant

        return Button {
            if checked {
                selectedIDs.remove(draft.id)
            } else {
                selectedIDs.insert(draft.id)
            }
            HapticChoreographer.shared.play(.categoryDetent)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(checked ? BuckMeTheme.purple : BuckMeTheme.muted)
                Image(systemName: category?.icon ?? "circle.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(width: 34, height: 34)
                    .background(color.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BuckMeTheme.ink)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(category?.name ?? draft.item.categoryId)
                            .font(.caption)
                            .foregroundStyle(BuckMeTheme.muted)
                        if duplicates.contains(draft.id) {
                            Text("疑似重复").font(.caption).foregroundStyle(BuckMeTheme.danger)
                        }
                    }
                }
                Spacer(minLength: 4)
                Text(privacy.mask(CurrencyFormat.groupedYuan(isIncome ? draft.item.amountCents : -draft.item.amountCents, signed: true)))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(isIncome ? BuckMeTheme.success : BuckMeTheme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(checked ? 1 : 0.55)
    }

    private func dateEditor(_ draft: ReceiptDraft) -> some View {
        HStack {
            DatePicker("交易日期", selection: Binding(get: { draft.date ?? .now }, set: { updateDate($0, for: draft) }),
                       in: ...Date.now, displayedComponents: .date)
            if draft.date == nil {
                Button("确认今天") { updateDate(.now, for: draft) }
            }
        }
        .font(.caption).padding(.horizontal, 13).padding(.bottom, 8)
    }

    private func updateDate(_ date: Date, for draft: ReceiptDraft) {
        guard let index = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        drafts[index].item.occurredDate = ReceiptDraft.dateFormatter().string(from: date)
        guard refreshDuplicates() else { return }
        if !duplicates.contains(draft.id) { selectedIDs.insert(draft.id) }
        else { selectedIDs.remove(draft.id) }
    }

    private func refreshDuplicates() -> Bool {
        do {
            let rows = try context.fetch(FetchDescriptor<BuckMeTransaction>())
            duplicates = ReceiptDraft.possibleDuplicates(drafts, rows: rows)
            return true
        } catch {
            selectedIDs = []
            errorMessage = "暂时无法检查重复交易，请稍后重试。"
            return false
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if selectedDrafts.count == 1, let only = selectedDrafts.first {
                Button {
                    onPrefill(only.item)
                    HapticChoreographer.shared.play(.categoryDetent)
                    dismiss()
                } label: {
                    Text("回填计算器")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BuckMeTheme.purpleDark)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(BuckMeTheme.keypadOperator, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(BuckMePressStyle())

                Button {
                    reviewSelection()
                } label: {
                    Text("一键入账")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(BuckMeTheme.heroGradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(BuckMePressStyle())
            } else {
                Button {
                    reviewSelection()
                } label: {
                    Label("批量记入 \(selectedDrafts.count) 笔账", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(BuckMeTheme.heroGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(BuckMePressStyle())
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        do {
            let rawData = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, item == selectedPhoto else { return }
            guard let rawData, let image = UIImage(data: rawData), let jpeg = Self.compressedJPEG(from: image) else {
                errorMessage = "没能读取这张图片，请换一张再试。"
                return
            }
            previewImage = image
            lastJPEGData = jpeg
        } catch {
            guard !Task.isCancelled, item == selectedPhoto else { return }
            errorMessage = "读取相册图片失败，请换一张再试。"
        }
    }

    private func startRecognition() {
        guard let jpeg = lastJPEGData, !isRecognizing else { return }
        work?.cancel()
        isRecognizing = true
        errorMessage = nil
        work = Task {
            let result = await GeminiClassifier.recognizeImage(jpegData: jpeg, categories: categories)
            guard !Task.isCancelled else { return }
            isRecognizing = false
            switch result {
            case let .success(recognized):
                drafts = recognized.items.map { ReceiptDraft(item: $0) }
                var messages: [String] = []
                if recognized.mayBeTruncated { messages.append("已达 20 笔上限，可能仍有遗漏。请核对并分段识别。") }
                if recognized.skipped > 0 { messages.append("有 \(recognized.skipped) 条未能导入，请对照原图核对。") }
                warning = messages.isEmpty ? nil : messages.joined(separator: "\n")
                if refreshDuplicates() { selectedIDs = selectableIDs }
                HapticChoreographer.shared.play(.categoryDetent)
            case let .failure(failure):
                errorMessage = failure.localizedDescription
            }
        }
    }

    private func reviewSelection() {
        guard refreshDuplicates() else { return }
        if selectedIDs.isDisjoint(with: duplicates) { commitSelected() }
        else { confirmDuplicates = true }
    }

    private func commitSelected() {
        let chosen = selectedDrafts
        guard !chosen.isEmpty, !saved else { return }
        do {
            let batch = try ReceiptImport.save(chosen, categories: categories, in: context, remember: remember)
            saved = true
            let allIncome = chosen.allSatisfy { $0.item.type == .income }
            HapticChoreographer.shared.play(allIncome ? .incomeConfirm : .expenseConfirm)
            onCommitted("识图已记 \(batch.count) 笔", batch)
            dismiss()
        } catch {
            errorMessage = (error as? ReceiptImport.Issue)?.localizedDescription ?? "入账保存失败，请再试一次。"
        }
    }

    private static func compressedJPEG(from image: UIImage, maxSide: CGFloat = 1400, quality: CGFloat = 0.82) -> Data? {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else {
            return image.jpegData(compressionQuality: quality)
        }
        let scale = maxSide / longest
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: quality)
    }
}
