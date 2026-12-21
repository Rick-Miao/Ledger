import SwiftUI
import CoreSpotlight
import LedgerCore

private enum RootSheet: String, Identifiable {
    case quickAdd
    case settings
    case budgets
    case savings
    case templates
    case recurring
    case sharedExpenses
    case export
    case transaction
    case eraseAll

    var id: String { rawValue }
}

struct RootView: View {
    let runtime: AppRuntime
    @Environment(\.scenePhase) private var scenePhase
    @State private var isEraseAllFromLock = false

    var body: some View {
        ZStack {
            rootContent
            if runtime.services.isPrivacyShieldVisible && !runtime.services.isLocked {
                PrivacyShieldView()
                    .transition(.opacity)
                    .zIndex(20)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: runtime.services.isPrivacyShieldVisible)
        .sheet(item: activeSheetBinding) { sheet in
            sheetContent(sheet)
        }
        .ledgerPasswordPromptHost()
        .task { await runtime.start() }
        .onOpenURL { url in runtime.handleOpenURL(url) }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                runtime.handleSpotlight(identifier: identifier)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onChange(of: runtime.store.changeTick) { _, _ in
            runtime.requestDerivedWork()
        }
        .onChange(of: runtime.store.settings.onboardingCompleted) { _, completed in
            if completed {
                runtime.consumePendingShortcutIfPossible()
                runtime.requestDerivedWork()
            } else {
                Task { await runtime.clearDerivedData() }
            }
        }
        .onChange(of: runtime.services.isLocked) { _, locked in
            if locked {
                dismissActiveSheet()
            } else {
                runtime.consumePendingShortcutIfPossible()
                runtime.requestDerivedWork()
            }
            Task { await WidgetSnapshotCoordinator.shared.refresh(store: runtime.store, services: runtime.services) }
        }
        .onChange(of: runtime.services.isAmountHidden) { _, _ in
            Task { await WidgetSnapshotCoordinator.shared.refresh(store: runtime.store, services: runtime.services) }
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        if !runtime.store.isReady {
            if let error = runtime.store.loadError {
                loadErrorView(error)
            } else {
                ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在打开本地账本…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else if !runtime.store.settings.onboardingCompleted {
            OnboardingView()
        } else if runtime.services.isLocked {
            LockScreenView(onRequestEraseAll: { isEraseAllFromLock = true })
        } else {
            MainTabView()
        }
    }

    private func loadErrorView(_ error: String) -> some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ContentUnavailableView {
                Label("无法打开账本", systemImage: "exclamationmark.triangle.fill")
            } description: {
                Text("原数据不会被自动删除。你可以重试；若问题持续，请先不要重装应用并保留现场。\n\n\(error)")
            } actions: {
                Button("重试") {
                    Task { await runtime.store.load() }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("root.retryLoad")
            }
            .padding(24)
        }
    }

    // MARK: - Sheet routing

    private var activeSheet: RootSheet? {
        if runtime.router.isQuickAddPresented { return .quickAdd }
        if isEraseAllFromLock { return .eraseAll }
        if runtime.router.presentedTransactionID != nil { return .transaction }
        if runtime.router.isSettingsPresented { return .settings }
        if runtime.router.isBudgetListPresented { return .budgets }
        if runtime.router.isSavingsListPresented { return .savings }
        if runtime.router.isTemplatesPresented { return .templates }
        if runtime.router.isRecurringPresented { return .recurring }
        if runtime.router.isSharedExpensesPresented { return .sharedExpenses }
        if runtime.router.isExportPresented { return .export }
        return nil
    }

    private var activeSheetBinding: Binding<RootSheet?> {
        Binding(
            get: { activeSheet },
            set: { newValue in
                if newValue == nil { dismissActiveSheet() }
            }
        )
    }

    private func dismissActiveSheet() {
        if runtime.router.isQuickAddPresented { runtime.router.dismissQuickAdd() }
        runtime.router.isSettingsPresented = false
        runtime.router.isBudgetListPresented = false
        runtime.router.isSavingsListPresented = false
        runtime.router.isTemplatesPresented = false
        runtime.router.isRecurringPresented = false
        runtime.router.isSharedExpensesPresented = false
        runtime.router.isExportPresented = false
        runtime.router.exportInitialFilter = nil
        runtime.router.presentedTransactionID = nil
        isEraseAllFromLock = false
    }

    @ViewBuilder
    private func sheetContent(_ sheet: RootSheet) -> some View {
        Group {
            switch sheet {
            case .quickAdd:
                TransactionEditorSheet(
                    templateID: runtime.router.quickAddTemplateID,
                    existingTransactionID: nil,
                    initialKind: runtime.router.quickAddKind,
                    initialAccountID: runtime.router.quickAddAccountID
                )
            case .settings:
                NavigationStack { SettingsView() }
            case .budgets:
                NavigationStack {
                    BudgetListView()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismissActiveSheet() } } }
                }
            case .savings:
                NavigationStack {
                    SavingsGoalListView()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismissActiveSheet() } } }
                }
            case .templates:
                NavigationStack {
                    TemplatesView()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismissActiveSheet() } } }
                }
            case .recurring:
                NavigationStack {
                    RecurringRulesView()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismissActiveSheet() } } }
                }
            case .sharedExpenses:
                NavigationStack {
                    SharedExpensesView()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismissActiveSheet() } } }
                }
            case .export:
                NavigationStack { ExportView(initialFilter: runtime.router.exportInitialFilter) }
            case .transaction:
                if let id = runtime.router.presentedTransactionID {
                    NavigationStack {
                        TransactionDetailView(transactionID: id)
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismissActiveSheet() } } }
                    }
                }
            case .eraseAll:
                NavigationStack {
                    DeleteAllDataView(onFinished: {
                        isEraseAllFromLock = false
                    }, isLockRecovery: true)
                }
            }
        }
        .ledgerPasswordPromptHost()
    }

    // MARK: - Lifecycle

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            runtime.services.handleDidBecomeActive()
            Task { await runtime.handleBecameActive() }
        case .inactive:
            runtime.services.handleWillResignActive()
            Task { await WidgetSnapshotCoordinator.shared.refresh(store: runtime.store, services: runtime.services) }
        case .background:
            runtime.services.handleEnteredBackground()
            Task { await WidgetSnapshotCoordinator.shared.refresh(store: runtime.store, services: runtime.services) }
            BackgroundTaskBridge.shared.schedule()
        @unknown default:
            break
        }
    }
}

struct MainTabView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.selectedTab) {
            Tab("总览", systemImage: "house.fill", value: LedgerTab.overview) {
                DashboardView()
            }
            Tab("账单", systemImage: "list.bullet.rectangle.portrait", value: LedgerTab.bills) {
                BillsView()
            }
            Tab("账户", systemImage: "building.columns.fill", value: LedgerTab.accounts) {
                AccountsView()
            }
            Tab("统计", systemImage: "chart.xyaxis.line", value: LedgerTab.statistics) {
                StatisticsView()
            }
        }
        .tabViewBottomAccessory {
            Button {
                router.openQuickAdd(kind: .expense)
            } label: {
                Label("记一笔", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("tab.quickAdd")
        }
    }
}
