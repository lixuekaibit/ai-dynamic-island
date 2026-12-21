import IslandCore
import SwiftUI

struct ConfirmationBannerView: View {
    let banner: ConfirmationBanner
    @State private var appeared = false

    var body: some View {
        let tint = banner.isApproved ? IslandPalette.skyAccent : IslandPalette.softRed

        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.18))
                    .frame(width: 44, height: 44)
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [tint.opacity(0.85), IslandPalette.primaryBtnMid.opacity(0.55)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.5
                    )
                    .frame(width: 44, height: 44)
                    .shadow(color: tint.opacity(0.42), radius: 7)
                Image(systemName: banner.isApproved ? "checkmark" : "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(IslandPalette.textPrimary)
            }
            .scaleEffect(appeared ? 1.0 : 0.72)

            VStack(spacing: 3) {
                Text(banner.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(IslandPalette.textPrimary)

                Text(banner.subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(IslandPalette.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.68)) {
                appeared = true
            }
        }
    }
}
