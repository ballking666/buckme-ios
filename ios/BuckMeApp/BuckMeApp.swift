import Combine
import Foundation
import SwiftData
import SwiftUI
import UIKit

@main @MainActor
struct BuckMeApp: App {
    private let store: Result<ModelContainer, Error>
    @State private var selectedTab = 0
    @ObservedObject private var lock = AppLockManager.shared
    @State private var autoUnlockOnReturn = true
    @Environment(\.scenePhase) private var scenePhase

    init() {
        store = Result { try ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self) }
    }

    var body: some Scene {
        WindowGroup {
            switch store {
            case let .success(container):
                let covered = lock.lockEnabled && (lock.isLocked || scenePhase != .active)
                RootTabView(selectedTab: $selectedTab)
                    .modelContainer(container)
                    .accessibilityHidden(covered)
                    .allowsHitTesting(!covered)
                    .background { AppLockCover(covered: covered) }
                    .task {
                        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: container.mainContext)
                        HapticChoreographer.shared.prepare()
                    }
                    .onChange(of: scenePhase, initial: true) { _, phase in
                        if phase == .active {
                            HapticChoreographer.shared.prepare()
                            if lock.lockEnabled && lock.isLocked && autoUnlockOnReturn {
                                autoUnlockOnReturn = false
                                Task { _ = await lock.authenticate() }
                            }
                        } else {
                            HapticChoreographer.shared.stopContinuous()
                            if phase == .background {
                                autoUnlockOnReturn = true
                                lock.lockIfEnabled()
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in
                        if let rows = try? container.mainContext.fetch(FetchDescriptor<BuckMeTransaction>()) {
                            SyncManager.shared.refreshWidget(transactions: rows)
                        }
                    }
                    .onOpenURL { url in
                        if url.scheme?.lowercased() == "buckme" && url.host?.lowercased() == "quick-add" {
                            selectedTab = 0
                        }
                    }
            case .failure:
                ContentUnavailableView("暂时打不开账本", systemImage: "lock.doc",
                                       description: Text("请确认手机已解锁、储存空间充足，再重新打开 buckme。"))
            }
        }
    }
}

// A scene-level cover also shields a sheet or share preview presented above the tab view.
private struct AppLockCover: UIViewRepresentable {
    let covered: Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) { view.covered = covered }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        NotificationCenter.default.removeObserver(view)
        view.covered = false
    }

    final class Anchor: UIView {
        var covered = false { didSet { updateCover() } }
        private weak var hostWindow: UIWindow?
        private var cover: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Full-screen presentations can temporarily detach the presenting view.
            guard let window, let scene = window.windowScene else { return }
            hostWindow = window
            let center = NotificationCenter.default
            center.removeObserver(self, name: UIScene.willDeactivateNotification, object: nil)
            center.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
            center.addObserver(self, selector: #selector(willDeactivate(_:)), name: UIScene.willDeactivateNotification, object: scene)
            center.addObserver(self, selector: #selector(didActivate(_:)), name: UIScene.didActivateNotification, object: scene)
            updateCover()
        }

        @objc private func willDeactivate(_: Notification) {
            if AppLockManager.shared.lockEnabled { covered = true }
        }

        @objc private func didActivate(_: Notification) { covered = AppLockManager.shared.isLocked }

        private func updateCover() {
            guard covered, let scene = hostWindow?.windowScene else {
                cover?.isHidden = true
                cover = nil
                return
            }
            guard cover == nil else { return }
            hostWindow?.endEditing(true)
            let shield = UIWindow(windowScene: scene)
            shield.windowLevel = .alert + 1
            shield.backgroundColor = UIColor(BuckMeTheme.canvas)
            shield.accessibilityViewIsModal = true
            shield.rootViewController = UIHostingController(rootView: AppUnlockView())
            shield.isHidden = false
            cover = shield
        }
    }
}

@MainActor
private struct AppUnlockView: View {
    @ObservedObject private var lock = AppLockManager.shared

    var body: some View {
        ZStack {
            BuckMeTheme.canvas.ignoresSafeArea()
            VStack(spacing: 18) {
                HStack(spacing: 7) {
                    BuckMeLogoMark(size: 28)
                    Text(verbatim: "buckme").font(.system(.title, design: .rounded, weight: .black))
                }
                BuckMeMascotView(mood: .hopeful).accessibilityHidden(true)
                Button {
                    Task { _ = await lock.authenticate() }
                } label: {
                    Label("面容 / 密码解锁", systemImage: "faceid")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 22).frame(height: 46)
                        .background(BuckMeTheme.heroGradient, in: Capsule())
                }
                .buttonStyle(BuckMePressStyle())
                if let message = lock.authError { Text(message).font(.footnote).foregroundStyle(BuckMeTheme.muted) }
            }
            .foregroundStyle(BuckMeTheme.ink)
        }
    }
}
