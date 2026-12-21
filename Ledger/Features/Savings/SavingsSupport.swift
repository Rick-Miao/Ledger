import SwiftUI
import Foundation
import LedgerCore

// MARK: - 图标与颜色选项

enum SavingsIconCatalog {
    static let options: [(symbol: String, title: String)] = [
        ("target", "目标"),
        ("airplane", "旅行"),
        ("house.fill", "住房"),
        ("car.fill", "汽车"),
        ("graduationcap.fill", "教育"),
        ("gift.fill", "礼物"),
        ("heart.fill", "健康"),
        ("medal.fill", "成就"),
        ("laptopcomputer", "数码"),
        ("camera.fill", "摄影"),
        ("bicycle", "运动"),
        ("banknote.fill", "储蓄"),
        ("umbrella.fill", "应急"),
        ("pawprint.fill", "宠物"),
        ("film.fill", "娱乐"),
        ("book.fill", "学习")
    ]
}

enum SavingsPalette {
    static let options: [(hex: String, name: String)] = [
        ("#34C759", "绿色"),
        ("#007AFF", "蓝色"),
        ("#5856D6", "靛蓝"),
        ("#AF52DE", "紫色"),
        ("#FF9500", "橙色"),
        ("#FF3B30", "红色"),
        ("#FF2D55", "粉色"),
        ("#00C7BE", "青色"),
        ("#A2845E", "棕色"),
        ("#8E8E93", "灰色")
    ]

    static func name(for hex: String) -> String {
        options.first(where: { $0.hex.lowercased() == hex.lowercased() })?.name ?? hex
    }
}

// MARK: - 状态展示

enum SavingsDisplay {
    static func statusTint(_ status: SavingsGoalStatus) -> Color {
        switch status {
        case .active: return .accentColor
        case .completed: return .green
        case .archived: return .secondary
        case .cancelled: return .orange
        }
    }

    static func statusIcon(_ status: SavingsGoalStatus) -> String {
        switch status {
        case .active: return "circle.fill"
        case .completed: return "checkmark.seal.fill"
        case .archived: return "archivebox.fill"
        case .cancelled: return "xmark.circle.fill"
        }
    }

    static func accountName(_ accountID: UUID, accounts: [Account]) -> String {
        accounts.first(where: { $0.id == accountID })?.name ?? "未知账户"
    }
}

// MARK: - 目标进度摘要（列表 / 详情共用）

/// 进度 = 净已分配 / 目标金额；允许达到并超过目标并如实展示。
/// 进度条只做视觉裁剪（超过目标裁剪至 100%），明确标注“已达成 / 超目标 / 资金不足 / 负净分配”。
/// 遮罩时进度条不填充、百分比与金额都不显示数值。
struct SavingsGoalProgressSummary: View {
    @Environment(AppServices.self) private var services

    let view: SavingsGoalView

    var body: some View {
        let currency = view.goal.currencyCode
        let clamped = NSDecimalNumber(decimal: view.clampedProgressRatio).doubleValue
        let tint: Color = view.isNegativeNetAllocated ? .orange : (view.isOverTarget ? .purple : (view.isReached ? .green : .accentColor))

        VStack(alignment: .leading, spacing: 8) {
            InsightsProgressBar(
                clampedRatio: clamped,
                tint: tint,
                accessibilityLabel: "\(view.goal.name) 储蓄进度"
            )

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("净已分配")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(
                    minor: view.netAllocatedMinor,
                    currencyCode: currency,
                    signed: true,
                    font: .subheadline.weight(.semibold),
                    color: view.isNegativeNetAllocated ? .orange : .primary
                )
                Text("/ 目标")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(minor: view.targetMinor, currencyCode: currency, font: .subheadline.weight(.medium))
                Spacer(minLength: 4)
                InsightsPercentText(
                    percent: StatisticsMath.percentPoints(view.progressRatio),
                    font: .footnote.weight(.semibold),
                    color: .secondary
                )
            }

            HStack(spacing: 6) {
                if view.isOverTarget {
                    InsightsBadge(text: "超目标达成", systemImage: "checkmark.seal.fill", tint: .purple)
                } else if view.isReached {
                    InsightsBadge(text: "已达成目标", systemImage: "checkmark.seal.fill", tint: .green)
                }
                if view.isNegativeNetAllocated {
                    InsightsBadge(text: "净分配为负", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
                if view.hasFundingShortfall {
                    InsightsBadge(text: "资金不足", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                if view.isOverTarget {
                    HStack(spacing: 4) {
                        Text("超出目标")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.excessMinor, currencyCode: currency, font: .footnote.weight(.semibold), color: .purple)
                    }
                } else {
                    HStack(spacing: 4) {
                        Text("还差")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.remainingMinor, currencyCode: currency, font: .footnote.weight(.semibold), color: view.isReached ? .green : .primary)
                    }
                }
                Spacer(minLength: 4)
                if view.goal.status == .active {
                    HStack(spacing: 4) {
                        Text("可继续分配")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.allocatableMinor, currencyCode: currency, font: .caption.weight(.medium), color: .secondary)
                    }
                }
            }

            if view.isNegativeNetAllocated {
                Text("净已分配为负（释放多于分配）；按实际负值如实展示，进度条视觉裁剪为 0，不表示已达成。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 分配 / 释放模式

enum SavingsAllocationMode: String, Identifiable {
    case allocate
    case release

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allocate: return "分配资金"
        case .release: return "释放资金"
        }
    }

    var confirmTitle: String {
        switch self {
        case .allocate: return "确认分配"
        case .release: return "确认释放"
        }
    }

    var explainer: String {
        switch self {
        case .allocate:
            return "分配只是预算式资金标记（earmark）：把同币种资产账户的可分配额度标记为已为目标保留。不会转账、不改变账户真实余额，也不产生收入或支出。"
        case .release:
            return "释放会生成一条负额分配记录，减少目标的净已分配与账户已保留金额。不会改变账户真实余额，也不产生收入或支出。"
        }
    }
}
