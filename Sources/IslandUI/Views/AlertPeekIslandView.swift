import IslandCore
import SwiftUI

struct AlertPeekIslandView: View {
    let request: ApprovalRequest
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

            // Balances the leading badge so the warning title stays optically centered.
            Color.clear
                .frame(width: 20, height: 20)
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
        .accessibilityLabel("\(request.agentName) 等待审批，工具 \(request.toolName)")
        .accessibilityAddTraits(.isButton)
    }
}
