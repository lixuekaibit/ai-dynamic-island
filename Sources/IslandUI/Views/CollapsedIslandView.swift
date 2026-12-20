import IslandCore
import SwiftUI

struct CollapsedIslandView: View {
    let store: IslandStore
    @State private var isHovered = false

    var body: some View {
        let companies = Array(store.collapsedRunningCompanies.prefix(4))
        let runningCount = store.visibleRunningAgents.count

        Group {
            if companies.isEmpty {
                idleContent
            } else {
                activeContent(companies: companies, runningCount: runningCount)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(isHovered ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            store.toggleExpanded()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(companies.isEmpty ? "AI Dynamic Island 待机" : "AI Dynamic Island \(runningCount) 个活跃任务")
        .accessibilityAddTraits(.isButton)
    }

    private var idleContent: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.white.opacity(0.50))
                .frame(width: 5, height: 5)
            Text("待机")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.78))
        }
        .padding(.horizontal, 14)
    }

    private func activeContent(companies: [AICompany], runningCount: Int) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(Array(companies.enumerated()), id: \.element.key) { index, company in
                    CompanyLogoBadgeView(
                        size: 20,
                        company: company,
                        showActiveRing: index == 0 && company == .google
                    )
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Circle()
                    .fill(IslandPalette.emeraldDot)
                    .frame(width: 5.5, height: 5.5)
                Text("\(runningCount) 活跃")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .monospacedDigit()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.16))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65)
            )
        }
        .padding(.horizontal, 12)
    }
}
