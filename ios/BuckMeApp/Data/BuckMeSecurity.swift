import Combine
import Foundation
import LocalAuthentication

@MainActor
final class PrivacyManager: ObservableObject {
    static let shared = PrivacyManager()
    private static let key = "buckme.privacy.hideOnLaunch"
    private let defaults: UserDefaults
    @Published var hideAmounts: Bool
    @Published var hideOnLaunch: Bool {
        didSet { defaults.set(hideOnLaunch, forKey: Self.key) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let hidden = defaults.bool(forKey: Self.key)
        hideOnLaunch = hidden
        hideAmounts = hidden
    }

    func toggle() {
        hideAmounts.toggle()
        HapticChoreographer.shared.play(.categoryDetent)
    }

    func mask(_ text: String) -> String { hideAmounts ? "¥****" : text }
}

@MainActor
final class AppLockManager: ObservableObject {
    static let shared = AppLockManager()
    private static let key = "buckme.security.appLockEnabled"
    private let defaults: UserDefaults
    private var activeContext: LAContext?

    @Published private(set) var lockEnabled: Bool {
        didSet { defaults.set(lockEnabled, forKey: Self.key) }
    }
    @Published private(set) var isLocked: Bool
    @Published private(set) var authError: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let enabled = defaults.bool(forKey: Self.key)
        lockEnabled = enabled
        isLocked = enabled
    }

    func lockIfEnabled() {
        activeContext?.invalidate()
        activeContext = nil
        if lockEnabled { isLocked = true }
    }

    func authenticate() async -> Bool {
        guard lockEnabled && isLocked else { return true }
        return await verifyOwner(enabling: false)
    }

    func setLockEnabled(_ enabled: Bool) async -> Bool {
        if enabled {
            if lockEnabled { return true }
            return await verifyOwner(enabling: true)
        }
        activeContext?.invalidate()
        activeContext = nil
        lockEnabled = false
        isLocked = false
        authError = nil
        return true
    }

    private func verifyOwner(enabling: Bool) async -> Bool {
        guard activeContext == nil else { return false }
        let context = LAContext()
        var reason: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &reason) else {
            authError = reason?.code == LAError.Code.passcodeNotSet.rawValue ? "请先设置设备密码" : "暂时无法验证身份"
            return false
        }
        activeContext = context
        authError = nil
        defer { if activeContext === context { activeContext = nil } }
        do {
            let verified = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 buckme")
            guard activeContext === context, verified else { return false }
            if enabling { lockEnabled = true }
            isLocked = false
            return true
        } catch {
            if activeContext === context { authError = "未通过验证" }
            return false
        }
    }
}
