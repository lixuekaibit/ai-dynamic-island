import IslandCore
import SwiftUI

struct ConfirmationBannerView: View {
    let banner: ConfirmationBanner
    @State private var appeared = false

    var body: some View {
        let tint = banner.isApproved ? IslandPalette.emerald : IslandPalette.softRed

        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.18))
                    .frame(width: 44, height: 44)
                Circle()
                    .strokeBorder(tint.opacity(0.50), lineWidth: 1.0)
                    .frame(width: 44, height: 44)
                Image(systemName: banner.isApproved ? "checkmark" : "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(tint)
            }
            .scaleEffect(appeared ? 1.0 : 0.72)

            VStack(spacing: 3) {
                Text(banner.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.96))

                Text(banner.subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.60))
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
