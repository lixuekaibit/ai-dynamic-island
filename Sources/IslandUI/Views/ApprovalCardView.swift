import IslandCore
import SwiftUI

struct ApprovalCardView: View {
    let store: IslandStore
    let request: ApprovalRequest

    var body: some View {
        let riskStyle = IslandPalette.riskStyle(for: request.riskLevel)
        let shortSession = IslandPalette.shortSessionLabel(from: request.conversationID)

        VStack(alignment: .leading, spacing: 12) {
            headerRow(shortSession: shortSession, riskStyle: riskStyle)
            commandPreviewBox
            actionButtons
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func headerRow(
        shortSession: String,
        riskStyle: (foreground: Color, background: Color, border: Color)
    ) -> some View {
        HStack(spacing: 10) {
            CompanyLogoBadgeView(
                size: 30,
                company: request.company,
                amberAlert: true
            )

            VStack(alignment: .leading, spacing: 2) {
                Text("\(request.agentName) 审批请求")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.96))
                    .lineLimit(1)

                Text("会话 \(shortSession) · 工具 \(request.toolName)")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                if store.pendingApprovalCount > 1 {
                    Text("+\(store.pendingApprovalCount - 1)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(IslandPalette.amber)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(IslandPalette.amber.opacity(0.16))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(IslandPalette.amber.opacity(0.35), lineWidth: 0.65)
                        )
                }

                Text(request.riskLevel.localizedBadge)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(riskStyle.foreground)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(riskStyle.background)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(riskStyle.border, lineWidth: 0.7)
                    )
            }
        }
    }

    private var commandPreviewBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            ScrollView([.horizontal, .vertical]) {
                Text("$ \(request.commandPreview)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.945, green: 0.953, blue: 0.976))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 38)

            if let dir = request.workingDirectory, !dir.isEmpty {
                Text("目录: \(dir)")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.24))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
        )
    }

    private var actionButtons: some View {
        HStack(spacing: 10) {
            Button {
                _ = store.resolveCurrentApproval(
                    decision: .deny,
                    reason: "用户在灵动岛拒绝了该操作"
                )
            } label: {
                Text("拒绝")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IslandPalette.coralRed)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(red: 0.250, green: 0.080, blue: 0.075).opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(IslandPalette.softRed.opacity(0.32), lineWidth: 0.75)
                    )
            }
            .buttonStyle(IslandPressButtonStyle(cornerRadius: 12))

            Button {
                _ = store.resolveCurrentApproval(decision: .allowOnce)
            } label: {
                Text("仅本次允许")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [IslandPalette.systemBlue, IslandPalette.systemBlueDeep],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                    )
            }
            .buttonStyle(IslandPressButtonStyle(cornerRadius: 12))
            .layoutPriority(1)

            Button {
                _ = store.resolveCurrentApproval(decision: .allowSimilar)
            } label: {
                Text("同类放行")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.11))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
            }
            .buttonStyle(IslandPressButtonStyle(cornerRadius: 12))
        }
    }
}
