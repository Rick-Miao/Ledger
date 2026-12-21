import SwiftUI
import LedgerCore

/// 设置中心。
///
/// - 无自身 `NavigationStack`：由根视图以 `NavigationStack { SettingsView() }` 的 sheet 呈现。
/// - 所有条目都是真实可达的页面或真实动作；不提供假开关/占位按钮。
/// - 环境注入：`LedgerStore` / `AppServices` / `AppRouter` / `SyncMonitor` / `NotificationCoordinator`。
struct SettingsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(NotificationCoordinator.self) private var notificationCoordinator
    @Environment(\.dismiss) private var dismiss

    private var activeCategoryCount: Int {
        store.categories.filter { !$0.archived }.count
    }

    private var activeTagCount: Int {
        store.tags.filter { !$0.archived }.count
    }

    private var activeCounterpartyCount: Int {
        store.counterparties.filter { !$0.archived }.count
    }

    private var accountLockValue: String {
        if !services.isAppLockEnabled { return "未启用" }
        return services.isBiometricsEnabled ? "已启用 · 生物识别" : "已启用"
    }

    private var iCloudValue: String {
        switch syncMonitor.mode {
        case .cloudKit:
            return syncMonitor.accountStatusLabel
        case .localOnly:
            return "仅本机"
        case .inMemory:
            return "内存模式"
        }
    }

    var body: some View {
        List {
            bookkeepingSection
            advancedSection
            preferencesSection
            dataSection
            aboutSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("settings.done")
            }
        }
        .task {
            await notificationCoordinator.refreshAuthorizationStatus()
        }
    }

    // MARK: - 记账与分类

    private var bookkeepingSection: some View {
        Section {
            Button {
                // 账户及其类型/分组统一在账户页管理；切 Tab 后关闭设置 sheet。
                router.selectedTab = .accounts
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    SettingsRowLabel(
                        title: "账户管理",
                        systemImage: "building.columns.fill",
                        tint: .blue,
                        subtitle: "账户、账户类型与分组在账户页管理",
                        value: "\(store.accounts.filter { !$0.isSystem }.count) 个"
                    )
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("账户管理，前往账户页管理账户、账户类型与分组")
            .accessibilityIdentifier("settings.accounts")

            NavigationLink {
                CategoryManagementView()
            } label: {
                SettingsRowLabel(
                    title: "分类管理",
                    systemImage: "square.grid.2x2.fill",
                    tint: .orange,
                    subtitle: "两级分类、图标颜色与归档",
                    value: activeCategoryCount > 0 ? "\(activeCategoryCount) 个" : nil
                )
            }
            .accessibilityIdentifier("settings.categories")

            NavigationLink {
                TagManagementView()
            } label: {
                SettingsRowLabel(
                    title: "标签管理",
                    systemImage: "tag.fill",
                    tint: .purple,
                    subtitle: "重命名、归档与合并",
                    value: activeTagCount > 0 ? "\(activeTagCount) 个" : nil
                )
            }
            .accessibilityIdentifier("settings.tags")

            NavigationLink {
                CounterpartyManagementView()
            } label: {
                SettingsRowLabel(
                    title: "商家与交易对象",
                    systemImage: "storefront.fill",
                    tint: .teal,
                    subtitle: "商家、联系人与其他交易对象",
                    value: activeCounterpartyCount > 0 ? "\(activeCounterpartyCount) 个" : nil
                )
            }
            .accessibilityIdentifier("settings.counterparties")
        } header: {
            Text("记账与分类")
        } footer: {
            Text("账户增删改、类型与分组在账户页管理；分类、标签与交易对象在此管理。归档只影响新交易选择，历史仍保留并参与统计。")
        }
    }

    // MARK: - 高级记账

    private var advancedSection: some View {
        Section {
            NavigationLink {
                TemplatesView()
            } label: {
                SettingsRowLabel(
                    title: "快速记账模板",
                    systemImage: "square.stack.3d.up.fill",
                    tint: .indigo,
                    subtitle: "保存常用金额、分类与备注",
                    value: store.activeTemplates.isEmpty ? nil : "\(store.activeTemplates.count) 个"
                )
            }
            .accessibilityIdentifier("settings.templates")

            NavigationLink {
                RecurringRulesView()
            } label: {
                SettingsRowLabel(
                    title: "周期记账",
                    systemImage: "arrow.triangle.2.circlepath",
                    tint: .blue,
                    subtitle: "定期账单、自动生成或仅提醒",
                    value: store.activeRecurringRules.isEmpty ? nil : "\(store.activeRecurringRules.count) 条"
                )
            }
            .accessibilityIdentifier("settings.recurring")

            NavigationLink {
                SharedExpensesView()
            } label: {
                SettingsRowLabel(
                    title: "个人分账",
                    systemImage: "person.2.fill",
                    tint: .purple,
                    subtitle: "应收应付未结与结算"
                )
            }
            .accessibilityIdentifier("settings.sharedExpenses")

            NavigationLink {
                BudgetListView()
            } label: {
                SettingsRowLabel(
                    title: "预算",
                    systemImage: "chart.bar.fill",
                    tint: .green,
                    subtitle: "月度、分类预算与结转"
                )
            }
            .accessibilityIdentifier("settings.budgets")

            NavigationLink {
                SavingsGoalListView()
            } label: {
                SettingsRowLabel(
                    title: "储蓄目标",
                    systemImage: "target",
                    tint: .mint,
                    subtitle: "资金 earmark 分配与进度"
                )
            }
            .accessibilityIdentifier("settings.savings")
        } header: {
            Text("高级记账")
        } footer: {
            Text("模板仅预填草稿，使用时仍需确认保存；周期记账不会在后台保证精确时刻运行；储蓄目标只是资金标注，不改变账户真实余额。")
        }
    }

    // MARK: - 偏好与安全

    private var preferencesSection: some View {
        Section {
            NavigationLink {
                GeneralSettingsView()
            } label: {
                SettingsRowLabel(
                    title: "通用设置",
                    systemImage: "gearshape.fill",
                    tint: .gray,
                    subtitle: "默认币种、报表时区、每周起始日",
                    value: store.settings.defaultCurrencyCode
                )
            }
            .accessibilityIdentifier("settings.general")

            NavigationLink {
                NotificationSettingsView()
            } label: {
                SettingsRowLabel(
                    title: "通知提醒",
                    systemImage: "bell.badge.fill",
                    tint: .red,
                    subtitle: "周期账单、预算提醒与每日提醒",
                    value: notificationAuthorizationShortText
                )
            }
            .accessibilityIdentifier("settings.notifications")

            NavigationLink {
                SyncStatusView()
            } label: {
                SettingsRowLabel(
                    title: "iCloud 同步",
                    systemImage: "icloud.fill",
                    tint: .blue,
                    subtitle: syncMonitor.statusHeadline,
                    value: syncMonitor.isSyncing ? "同步中…" : iCloudValue
                )
            }
            .accessibilityIdentifier("settings.sync")

            NavigationLink {
                SecuritySettingsView()
            } label: {
                SettingsRowLabel(
                    title: "安全与锁",
                    systemImage: "lock.shield.fill",
                    tint: .indigo,
                    subtitle: "应用锁、生物识别与金额隐私",
                    value: accountLockValue
                )
            }
            .accessibilityIdentifier("settings.security")
        } header: {
            Text("偏好与安全")
        } footer: {
            Text("iCloud 同步与本地记账相互独立：未登录 iCloud、无网络或拒绝权限时仍可正常记账。状态页只展示系统真实事件，不提供虚假的同步开关。")
        }
    }

    private var notificationAuthorizationShortText: String {
        switch notificationCoordinator.authorizationStatus {
        case .authorized: return "已授权"
        case .provisional, .ephemeral: return "临时授权"
        case .denied: return "系统已关闭"
        case .notDetermined: return "未请求"
        @unknown default: return "未知"
        }
    }

    // MARK: - 数据

    private var dataSection: some View {
        Section {
            NavigationLink {
                BackupCenterView()
            } label: {
                SettingsRowLabel(
                    title: "备份与恢复",
                    systemImage: "externaldrive.fill.badge.checkmark",
                    tint: .green,
                    subtitle: "本地自动备份、JSON 完整备份与恢复"
                )
            }
            .accessibilityIdentifier("settings.backup")

            NavigationLink {
                ImportView()
            } label: {
                SettingsRowLabel(
                    title: "导入 CSV",
                    systemImage: "square.and.arrow.down.fill",
                    tint: .blue,
                    subtitle: "Ledger CSV 无损往返，或映射通用 CSV"
                )
            }
            .accessibilityIdentifier("settings.import")

            NavigationLink {
                ExportView()
            } label: {
                SettingsRowLabel(
                    title: "导出数据",
                    systemImage: "square.and.arrow.up.fill",
                    tint: .orange,
                    subtitle: "CSV、Excel、PDF 报表（不含完整备份）"
                )
            }
            .accessibilityIdentifier("settings.export")

            NavigationLink {
                DeleteAllDataView()
            } label: {
                SettingsRowLabel(
                    title: "删除全部数据",
                    systemImage: "trash.fill",
                    tint: .red,
                    subtitle: "清空本地账本、备份与缓存",
                    destructive: true
                )
            }
            .accessibilityIdentifier("settings.deleteAll")
        } header: {
            Text("数据")
        } footer: {
            Text("导出报表与完整 JSON 备份是两件事：完整备份/恢复请使用“备份与恢复”。删除全部数据不可撤销，且不会自动删除你已保存到 Files、iCloud Drive 或其他设备的外部副本。")
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section {
            NavigationLink {
                AboutView()
            } label: {
                SettingsRowLabel(
                    title: "关于 Ledger",
                    systemImage: "info.circle.fill",
                    tint: .gray,
                    subtitle: "本地优先、隐私边界与版本信息",
                    value: SettingsInfo.appVersionShort
                )
            }
            .accessibilityIdentifier("settings.about")

            HStack {
                Label("应用版本", systemImage: "number")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(SettingsInfo.appVersionText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(SettingsInfo.appVersionText)
            }
            .accessibilityIdentifier("settings.version")
        } header: {
            Text("关于")
        } footer: {
            Text("Ledger 账本 · 本地优先的个人记账工具。无第三方追踪，不要求注册账号。")
        }
    }
}
