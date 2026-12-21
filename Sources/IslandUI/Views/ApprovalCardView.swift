import IslandCore
import SwiftUI

struct ApprovalCardView: View {
    let store: IslandStore
    let request: ApprovalRequest
    let callbacks: IslandActionCallbacks

    init(
        store: IslandStore,
        request: ApprovalRequest,
        callbacks: IslandActionCallbacks = IslandActionCallbacks()
    ) {
        self.store = store
        self.request = request
        self.callbacks = callbacks
    }

    var body: some View {
        let riskStyle = IslandPalette.riskStyle(for: request.riskLevel)
        let shortSession = IslandPalette.shortSessionLabel(from: request.conversationID)

        VStack(alignment: .leading, spacing: 9) {
            headerRow(shortSession: shortSession, riskStyle: riskStyle)
            commandPreviewBox
            actionButtons
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onHover { hovering in
            store.setApprovalCardHovered(hovering)
        }
        .onDisappear {
            if case .approval(let active) = store.presentationMode, active.id != request.id {
                return
            }
            store.setApprovalCardHovered(false)
        }
    }

    private func headerRow(
        shortSession: String,
        riskStyle: (foreground: Color, background: Color, border: Color)
    ) -> some View {
        let queueCount = store.pendingApprovalCount
        let currentPosition = (store.currentApprovalIndex ?? 0) + 1

        return HStack(spacing: 8) {
            CompanyLogoBadgeView(
                size: 28,
                company: request.company,
                amberAlert: true
            )

            VStack(alignment: .leading, spacing: 2) {
                Text("\(request.agentName) 审批请求")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandPalette.textPrimary)
                    .lineLimit(1)

                Text("会话 \(shortSession) · 工具 \(request.toolName)")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(IslandPalette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                if queueCount > 1 {
                    queueNavigationCapsule(currentPosition: currentPosition, queueCount: queueCount)
                }

                Text(request.riskLevel.localizedBadge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(riskStyle.foreground)
                    .lineLimit(1)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule()
                            .fill(riskStyle.background)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(riskStyle.border, lineWidth: 0.7)
                    )

                Button {
                    store.deferCurrentApproval(markAway: false)
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 8, weight: .bold))
                        Text("稍后")
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(IslandPalette.textSecondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                }
                .buttonStyle(IslandPillButtonStyle(borderColor: IslandPalette.cardBorder.opacity(0.55)))
                .help("暂存到刘海稍后处理")
                .accessibilityLabel("稍后处理")
            }
            .layoutPriority(1)
        }
    }

    private func queueNavigationCapsule(currentPosition: Int, queueCount: Int) -> some View {
        HStack(spacing: 1) {
            Button {
                _ = store.selectPreviousApproval()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(IslandPalette.amber)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("上一条审批")
            .accessibilityLabel("上一条审批")

            Button {
                store.openApprovalQueueOverview()
            } label: {
                Text("\(currentPosition)/\(queueCount)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(IslandPalette.amber)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .frame(height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("展开未处理审批队列")
            .accessibilityLabel("查看全部 \(queueCount) 条审批")

            Button {
                _ = store.selectNextApproval()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(IslandPalette.amber)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("下一条审批")
            .accessibilityLabel("下一条审批")
        }
        .padding(.horizontal, 2)
        .background(
            Capsule()
                .fill(IslandPalette.amber.opacity(0.14))
        )
        .overlay(
            Capsule()
                .strokeBorder(IslandPalette.amber.opacity(0.38), lineWidth: 0.65)
        )
    }

    private var commandPreviewBox: some View {
        let formattedPreview = ApprovalRiskClassifier.isCommandTool(request.toolName)
            ? "$ \(request.commandPreview)"
            : request.commandPreview

        return VStack(alignment: .leading, spacing: 6) {
            ScrollView([.horizontal, .vertical]) {
                Text(formattedPreview)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.945, green: 0.953, blue: 0.976))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 36)

            Rectangle()
                .fill(IslandPalette.cardBorder.opacity(0.28))
                .frame(height: 0.6)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = request.remainingSeconds(at: context.date)
                let isUrgent = remaining <= 15

                HStack(spacing: 6) {
                    if let dir = request.workingDirectory, !dir.isEmpty {
                        Text("目录: \(dir)")
                            .font(.system(size: 9.5, weight: .regular))
                            .foregroundStyle(IslandPalette.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("剩余 \(IslandPalette.formatRemainingCountdown(remaining))")
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .foregroundStyle(isUrgent ? IslandPalette.coralRed : IslandPalette.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(isUrgent ? IslandPalette.softRed.opacity(0.16) : IslandPalette.panelBottom.opacity(0.65))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isUrgent ? IslandPalette.softRed.opacity(0.42) : IslandPalette.cardBorder.opacity(0.40),
                                lineWidth: 0.6
                            )
                    )

                    Button {
                        callbacks.onFocusApproval(request)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "terminal")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("聚焦终端")
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(IslandPalette.skyAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                    }
                    .buttonStyle(IslandPillButtonStyle(borderColor: IslandPalette.cobaltPillBorder.opacity(0.55)))
                    .help("聚焦到发起该审批的终端")
                }
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            OceanCardSurface(cornerRadius: 12, showBottomGlow: true)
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
                    .lineLimit(1)
                    .frame(width: 96, height: 35)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.245, green: 0.085, blue: 0.130),
                                        Color(red: 0.155, green: 0.055, blue: 0.095)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(IslandPalette.softRed.opacity(0.45), lineWidth: 0.8)
                    )
            }
            .buttonStyle(IslandPressButtonStyle(cornerRadius: 12))

            Button {
                _ = store.resolveCurrentApproval(decision: .allowOnce)
            } label: {
                Text("仅本次允许")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 35)
            }
            .buttonStyle(IslandPrimaryGlowButtonStyle(cornerRadius: 12))

            Button {
                _ = store.resolveCurrentApproval(decision: .allowSimilar)
            } label: {
                Text("同类放行")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IslandPalette.skyAccent)
                    .lineLimit(1)
                    .frame(width: 112, height: 35)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(IslandPalette.secondaryCobaltGradient)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(IslandPalette.cobaltPillBorder.opacity(0.60), lineWidth: 0.8)
                    )
            }
            .buttonStyle(IslandPressButtonStyle(cornerRadius: 12))
        }
    }
}
