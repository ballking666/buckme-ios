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
        case .off: return "静音"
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
        case .normal: return 1
        case .subtle: return 0.48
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
        case .keypadTick: return ("keypad_tick", "敲数字", "键帽轻轻落下")
        case .keypadBack: return ("keypad_back", "退一格", "木头般的一声轻叩")
        case .categoryDetent: return ("detent_tick", "换分类", "像表冠转过一格")
        case .expenseConfirm: return ("buckme_chime", "记下支出", "两声玻璃轻响，钱有了去处")
        case .incomeConfirm: return ("cash_in", "收入到账", "一枚硬币落袋")
        case .vaultPourStart: return ("vault_pour", "注入金库", "按住，手里的分量慢慢加重")
        case .vaultLockSnap: return ("vault_lock", "锁好金库", "锁舌咔哒一声归位")
        case .budgetWall: return ("budget_bonk", "碰到预算线", "弹两下，给钱包提个醒")
        case .lockWarnTick: return ("lock_warn", "准备开锁", "棘轮又咬紧一格")
        case .undoSnap: return ("undo_whoosh", "撤销操作", "弹簧松开，退回一步")
        case .milestoneBurst: return ("milestone_fanfare", "存到里程碑", "四个音，给这一路攒的钱")
        }
    }

    // Time, intensity and sharpness. The audio attacks use the same time origin.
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
            rebuildPlayers()
        }
    }
    @Published var soundLevel: SoundLevel {
        didSet {
            UserDefaults.standard.set(soundLevel.rawValue, forKey: "buckme.soundLevel")
            rebuildPlayers()
        }
    }

    private var engine: CHHapticEngine?
    private var running = false
    private var sessionReady = false
    private var resources: [BuckMeCue: CHHapticAudioResourceID] = [:]
    private var players: [BuckMeCue: CHHapticPatternPlayer] = [:]
    private var pouring: CHHapticPatternPlayer?
    private var fallbackAudio: [BuckMeCue: AVAudioPlayer] = [:]
    private var fallbackPourStop: Task<Void, Never>?
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let firm = UIImpactFeedbackGenerator(style: .rigid)
    private let notification = UINotificationFeedbackGenerator()
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var interruptionObserver: NSObjectProtocol?

    private init() {
        let prefs = UserDefaults.standard
        hapticLevel = prefs.string(forKey: "buckme.hapticLevel").flatMap(HapticLevel.init(rawValue:)) ?? .full
        soundLevel = prefs.string(forKey: "buckme.soundLevel").flatMap(SoundLevel.init(rawValue:)) ?? .normal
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
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // Ambient mixes automatically. Some routes reject an explicit mixing option.
            do { try session.setCategory(.ambient, options: [.mixWithOthers]) }
            catch { try session.setCategory(.ambient) }
            try session.setActive(true)
            sessionReady = true
            if supportsHaptics {
                if engine == nil {
                    let hardware = try CHHapticEngine(audioSession: session)
                    hardware.isAutoShutdownEnabled = false
                    hardware.stoppedHandler = { [weak self] _ in
                        Task { @MainActor in
                            guard let self else { return }
                            self.running = false
                            self.pouring = nil
                            if UIApplication.shared.applicationState == .active { self.prepare() }
                        }
                    }
                    hardware.resetHandler = { [weak self] in
                        Task { @MainActor in
                            guard let self else { return }
                            self.running = false
                            self.resources.removeAll()
                            self.players.removeAll()
                            self.pouring = nil
                            if UIApplication.shared.applicationState == .active { self.prepare() }
                        }
                    }
                    engine = hardware
                }
                if let engine {
                    try engine.start()
                    for cue in BuckMeCue.allCases where resources[cue] == nil {
                        if let url = soundURL(cue) {
                            resources[cue] = try? engine.registerAudioResource(url, options: [:])
                        }
                    }
                    running = true
                    rebuildPlayers()
                    return
                }
            }
        } catch { running = false }
        prepareFallback()
    }

    private func prepareFallback() {
        light.prepare()
        firm.prepare()
        notification.prepare()
        guard sessionReady else { return }
        for cue in BuckMeCue.allCases where fallbackAudio[cue] == nil {
            if let url = soundURL(cue), let player = try? AVAudioPlayer(contentsOf: url) {
                player.prepareToPlay()
                fallbackAudio[cue] = player
            }
        }
    }

    private func rebuildPlayers() {
        stopContinuous()
        for player in players.values { try? player.stop(atTime: CHHapticTimeImmediate) }
        if soundLevel == .off { for audio in fallbackAudio.values { audio.stop() } }
        players.removeAll()
        guard running, let engine, hapticLevel != .off || soundLevel != .off else { return }
        for cue in BuckMeCue.allCases where soundLevel == .off || resources[cue] != nil {
            if let pattern = try? pattern(for: cue, pourDuration: 0.45) {
                players[cue] = try? engine.makePlayer(with: pattern)
            }
        }
    }

    private func pattern(for cue: BuckMeCue, pourDuration: TimeInterval) throws -> CHHapticPattern {
        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []
        if soundLevel != .off, let resource = resources[cue] {
            let volume = CHHapticEventParameter(parameterID: .audioVolume, value: soundLevel.gain)
            // This initializer creates an .audioCustom event tied to the registered WAV.
            if cue == .vaultPourStart {
                events.append(CHHapticEvent(audioResourceID: resource, parameters: [volume],
                                            relativeTime: 0, duration: min(0.45, pourDuration)))
            } else {
                events.append(CHHapticEvent(audioResourceID: resource, parameters: [volume], relativeTime: 0))
            }
        }
        if hapticLevel != .off {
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
                    .init(relativeTime: 0, value: 0.12),
                    .init(relativeTime: pourDuration * 0.52, value: 0.50),
                    .init(relativeTime: pourDuration, value: 1)
                ], relativeTime: 0))
            }
        }
        return try CHHapticPattern(events: events, parameterCurves: curves)
    }

    func play(_ cue: BuckMeCue) {
        if cue == .vaultPourStart { playVaultPour(duration: 0.45); return }
        guard hapticLevel != .off || soundLevel != .off else { return }
        if !running && (supportsHaptics || !sessionReady) { prepare() }
        if running, let player = players[cue] {
            do { try player.start(atTime: CHHapticTimeImmediate); return } catch {}
        }
        playFallback(cue)
    }

    func playVaultPour(duration: TimeInterval) {
        stopContinuous()
        guard duration.isFinite, duration > 0, hapticLevel != .off || soundLevel != .off else { return }
        let length = min(duration, 30)
        if !running && (supportsHaptics || !sessionReady) { prepare() }
        if running, let engine, soundLevel == .off || resources[.vaultPourStart] != nil {
            do {
                if length == 0.45 { pouring = players[.vaultPourStart] }
                else { pouring = try engine.makePlayer(with: pattern(for: .vaultPourStart, pourDuration: length)) }
                if let pouring { try pouring.start(atTime: CHHapticTimeImmediate); return }
            } catch { pouring = nil }
        }
        playFallback(.vaultPourStart)
        if let audio = fallbackAudio[.vaultPourStart], audio.isPlaying, length < audio.duration {
            fallbackPourStop = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(length)) } catch { return }
                audio.stop()
            }
        }
    }

    func stopContinuous() {
        fallbackPourStop?.cancel()
        fallbackPourStop = nil
        try? pouring?.stop(atTime: CHHapticTimeImmediate)
        pouring = nil
        fallbackAudio[.vaultPourStart]?.stop()
    }

    private func playFallback(_ cue: BuckMeCue) {
        if soundLevel != .off && sessionReady {
            if fallbackAudio[cue] == nil { prepareFallback() }
            if let audio = fallbackAudio[cue] {
                audio.currentTime = 0
                audio.volume = soundLevel.gain
                audio.play()
            }
        }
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
