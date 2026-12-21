import Foundation
import Observation
import CloudKit
import CoreData
import LedgerCore

/// 真实 iCloud 状态监视器：只依据 CKAccountStatus 与 NSPersistentCloudKitContainer 事件更新，
/// 不把“容器已创建”或“本地保存成功”伪装为已同步。
@MainActor
@Observable
final class SyncMonitor {
    private(set) var mode: LedgerPersistenceMode = .localOnly
    private(set) var fallbackReason: String?
    private(set) var accountStatus: CKAccountStatus?
    private(set) var isCheckingAccount = false
    private(set) var accountError: String?
    private(set) var isSyncing = false
    private(set) var lastExportSuccessAt: Date?
    private(set) var lastImportSuccessAt: Date?
    private(set) var lastFailureAt: Date?
    private(set) var lastFailureMessage: String?
    private(set) var lastEventDescription: String?

    @ObservationIgnored private let containerIdentifier = LedgerPersistence.cloudContainerID
    @ObservationIgnored private var eventObserver: NSObjectProtocol?
    @ObservationIgnored private var accountObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var activeEvents: Set<UUID> = []

    func start(mode: LedgerPersistenceMode, fallbackReason: String?) {
        self.mode = mode
        self.fallbackReason = fallbackReason
        guard !started else { return }
        started = true
        guard mode == .cloudKit else {
            accountStatus = nil
            if mode == .localOnly, fallbackReason == nil {
                lastEventDescription = "已配置为仅本机存储"
            }
            return
        }
        eventObserver = NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event else { return }
            Task { @MainActor [weak self] in
                self?.handle(event: event)
            }
        }
        accountObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAccountStatus()
            }
        }
        Task { await refreshAccountStatus() }
    }

    func refreshAccountStatus() async {
        guard mode == .cloudKit else { return }
        guard !isCheckingAccount else { return }
        isCheckingAccount = true
        defer { isCheckingAccount = false }
        do {
            let status = try await CKContainer(identifier: containerIdentifier).accountStatus()
            accountStatus = status
            accountError = nil
        } catch {
            accountStatus = nil
            accountError = error.localizedDescription
        }
    }

    private func handle(event: NSPersistentCloudKitContainer.Event) {
        let typeName: String
        switch event.type {
        case .setup: typeName = "初始化"
        case .import: typeName = "拉取"
        case .export: typeName = "上传"
        @unknown default: typeName = "同步"
        }
        if event.endDate == nil {
            activeEvents.insert(event.identifier)
            isSyncing = true
            lastEventDescription = "iCloud \(typeName)进行中"
            return
        }
        activeEvents.remove(event.identifier)
        isSyncing = !activeEvents.isEmpty
        let end = event.endDate ?? Date()
        if event.succeeded {
            switch event.type {
            case .import:
                lastImportSuccessAt = end
                lastEventDescription = "最近拉取成功"
            case .export:
                lastExportSuccessAt = end
                lastEventDescription = "最近上传成功"
            case .setup:
                lastEventDescription = "iCloud 同步已初始化"
            @unknown default:
                lastEventDescription = "iCloud 同步事件完成"
            }
            lastFailureAt = nil
            lastFailureMessage = nil
        } else {
            lastFailureAt = end
            lastFailureMessage = event.error?.localizedDescription ?? "iCloud \(typeName)失败，本地账本不受影响"
            lastEventDescription = "iCloud \(typeName)失败"
        }
    }

    // MARK: - UI presentation

    var statusHeadline: String {
        switch mode {
        case .inMemory:
            return "内存测试模式 · 仅本次运行"
        case .localOnly:
            return fallbackReason == nil ? "仅本机存储" : "iCloud 不可用 · 仅本机记账"
        case .cloudKit:
            if isCheckingAccount && accountStatus == nil { return "正在检查 iCloud…" }
            if accountError != nil, accountStatus == nil { return "iCloud 状态未知 · 仅本机记账" }
            guard let accountStatus else { return "正在检查 iCloud…" }
            switch accountStatus {
            case .available:
                if isSyncing { return "iCloud 同步中…" }
                if lastFailureAt != nil { return "iCloud 同步异常 · 可稍后重试" }
                if lastExportSuccessAt != nil { return "iCloud 已登录 · 最近上传成功" }
                return "iCloud 已登录 · 等待系统同步"
            case .noAccount:
                return "未登录 iCloud · 仅本机记账"
            case .restricted:
                return "iCloud 受限 · 仅本机记账"
            case .temporarilyUnavailable:
                return "iCloud 暂时不可用 · 仅本机记账"
            case .couldNotDetermine:
                return "iCloud 状态未知 · 仅本机记账"
            @unknown default:
                return "iCloud 状态未知 · 仅本机记账"
            }
        }
    }

    var detailText: String {
        switch mode {
        case .inMemory:
            return "数据仅在内存中存在，用于测试或预览，不会同步到 iCloud。"
        case .localOnly:
            if let fallbackReason, !fallbackReason.isEmpty {
                return "云端存储初始化失败，已回退到独立本地库，不会删除或重建账本。原因：\(fallbackReason)"
            }
            return "数据保存在本机，不参与 iCloud 同步。"
        case .cloudKit:
            var parts: [String] = []
            parts.append("SwiftData + CloudKit 私有库：本地保存后由系统异步同步，不阻塞记账；余额来自本机已验证投影。")
            if let accountError { parts.append("账号状态检查失败：\(accountError)") }
            if let lastFailureMessage { parts.append("最近失败：\(lastFailureMessage)") }
            if isSyncing { parts.append("系统正在执行同步事件，请勿退出。") }
            parts.append("系统不保证跨设备即时一致；只有近期成功上传事件才显示“最近上传成功”。")
            return parts.joined(separator: "\n")
        }
    }

    var accountStatusLabel: String {
        guard let accountStatus else { return accountError == nil ? "检查中" : "未知" }
        switch accountStatus {
        case .available: return "已登录"
        case .noAccount: return "未登录"
        case .restricted: return "受限"
        case .temporarilyUnavailable: return "暂时不可用"
        case .couldNotDetermine: return "无法确定"
        @unknown default: return "未知"
        }
    }
}
