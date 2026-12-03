import Combine
import Foundation
import SwiftData
import SwiftUI

@main @MainActor
struct BuckMeApp: App {
    private let store: Result<ModelContainer, Error>
    @State private var selectedTab = 0
    @Environment(\.scenePhase) private var scenePhase

    init() {
        store = Result { try ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self) }
    }

    var body: some Scene {
        WindowGroup {
            switch store {
            case let .success(container):
                RootTabView(selectedTab: $selectedTab)
                    .modelContainer(container)
                    .task {
                        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: container.mainContext)
                        HapticChoreographer.shared.prepare()
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { HapticChoreographer.shared.prepare() }
                        else { HapticChoreographer.shared.stopContinuous() }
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
