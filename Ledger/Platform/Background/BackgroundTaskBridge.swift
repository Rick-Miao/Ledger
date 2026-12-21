import Foundation
import BackgroundTasks

/// 使用系统 BGAppRefreshTask 的可用后台机会做周期补算、备份与快照刷新；
/// 不承诺后台精确时刻，也不把通知当作记账证明。
@MainActor
final class BackgroundTaskBridge {
    static let shared = BackgroundTaskBridge()
    static let taskIdentifier = "com.rickmiao.Ledger.refresh"

    var handler: (@MainActor () async -> Void)?
    private var registered = false

    private init() {}

    /// 在 App 启动早期调用（LedgerApp.init）。重复调用安全。
    func register() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { [weak self] task in
            guard let appTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                await self?.handle(appTask)
            }
        }
    }

    /// 进入后台时请求下一次机会；系统可延后或跳过，不影响前台补算。
    func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // 模拟器/未授权环境会拒绝排程；不影响前台补算，不伪装为已排程。
        }
    }

    private func handle(_ task: BGAppRefreshTask) async {
        schedule()
        let work = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            // App 从后台被唤醒时，SwiftUI 根视图可能仍在初始化；等待其挂载处理器（最多 6 秒）。
            var waited = 0
            while self.handler == nil && waited < 60 && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                waited += 1
            }
            guard let handler = self.handler, !Task.isCancelled else { return false }
            await handler()
            return !Task.isCancelled
        }
        task.expirationHandler = {
            work.cancel()
        }
        let success = await work.value
        task.setTaskCompleted(success: success)
    }
}
