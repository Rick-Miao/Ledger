import Foundation
import SwiftUI
import Observation
import LedgerCore

/// 应用运行时：创建数据库/仓库与各服务，负责启动加载、前台补算、通知/Widget/备份派生工作与入口路由。
@MainActor
final class AppRuntime {
    let store: LedgerStore
    let services: AppServices
    let router: AppRouter
    let syncMonitor: SyncMonitor
    let notifications: NotificationCoordinator

    let persistenceMode: LedgerPersistenceMode
    let fallbackReason: String?
    private(set) var lastAutoBackup: BackupRunResult?

    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var deriving = false
    @ObservationIgnored private var deriveAgain = false

    init() {
        let args = ProcessInfo.processInfo.arguments
        let uiTesting = args.contains("--ui-testing")
        let handle: LedgerPersistenceHandle
        if uiTesting {
            handle = LedgerPersistence.makeAppHandle(cloudKitEnabled: false, inMemory: true)
        } else if Self.shouldEnableCloudKit() {
            handle = LedgerPersistence.makeAppHandle(cloudKitEnabled: true, inMemory: false)
        } else {
            // 模拟器临时构建 / 个人开发团队（免费签名）构建默认使用独立本地库：
            // 无 CloudKit 权限时把 SwiftData 配成 CloudKit 容器会在后台初始化中 SIGTRAP，
            // 无法通过 do/catch 优雅回退。真机+付费开发者团队构建启用 CloudKit；
            // 模拟器可用 `--enable-cloudkit` 显式尝试（需带完整 iCloud 签名权限与已登录 iCloud 账号）。
            let local = LedgerPersistence.makeAppHandle(cloudKitEnabled: false, inMemory: false)
            handle = LedgerPersistenceHandle(
                container: local.container,
                mode: .localOnly,
                fallbackReason: Self.localOnlyFallbackReason
            )
        }
        self.persistenceMode = handle.mode
        self.fallbackReason = handle.fallbackReason
        let repository = SwiftDataLedgerRepository(modelContainer: handle.container)
        self.store = LedgerStore(
            repository: repository,
            deviceID: Self.resolveDeviceID(uiTesting: uiTesting),
            nowProvider: { Date() }
        )
        self.services = AppServices()
        self.router = AppRouter()
        self.syncMonitor = SyncMonitor()
        self.notifications = NotificationCoordinator(isUITesting: uiTesting || services.isUITesting)
    }

    /// 真机签名构建启用 CloudKit（未登录 iCloud 时由系统异步等待，不阻断本地记账）；
    /// 模拟器临时构建默认本机存储，避免无签名 CloudKit 容器初始化崩溃；可用启动参数显式尝试。
    private static func shouldEnableCloudKit() -> Bool {
        #if LEDGER_LOCAL_ONLY
        // 个人开发团队构建（免费签名）没有 iCloud 能力，强制仅本机存储。
        return false
        #endif
        if ProcessInfo.processInfo.arguments.contains("--enable-cloudkit") { return true }
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }

    private static var localOnlyFallbackReason: String {
        #if LEDGER_LOCAL_ONLY
        return "当前为个人使用构建（免费个人开发团队不支持 iCloud），已使用仅本机存储；账本数据保存在本机，可随时导出完整 JSON 备份。"
        #else
        return "当前为 iOS 模拟器临时构建，默认使用仅本机存储；真机签名构建会启用 iCloud，模拟器也可用 --enable-cloudkit 显式尝试。"
        #endif
    }

    private static func resolveDeviceID(uiTesting: Bool) -> String {
        if uiTesting { return "ui-test-device" }
        let key = "ledger.deviceID"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    // MARK: - Lifecycle

    func start() async {
        guard !didStart else { return }
        didStart = true
        BackgroundTaskBridge.shared.handler = { [weak self] in
            await self?.performBackgroundWork()
        }
        syncMonitor.start(mode: persistenceMode, fallbackReason: fallbackReason)
        await store.load()
        guard store.isReady else { return }
        await SpotlightCoordinator.shared.refreshIndex()
        consumePendingShortcutIfPossible()
        if store.settings.onboardingCompleted {
            requestDerivedWork()
        }
    }

    func handleBecameActive() async {
        guard didStart else { return }
        guard store.isReady else { return }
        await store.refresh()
        await syncMonitor.refreshAccountStatus()
        await notifications.refreshAuthorizationStatus()
        consumePendingShortcutIfPossible()
        if store.settings.onboardingCompleted {
            requestDerivedWork()
        }
    }

    /// 将数据变化后的提醒/Widget/备份等派生工作串行合并；写入引发的 tick 会合并到同一轮循环。
    func requestDerivedWork() {
        guard store.isReady, store.settings.onboardingCompleted else { return }
        if deriving {
            deriveAgain = true
            return
        }
        deriving = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.deriveAgain = false
                await self.performDerivedWorkNow()
            } while self.deriveAgain && !Task.isCancelled
            self.deriving = false
        }
    }

    private func performDerivedWorkNow() async {
        guard store.isReady, store.settings.onboardingCompleted, !services.isLocked else { return }
        _ = try? await store.processRecurringDue()
        await notifications.synchronize(store: store)
        await WidgetSnapshotCoordinator.shared.refresh(store: store, services: services)
        await performAutoBackupIfAvailable()
        consumePendingShortcutIfPossible()
    }

    private func performBackgroundWork() async {
        if !didStart {
            await start()
        } else {
            await store.refresh()
        }
        guard store.isReady, store.settings.onboardingCompleted else { return }
        _ = try? await store.processRecurringDue()
        await notifications.synchronize(store: store)
        await WidgetSnapshotCoordinator.shared.refresh(store: store, services: services)
        await performAutoBackupIfAvailable()
    }

    private func performAutoBackupIfAvailable() async {
        // 按日机会性本地完整快照：失败/跳过状态由 dataops 服务真实记录，不在 UI 伪造成功。
        let result = store.performAutoBackupIfNeeded()
        lastAutoBackup = result
    }

    // MARK: - Incoming shortcuts / deep links

    func handleOpenURL(_ url: URL) {
        if let request = ShortcutRequestStore.request(from: url) {
            handleIncoming(request)
            return
        }
        guard url.scheme?.lowercased() == "ledger" else { return }
        switch (url.host ?? "").lowercased() {
        case "overview", "home":
            router.selectedTab = .overview
        case "bills":
            router.selectedTab = .bills
        case "accounts":
            router.selectedTab = .accounts
        case "statistics", "stats":
            router.selectedTab = .statistics
        case "settings":
            handleIncoming(.settings)
        default:
            break
        }
    }

    func handleSpotlight(identifier: String) {
        guard let request = SpotlightCoordinator.shared.route(for: identifier) else { return }
        handleIncoming(request)
    }

    private func handleIncoming(_ request: ShortcutRequest) {
        guard store.isReady, store.settings.onboardingCompleted, !services.isLocked else {
            // 保留请求，待解锁/完成引导后消费；不绕过锁。
            ShortcutRequestStore.post(request)
            return
        }
        apply(request)
    }

    func consumePendingShortcutIfPossible() {
        guard store.isReady, store.settings.onboardingCompleted, !services.isLocked else { return }
        guard let request = ShortcutRequestStore.consume() else { return }
        apply(request)
    }

    private func apply(_ request: ShortcutRequest) {
        switch request {
        case .quickAdd(let kind, let templateID, let accountID):
            router.openQuickAdd(templateID: templateID, kind: kind, accountID: accountID)
        case .bills:
            router.selectedTab = .bills
        case .accounts:
            router.selectedTab = .accounts
        case .statistics:
            router.selectedTab = .statistics
        case .templates:
            router.openTemplates()
        case .budgets:
            router.openBudgets()
        case .savings:
            router.openSavings()
        case .settings:
            router.openSettings()
        }
    }

    /// 删除全部数据/重置后清理本机派生状态；外部导出副本不由 App 控制。
    func clearDerivedData() async {
        ShortcutRequestStore.clear()
        WidgetSnapshotCoordinator.shared.clear()
        await notifications.clearAll()
        await SpotlightCoordinator.shared.clearAll()
    }
}
