import IslandCore
import SwiftUI

struct AlertPeekIslandView: View {
    let request: ApprovalRequest
    var queueCount: Int = 1
    let onOpenApproval: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            CompanyLogoBadgeView(
                size: 20,
                company: request.company,
                amberAlert: true
            )

            Spacer(minLength: 2)

            Text("\(request.agentName) 等待审批 · \(request.toolName)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(IslandPalette.amber)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 2)

            if queueCount > 1 {
                Text("1/\(queueCount)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(IslandPalette.amber)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(IslandPalette.amber.opacity(0.16))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(IslandPalette.amber.opacity(0.45), lineWidth: 0.65)
                    )
                    .fixedSize()
            } else {
                // Balances the leading badge so the warning title stays optically centered.
                Color.clear
                    .frame(width: 20, height: 20)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(isHovered ? 1.012 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onOpenApproval()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityText: String {
        if queueCount > 1 {
            return "\(request.agentName) 等待审批，工具 \(request.toolName)，共 \(queueCount) 项"
        }
        return "\(request.agentName) 等待审批，工具 \(request.toolName)"
    }
}
