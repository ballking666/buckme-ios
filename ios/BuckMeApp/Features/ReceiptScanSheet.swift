import Foundation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit

@MainActor
struct ReceiptScanSheet: View {
    let categories: [BuckMeCategory]
    let onPrefill: (GeminiVisionItem) -> Void
    let onCommitted: (String) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var gemini = GeminiSettings.shared
    @ObservedObject private var privacy = PrivacyManager.shared

    @State private var selectedPhoto: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var lastJPEGData: Data?
    @State private var isRecognizing = false
    @State private var errorMessage: String?
    @State private var drafts: [DraftScanItem] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var showsGeminiSettings = false

    private struct DraftScanItem: Identifiable {
        let id = UUID()
        let item: GeminiVisionItem
    }

    private var categoryByID: [String: BuckMeCategory] {
        Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    }

    private var selectedDrafts: [DraftScanItem] {
        drafts.filter { selectedIDs.contains($0.id) }
    }

    private var allSelected: Bool {
        !drafts.isEmpty && selectedIDs.count == drafts.count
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
                guard let item else { return }
                Task { await loadAndRecognize(item) }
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
                        .scaledToFill()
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
                        Text("自动过滤订单号、优惠原价和地铁线路号，仅保留真实实付/入账金额。")
                            .font(.caption)
                            .foregroundStyle(BuckMeTheme.muted)
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label("换一张截图", systemImage: "photo.on.rectangle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(BuckMeTheme.purpleDark)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(BuckMeTheme.keypadOperator, in: Capsule())
                        }
                        .disabled(isRecognizing)
                    }
                    Spacer(minLength: 0)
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
                        Text("支持单笔消费凭证，也支持长截图一次识出多笔流水")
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
            if let lastJPEGData {
                Button {
                    Task { await recognize(jpegData: lastJPEGData) }
                } label: {
                    Label("重新识别", systemImage: "arrow.clockwise")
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
            HStack {
                Text("识别明细（已选 \(selectedDrafts.count)/\(drafts.count)）")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(BuckMeTheme.ink)
                Spacer()
                Button(allSelected ? "取消全选" : "全选") {
                    if allSelected {
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs = Set(drafts.map(\.id))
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
                    draftRow(draft)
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

    private func draftRow(_ draft: DraftScanItem) -> some View {
        let checked = selectedIDs.contains(draft.id)
        let category = categoryByID[draft.item.categoryId]
        let color = category.map { Color(hex: $0.colorHex) } ?? BuckMeTheme.purple
        let isIncome = draft.item.type == .income
        let title = draft.item.merchant.isEmpty ? (category?.name ?? "未分类") : draft.item.merchant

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
                        if let day = draft.item.occurredDate, !day.isEmpty {
                            Text("· \(day)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(BuckMeTheme.muted)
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
                    commitSelected()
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
                    commitSelected()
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

    private func loadAndRecognize(_ item: PhotosPickerItem) async {
        errorMessage = nil
        drafts = []
        selectedIDs = []
        do {
            guard let rawData = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: rawData),
                  let jpeg = Self.compressedJPEG(from: image) else {
                errorMessage = "没能读取这张图片，请换一张再试。"
                return
            }
            previewImage = image
            lastJPEGData = jpeg
            await recognize(jpegData: jpeg)
        } catch {
            errorMessage = "读取相册图片失败：\(error.localizedDescription)"
        }
    }

    private func recognize(jpegData: Data) async {
        guard !isRecognizing else { return }
        isRecognizing = true
        errorMessage = nil
        defer { isRecognizing = false }

        switch await GeminiClassifier.recognizeImage(jpegData: jpegData, categories: categories) {
        case let .success(recognized):
            let mapped = recognized.map { DraftScanItem(item: $0) }
            drafts = mapped
            selectedIDs = Set(mapped.map(\.id))
            HapticChoreographer.shared.play(.categoryDetent)
        case let .failure(failure):
            errorMessage = failure.localizedDescription
        }
    }

    private func commitSelected() {
        let chosen = selectedDrafts.map(\.item)
        guard !chosen.isEmpty else { return }

        for item in chosen {
            let occurredAt = Self.parseOccurredDate(item.occurredDate)
            let row = BuckMeTransaction(
                typeRaw: item.type.rawValue,
                amountCents: item.amountCents,
                categoryId: item.categoryId,
                note: item.merchant,
                sourceRaw: "shortcut_ocr",
                occurredAt: occurredAt
            )
            context.insert(row)
            if !item.merchant.isEmpty {
                MerchantCategoryMemory.learn(merchantOrNote: item.merchant, categoryId: item.categoryId, type: item.type)
            }
        }

        do {
            try LedgerBook.save(context)
        } catch {
            errorMessage = "入账保存失败，请再试一次。"
            return
        }

        let allIncome = chosen.allSatisfy { $0.type == .income }
        HapticChoreographer.shared.play(allIncome ? .incomeConfirm : .expenseConfirm)
        let summary: String
        if chosen.count == 1, let first = chosen.first {
            let signed = CurrencyFormat.groupedYuan(first.type == .income ? first.amountCents : -first.amountCents, signed: true)
            let name = categoryByID[first.categoryId]?.name ?? "已归类"
            summary = "识图已记 \(signed) · \(name)"
        } else {
            summary = "已批量识图记入 \(chosen.count) 笔账"
        }
        onCommitted(summary)
        dismiss()
    }

    static func parseOccurredDate(_ text: String?) -> Date {
        guard let text else { return .now }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return .now }
        var comps = DateComponents()
        comps.calendar = Calendar.current
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        comps.minute = 0
        guard let parsed = Calendar.current.date(from: comps) else { return .now }
        return Calendar.current.isDateInToday(parsed) ? .now : parsed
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
