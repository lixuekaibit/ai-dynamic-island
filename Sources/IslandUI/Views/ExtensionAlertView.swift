import IslandCore
import SwiftUI

struct ExtensionAlertView: View {
    let store: IslandStore
    let notice: ExtensionNotice
    let callbacks: IslandActionCallbacks

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                CompanyLogoBadgeView(
                    size: 28,
                    company: notice.company,
                    amberAlert: notice.priority == .urgent
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(notice.badgeText ?? notice.source)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(badgeForeground)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(badgeBackground))

                        if notice.priority == .urgent || notice.priority == .high {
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
                        .foregroundStyle(Color.white.opacity(0.96))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }

            Text(notice.body)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.72))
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
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [IslandPalette.systemBlue, IslandPalette.systemBlueDeep],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                            )
                    }
                    .buttonStyle(IslandPressButtonStyle(cornerRadius: 10))
                }

                Button {
                    callbacks.onDismissNotice(notice.id)
                    store.dismissExtensionNotice(id: notice.id)
                } label: {
                    Text("知道了")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.90))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )
                }
                .buttonStyle(IslandPressButtonStyle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var badgeForeground: Color {
        switch notice.priority {
        case .urgent:
            return IslandPalette.amber
        case .high:
            return IslandPalette.geminiBlue
        case .normal:
            return Color.white.opacity(0.80)
        }
    }

    private var badgeBackground: Color {
        switch notice.priority {
        case .urgent:
            return IslandPalette.amber.opacity(0.16)
        case .high:
            return IslandPalette.geminiBlue.opacity(0.18)
        case .normal:
            return Color.white.opacity(0.11)
        }
    }
}
