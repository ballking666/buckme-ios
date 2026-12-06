import SwiftUI

@MainActor
struct SoundHapticLabView: View {
    @ObservedObject private var haptics = HapticChoreographer.shared
    @State private var selectedCue: BuckMeCue?
    @State private var auditionCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                enginePanel
                levels
                soundboard
            }
            .padding(16)
        }
        .background(BuckMeTheme.canvas)
        .navigationTitle("声触实验室").navigationBarTitleDisplayMode(.inline)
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
}
