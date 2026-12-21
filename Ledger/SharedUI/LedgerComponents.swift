import SwiftUI
import UIKit
import LedgerCore

// MARK: - 卡片

/// 原生圆角卡片：使用系统 grouped 背景色，自动适配深浅色与 Dynamic Type。
struct LedgerCard<Content: View>: View {
    var padding: CGFloat = 16
    private let content: Content

    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
    }
}

// MARK: - 图标与徽标

struct LedgerIconBadge: View {
    let systemName: String
    let colorHex: String
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(Color(ledgerHex: colorHex))
            .frame(width: size, height: size)
            .background(Color(ledgerHex: colorHex).opacity(0.16), in: Circle())
            .accessibilityHidden(true)
    }
}

struct LedgerBadge: View {
    let text: String
    var tint: Color = .secondary

    init(_ text: String, tint: Color = .secondary) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule(style: .continuous))
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 进度条（隐私感知）

/// 展示用进度条。金额被隐藏时只保留灰色轨道，不暴露比例；VoiceOver 信息由旁侧金额文本承担。
struct LedgerProgressBar: View {
    let fraction: Double
    var tint: Color = .accentColor
    var overage: Bool = false

    @Environment(AppServices.self) private var services

    private var clamped: Double {
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.1))
                if !services.isAmountHidden {
                    Capsule(style: .continuous)
                        .fill(overage ? Color.red : tint)
                        .frame(width: max(0, geometry.size.width * clamped))
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

// MARK: - 空态

struct LedgerEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var actionSystemImage: String = "plus"
    var actionIdentifier: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 42, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let actionTitle, let action {
                if let actionIdentifier {
                    Button(action: action) {
                        Label(actionTitle, systemImage: actionSystemImage)
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier(actionIdentifier)
                } else {
                    Button(action: action) {
                        Label(actionTitle, systemImage: actionSystemImage)
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 错误横幅

/// 页面内错误提示；错误永远不替代表单，调用方需保留输入。按钮使用固定 accessibilityIdentifier。
struct LedgerErrorBanner: View {
    let message: String
    var onRetry: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("错误：\(message)")

                if onRetry != nil || onDismiss != nil {
                    HStack(spacing: 16) {
                        if let onRetry {
                            Button("重试", action: onRetry)
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("errorBanner.retry")
                        }
                        if let onDismiss {
                            Button("关闭", action: onDismiss)
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("errorBanner.dismiss")
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 分区标题

struct LedgerSectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var actionIdentifier: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let actionTitle, let action {
                if let actionIdentifier {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier(actionIdentifier)
                } else {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
    }
}

// MARK: - 加载与隐私占位

struct LedgerLoadingView: View {
    var text: String = "正在加载…"

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
        .accessibilityElement(children: .combine)
    }
}

/// 隐私遮罩占位：用于图表等“隐藏时完全不渲染数值/坐标轴”的区域。
struct LedgerPrivacyPlaceholder: View {
    var message: String = "金额已隐藏"
    var detail: String? = nil
    var systemImage: String = "eye.slash.fill"
    var actionTitle: String? = nil
    var actionIdentifier: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                if let actionIdentifier {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier(actionIdentifier)
                } else {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 26)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }
}
