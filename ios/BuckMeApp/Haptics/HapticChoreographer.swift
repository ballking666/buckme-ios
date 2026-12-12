import AVFoundation
import Combine
import CoreHaptics
import Foundation
import UIKit

enum HapticLevel: String, CaseIterable, Codable, Identifiable {
    case full, crisp, soft, off
    var id: Self { self }
    var titleZh: String {
        switch self {
        case .full: return "满血"
        case .crisp: return "清脆"
        case .soft: return "柔和"
        case .off: return "关闭"
        }
    }
    fileprivate var gain: Float {
        switch self {
        case .full: return 1
        case .crisp: return 0.72
        case .soft: return 0.36
        case .off: return 0
        }
    }
}

enum SoundLevel: String, CaseIterable, Codable, Identifiable {
    case normal, subtle, off
    var id: Self { self }
    var titleZh: String {
        switch self {
        case .normal: return "适中"
        case .subtle: return "轻柔"
        case .off: return "静音"
        }
    }
    fileprivate var gain: Float {
        switch self {
        case .normal: return 0.90
        case .subtle: return 0.42
        case .off: return 0
        }
    }
}

enum BuckMeCue: String, CaseIterable, Identifiable {
    case keypadTick, keypadBack, categoryDetent, expenseConfirm, incomeConfirm, vaultPourStart,
         vaultLockSnap, budgetWall, lockWarnTick, undoSnap, milestoneBurst

    var id: Self { self }
    var titleZh: String { details.title }
    var subtitleZh: String { details.subtitle }
    fileprivate var filename: String { details.file }

    var symbolName: String {
        switch self {
        case .keypadTick: return "number"
        case .keypadBack: return "delete.left"
        case .categoryDetent: return "dial.medium"
        case .expenseConfirm: return "bag.badge.minus"
        case .incomeConfirm: return "yensign.circle"
        case .vaultPourStart: return "drop.fill"
        case .vaultLockSnap: return "lock.shield.fill"
        case .budgetWall: return "exclamationmark.triangle.fill"
        case .lockWarnTick: return "lock.rotation"
        case .undoSnap: return "arrow.uturn.backward"
        case .milestoneBurst: return "sparkles"
        }
    }

    var mascotMood: BuckMeMood {
        switch self {
        case .budgetWall: return .shocked
        case .lockWarnTick: return .crying
        case .milestoneBurst: return .celebrating
        case .incomeConfirm, .vaultLockSnap: return .proud
        case .undoSnap: return .glum
        case .keypadTick, .keypadBack, .categoryDetent, .expenseConfirm, .vaultPourStart: return .hopeful
        }
    }

    private var details: (file: String, title: String, subtitle: String) {
        switch self {
        case .keypadTick: return ("keypad_tick", "敲数字", "短促键帽声")
        case .keypadBack: return ("keypad_back", "退一格", "低沉回退音")
        case .categoryDetent: return ("detent_tick", "切分类", "轻巧拨盘音")
        case .expenseConfirm: return ("buckme_chime", "记下支出", "双音清脆确认")
        case .incomeConfirm: return ("cash_in", "收入到账", "三音上行提示")
        case .vaultPourStart: return ("vault_pour", "长按存金库", "持续渐强注水")
        case .vaultLockSnap: return ("vault_lock", "金库落锁", "清脆锁舌归位")
        case .budgetWall: return ("budget_bonk", "超出预算", "低频双震提醒")
        case .lockWarnTick: return ("lock_warn", "破锁预警", "重拍棘轮提示")
        case .undoSnap: return ("undo_whoosh", "撤销删除", "轻快回弹音")
        case .milestoneBurst: return ("milestone_fanfare", "达成里程碑", "四音和弦提示")
        }
    }

    // Time, intensity and sharpness aligned to each WAV transient.
    fileprivate var strikes: [(TimeInterval, Float, Float)] {
        switch self {
        case .keypadTick: return [(0, 0.52, 0.82)]
        case .keypadBack: return [(0, 0.60, 0.32)]
        case .categoryDetent: return [(0, 0.32, 0.94)]
        case .expenseConfirm: return [(0, 0.72, 0.60), (0.042, 0.43, 0.90)]
        case .incomeConfirm: return [(0, 0.76, 0.78), (0.053, 0.50, 0.84), (0.089, 0.38, 0.95)]
        case .vaultPourStart: return []
        case .vaultLockSnap: return [(0, 1, 0.62), (0.025, 0.68, 0.96)]
        case .budgetWall: return [(0, 0.84, 0.18), (0.06, 0.64, 0.28)]
        case .lockWarnTick: return [(0, 0.95, 0.68), (0.029, 0.43, 0.95)]
        case .undoSnap: return [(0, 0.56, 0.78), (0.021, 0.30, 0.50)]
        case .milestoneBurst: return [(0, 0.58, 0.58), (0.087, 0.64, 0.67), (0.174, 0.78, 0.76), (0.269, 1, 0.92)]
        }
    }
}

@MainActor final class HapticChoreographer: ObservableObject {
    static let shared = HapticChoreographer()

    @Published var hapticLevel: HapticLevel {
        didSet {
            UserDefaults.standard.set(hapticLevel.rawValue, forKey: "buckme.hapticLevel")
            rebuildHapticPlayers()
        }
    }
    @Published var soundLevel: SoundLevel {
        didSet {
            UserDefaults.standard.set(soundLevel.rawValue, forKey: "buckme.soundLevel")
            if soundLevel == .off {
                stopAllAudio()
                audioVoices.removeAll()
                voiceCursor.removeAll()
                sessionReady = false
            } else if oldValue == .off {
                configureAudioSession()
                loadAudioBank()
            }
        }
    }
    @Published var respectSilentMode: Bool {
        didSet {
            UserDefaults.standard.set(respectSilentMode, forKey: "buckme.respectSilentMode")
            configureAudioSession()
        }
    }

    private var engine: CHHapticEngine?
    private var hapticsRunning = false
    private var sessionReady = false
    private var hapticPlayers: [BuckMeCue: CHHapticPatternPlayer] = [:]
    private var pouringHaptic: CHHapticPatternPlayer?
    private var audioVoices: [BuckMeCue: [AVAudioPlayer]] = [:]
    private var voiceCursor: [BuckMeCue: Int] = [:]
    private var pourAudioStop: Task<Void, Never>?

    private let light = UIImpactFeedbackGenerator(style: .light)
    private let firm = UIImpactFeedbackGenerator(style: .rigid)
    private let notification = UINotificationFeedbackGenerator()
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var interruptionObserver: NSObjectProtocol?

    private init() {
        let prefs = UserDefaults.standard
        hapticLevel = prefs.string(forKey: "buckme.hapticLevel").flatMap(HapticLevel.init(rawValue:)) ?? .full
        soundLevel = prefs.string(forKey: "buckme.soundLevel").flatMap(SoundLevel.init(rawValue:)) ?? .normal
        respectSilentMode = (prefs.object(forKey: "buckme.respectSilentMode") as? Bool) ?? true
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if value == AVAudioSession.InterruptionType.ended.rawValue {
                Task { @MainActor in self?.prepare() }
            }
        }
    }

    private func soundURL(_ cue: BuckMeCue) -> URL? {
        Bundle.main.url(forResource: cue.filename, withExtension: "wav")
            ?? Bundle.main.url(forResource: cue.filename, withExtension: "wav", subdirectory: "Sounds")
    }

    func prepare() {
        if soundLevel != .off {
            configureAudioSession()
            loadAudioBank()
        }
        if hapticLevel != .off { prepareHaptics() }
    }

    private func configureAudioSession() {
        guard soundLevel != .off else { return }
        let session = AVAudioSession.sharedInstance()
        let category: AVAudioSession.Category = respectSilentMode ? .ambient : .playback
        do {
            do { try session.setCategory(category, mode: .default, options: [.mixWithOthers]) }
            catch { try session.setCategory(category) }
            try session.setActive(true)
            sessionReady = true
        } catch {
            sessionReady = false
        }
    }

    private func loadAudioBank() {
        for cue in BuckMeCue.allCases where audioVoices[cue] == nil {
            guard let url = soundURL(cue) else { continue }
            let copies = cue == .vaultPourStart ? 1 : 3
            var bank: [AVAudioPlayer] = []
            bank.reserveCapacity(copies)
            for _ in 0..<copies {
                if let player = try? AVAudioPlayer(contentsOf: url) {
                    player.prepareToPlay()
                    bank.append(player)
                }
            }
            if !bank.isEmpty { audioVoices[cue] = bank }
        }
    }

    private func prepareHaptics() {
        light.prepare()
        firm.prepare()
        notification.prepare()
        guard supportsHaptics, !hapticsRunning else { return }
        do {
            if engine == nil {
                let hardware = try CHHapticEngine()
                hardware.playsHapticsOnly = true
                hardware.isAutoShutdownEnabled = false
                hardware.stoppedHandler = { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.hapticsRunning = false
                        self.pouringHaptic = nil
                        if UIApplication.shared.applicationState == .active { self.prepareHaptics() }
                    }
                }
                hardware.resetHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        self.hapticsRunning = false
                        self.hapticPlayers.removeAll()
                        self.pouringHaptic = nil
                        if UIApplication.shared.applicationState == .active { self.prepareHaptics() }
                    }
                }
                engine = hardware
            }
            if let engine {
                try engine.start()
                hapticsRunning = true
                rebuildHapticPlayers()
            }
        } catch {
            hapticsRunning = false
        }
    }

    private func rebuildHapticPlayers() {
        stopContinuousHaptic()
        for player in hapticPlayers.values { try? player.stop(atTime: CHHapticTimeImmediate) }
        hapticPlayers.removeAll()
        guard hapticsRunning, let engine, hapticLevel != .off else { return }
        for cue in BuckMeCue.allCases {
            if let pattern = try? hapticPattern(for: cue, pourDuration: 0.75) {
                hapticPlayers[cue] = try? engine.makePlayer(with: pattern)
            }
        }
    }

    private func hapticPattern(for cue: BuckMeCue, pourDuration: TimeInterval) throws -> CHHapticPattern {
        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []
        for (time, intensity, sharpness) in cue.strikes {
            events.append(CHHapticEvent(eventType: .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: intensity * hapticLevel.gain),
                .init(parameterID: .hapticSharpness, value: sharpness)
            ], relativeTime: time))
        }
        if cue == .vaultPourStart {
            events.append(CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: hapticLevel.gain),
                .init(parameterID: .hapticSharpness, value: 0.42)
            ], relativeTime: 0, duration: pourDuration))
            curves.append(CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
                .init(relativeTime: 0, value: 0.14),
                .init(relativeTime: pourDuration * 0.52, value: 0.52),
                .init(relativeTime: pourDuration, value: 1)
            ], relativeTime: 0))
        }
        return try CHHapticPattern(events: events, parameterCurves: curves)
    }

    @discardableResult
    private func playSound(_ cue: BuckMeCue) -> AVAudioPlayer? {
        guard soundLevel != .off else { return nil }
        if !sessionReady { configureAudioSession() }
        guard sessionReady else { return nil }
        if audioVoices[cue] == nil { loadAudioBank() }
        guard let bank = audioVoices[cue], !bank.isEmpty else { return nil }
        let idx = (voiceCursor[cue] ?? 0) % bank.count
        voiceCursor[cue] = idx + 1
        let player = bank[idx]
        player.stop()
        player.currentTime = 0
        player.volume = soundLevel.gain
        player.play()
        return player
    }

    private func playHaptic(_ cue: BuckMeCue) {
        guard hapticLevel != .off else { return }
        if supportsHaptics && !hapticsRunning { prepareHaptics() }
        if hapticsRunning, let player = hapticPlayers[cue] {
            do { try player.start(atTime: CHHapticTimeImmediate); return } catch {}
        }
        playFallbackHaptic(cue)
    }

    func play(_ cue: BuckMeCue) {
        if cue == .vaultPourStart { playVaultPour(duration: 0.75); return }
        guard hapticLevel != .off || soundLevel != .off else { return }
        playSound(cue)
        playHaptic(cue)
    }

    func playVaultPour(duration: TimeInterval) {
        stopContinuous()
        guard duration.isFinite, duration > 0, hapticLevel != .off || soundLevel != .off else { return }
        let length = min(duration, 30)
        if let player = playSound(.vaultPourStart), length < player.duration {
            pourAudioStop = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(length)) } catch { return }
                player.stop()
            }
        }
        guard hapticLevel != .off else { return }
        if supportsHaptics && !hapticsRunning { prepareHaptics() }
        if hapticsRunning, let engine {
            do {
                if length == 0.75 { pouringHaptic = hapticPlayers[.vaultPourStart] }
                else { pouringHaptic = try engine.makePlayer(with: hapticPattern(for: .vaultPourStart, pourDuration: length)) }
                if let pouringHaptic { try pouringHaptic.start(atTime: CHHapticTimeImmediate); return }
            } catch { pouringHaptic = nil }
        }
        playFallbackHaptic(.vaultPourStart)
    }

    func stopContinuous() {
        pourAudioStop?.cancel()
        pourAudioStop = nil
        stopContinuousHaptic()
        for player in audioVoices[.vaultPourStart] ?? [] { player.stop() }
    }

    private func stopContinuousHaptic() {
        try? pouringHaptic?.stop(atTime: CHHapticTimeImmediate)
        pouringHaptic = nil
    }

    private func stopAllAudio() {
        pourAudioStop?.cancel()
        pourAudioStop = nil
        for bank in audioVoices.values {
            for player in bank { player.stop() }
        }
    }

    private func playFallbackHaptic(_ cue: BuckMeCue) {
        guard hapticLevel != .off else { return }
        if hapticLevel == .full && [.expenseConfirm, .incomeConfirm, .milestoneBurst, .budgetWall].contains(cue) {
            notification.notificationOccurred(cue == .budgetWall ? .warning : .success)
            notification.prepare()
        } else {
            let impact = [.keypadTick, .categoryDetent, .undoSnap].contains(cue) ? light : firm
            impact.impactOccurred(intensity: CGFloat(hapticLevel.gain * (cue.strikes.first?.1 ?? 0.5)))
            impact.prepare()
        }
    }
}
