import SwiftUI
import LedgerCore

/// 关于页：应用定位、数据边界、计算口径与版本信息。
/// 只陈述真实实现与限制，不夸大同步、安全或加密能力。
struct AboutView: View {
    private var appName: String { "Ledger 账本" }
    private var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "未提供"
    }

    var body: some View {
        List {
            identitySection
            dataPrivacySection
            calculationSection
            dataCapabilitySection
            limitsSection
            versionSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于 Ledger")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Identity

    private var identitySection: some View {
        Section {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.accentColor.gradient)
                        .frame(width: 76, height: 76)
                    Image(systemName: "wallet.pass.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityHidden(true)

                VStack(spacing: 4) {
                    Text(appName)
                        .font(.title2.weight(.bold))
                    Text("本地优先的个人记账工具")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(SettingsInfo.appVersionText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(appName)，本地优先的个人记账工具，\(SettingsInfo.appVersionText)")
            .accessibilityIdentifier("about.header")
        }
        .listRowBackground(Color.clear)
    }

    // MARK: - Data & privacy

    private var dataPrivacySection: some View {
        Section {
            aboutRow(
                icon: "iphone",
                title: "本地优先，数据保存在本机",
                text: "账本事实保存在本机 SwiftData 数据库，保存后立即可查。启用 iCloud 时，通过系统 CloudKit 私有库在后台异步上传与拉取；未登录 iCloud、无网络或权限受限时仍可正常记账。"
            )
            aboutRow(
                icon: "hand.raised.fill",
                title: "无第三方追踪",
                text: "不包含广告、分析或第三方遥测 SDK，不要求注册或登录。不读取通讯录、位置或照片；仅在需要时按需请求通知权限，在你主动启用应用锁时使用面容/触控 ID，以及在你选择文件时访问 Files。"
            )
            aboutRow(
                icon: "exclamationmark.shield.fill",
                title: "不是端到端加密",
                text: "iCloud 私有库由你的 Apple 账户与系统保护，但本 App 不宣称账本数据端到端加密。应用锁与金额遮罩是本地访问保护，不能抵御拥有设备解锁权限或备份文件访问权的人；应用密码以 PBKDF2 派生后仅存本机 Keychain，不包含在备份中。"
            )
            aboutRow(
                icon: "doc.text.fill",
                title: "导出与备份文件需要你自行保护",
                text: "导出的 CSV、Excel、PDF 与 JSON 完整备份是未加密的可读文件，包含财务数据（JSON 备份含全部记录与设置，但不含密码、生物识别资料或 Keychain 内容）。分享或保存到 Files、iCloud Drive 或其他位置后，请自行妥善保管与删除。"
            )
        } header: {
            Text("数据与隐私")
        }
    }

    // MARK: - Calculation

    private var calculationSection: some View {
        Section {
            aboutRow(
                icon: "number.circle.fill",
                title: "精确金额与多币种隔离",
                text: "所有金额以 Int64 最小货币单位保存与计算，不参与账务的浮点运算；解析拒绝非法字符、超精度与溢出，不静默四舍五入。不同币种始终独立展示与汇总，不折算、不混币种合计。"
            )
            aboutRow(
                icon: "calendar",
                title: "统一的报表时区与口径",
                text: "账单分日、周/月/年报表、预算周期与统计都使用同一 Gregorian 日历与报表时区（默认设备时区，可在通用设置修改并二次确认）。余额、统计、预算、Widget 与导出都读取同一份有效投影，不维护会漂移的独立余额缓存。"
            )
            aboutRow(
                icon: "checkmark.seal.fill",
                title: "通知与系统集成的边界",
                text: "通知、Widget 与 Spotlight 默认最小披露，不展示金额、商家、备注或账户名（Widget 敏感金额需你显式开启，且仍遵守金额遮罩与锁定）。后台刷新、通知送达与 iCloud 同步时机由系统调度，不保证精确时刻；通知不是记账证明，是否入账以账本事实为准。"
            )
        } header: {
            Text("计算口径")
        }
    }

    // MARK: - Data capability

    private var dataCapabilitySection: some View {
        Section {
            aboutRow(
                icon: "tablecells.fill",
                title: "导出报表",
                text: "支持 Ledger CSV（UTF-8 BOM、RFC 4180，复杂交易单行无损 payload）、真正的 Excel .xlsx 四表工作簿（账单明细、账户资金变动、分币种收支汇总、分类汇总）与原生分页中文 PDF 报表（可选明细与图表）。空结果也可导出表头/空汇总。"
            )
            aboutRow(
                icon: "square.and.arrow.down.fill",
                title: "导入 CSV",
                text: "Ledger 自家 CSV 可无损往返；通用第三方 CSV 必须显式映射日期、账户、币种、金额与正负方向，不猜测账户、币种或方向。冲突与相似记录需你逐项决定跳过、保留现有或导入为新交易；错误清单可导出修正，非法行不混入账本。"
            )
            aboutRow(
                icon: "externaldrive.fill.badge.checkmark",
                title: "JSON 完整备份与恢复",
                text: "备份封套包含完整业务记录、稳定 ID、关系、规则与删除标记，并以 SHA-256 校验完整性；未知前向版本与损坏文件会被拒绝且不修改原账本。恢复前校验并预览双方记录数、自动写恢复前备份、二次确认后整批替换；iCloud 开启时使用新的 dataset generation 隔离旧代记录，旧数据不会复活。"
            )
            aboutRow(
                icon: "clock.arrow.circlepath",
                title: "自动备份与全量删除",
                text: "自动备份默认开启，按报表时区自然日在前台/系统可用机会生成，默认保留最近 7 份日备份（可在备份与恢复中调整）；手工与恢复前备份不参与自动清理。删除全部数据需二次确认并输入确认短语，会清空本地账本、应用管理的备份与缓存，并以新空代隔离旧数据；云端删除由 CloudKit 异步传播，未确认前不会宣称所有设备已清除，外部导出副本需你自行删除。"
            )
        } header: {
            Text("数据能力")
        }
    }

    // MARK: - Limits

    private var limitsSection: some View {
        Section {
            Text("iCloud 多设备同步、后台补算与通知送达、Widget 刷新、面容/触控 ID 与快捷指令均依赖真实设备、Apple 账户、签名与系统权限，效果受系统调度影响，无法由本 App 单方面保证。请在真机上按实际需要验证；重要数据请定期保留 JSON 完整备份。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("需要了解的边界")
        }
    }

    // MARK: - Version

    private var versionSection: some View {
        Section {
            versionRow(title: "应用版本", value: SettingsInfo.appVersionShort, identifier: "about.version")
            versionRow(title: "构建号", value: SettingsInfo.appBuild, identifier: "about.build")
            versionRow(title: "Bundle ID", value: bundleIdentifier, identifier: "about.bundleID")
            HStack {
                Text("运行时")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Text("原生 SwiftUI · 无第三方运行时依赖")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("版本信息")
        } footer: {
            Text("Ledger 账本 · 本地优先。此页只展示实际构建信息，不代表任何未经验证的同步、后台或真机能力已通过。")
        }
    }

    private func versionRow(title: String, value: String, identifier: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(value)")
        .accessibilityIdentifier(identifier)
    }

    private func aboutRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
