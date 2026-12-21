import IslandCore
import SwiftUI

struct ExtensionAlertView: View {
    let store: IslandStore
    let notice: ExtensionNotice
    let callbacks: IslandActionCallbacks

    var body: some View {
        let badgeStyle = IslandPalette.noticeBadgeStyle(for: notice.style, priority: notice.priority)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                CompanyLogoBadgeView(
                    size: 28,
                    company: notice.company,
                    amberAlert: isAmberAlert
                )
                .overlay(alignment: .bottomTrailing) {
                    if let overlay = statusBadgeOverlay {
                        ZStack {
                            Circle()
                                .fill(Color(red: 0.06, green: 0.07, blue: 0.11))
                                .frame(width: 13.5, height: 13.5)
                            Image(systemName: overlay.symbol)
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(overlay.color)
                        }
                        .offset(x: 3, y: 3)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(notice.badgeText ?? notice.source)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(badgeStyle.foreground)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(badgeStyle.background))
                            .overlay(Capsule().strokeBorder(badgeStyle.border, lineWidth: 0.65))

                        if notice.style == .info && (notice.priority == .urgent || notice.priority == .high) {
                            Text(notice.priority == .urgent ? "紧急" : "重要")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(
                                    notice.priority == .urgent
                                        ? IslandPalette.amber
                                        : IslandPalette.geminiBlue
                                )
                        }
                    }

                        Text(notice.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(IslandPalette.textPrimary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }

                Text(notice.body)
                    .font(.system(size: 11.5))
                    .foregroundStyle(IslandPalette.textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Spacer()

                if let actionLabel = notice.actionLabel, !actionLabel.isEmpty {
                    Button {
                        callbacks.onExtensionAction(notice)
                        store.dismissExtensionNotice(id: notice.id)
                    } label: {
                        Text(actionLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(IslandPalette.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                    }
                    .buttonStyle(IslandPrimaryGlowButtonStyle(cornerRadius: 10))
                }

                Button {
                    callbacks.onDismissNotice(notice.id)
                    store.dismissExtensionNotice(id: notice.id)
                } label: {
                    Text("知道了")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.skyAccent)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                }
                .buttonStyle(IslandPillButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onHover { hovering in
            store.setExtensionAlertHovered(hovering)
        }
        .onDisappear {
            store.setExtensionAlertHovered(false)
        }
    }

    private var isAmberAlert: Bool {
        notice.style == .warning || (notice.style == .info && notice.priority == .urgent)
    }

    private var statusBadgeOverlay: (symbol: String, color: Color)? {
        switch notice.style {
        case .completion:
            return (symbol: "checkmark.circle.fill", color: IslandPalette.skyAccent)
        case .error:
            return (symbol: "exclamationmark.circle.fill", color: IslandPalette.coralRed)
        case .warning, .info:
            return nil
        }
    }
}
