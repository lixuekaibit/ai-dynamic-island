import Foundation
import IslandCore
import SwiftUI

@MainActor
public struct IslandActionCallbacks {
    public var onFocusAgent: (AgentInstance) -> Void
    public var onFocusApproval: (ApprovalRequest) -> Void
    public var onExtensionAction: (ExtensionNotice) -> Void
    public var onDismissNotice: (String) -> Void

    public init(
        onFocusAgent: @escaping (AgentInstance) -> Void = { _ in },
        onFocusApproval: @escaping (ApprovalRequest) -> Void = { _ in },
        onExtensionAction: @escaping (ExtensionNotice) -> Void = { _ in },
        onDismissNotice: @escaping (String) -> Void = { _ in }
    ) {
        self.onFocusAgent = onFocusAgent
        self.onFocusApproval = onFocusApproval
        self.onExtensionAction = onExtensionAction
        self.onDismissNotice = onDismissNotice
    }
}

enum IslandPalette {
    // Reference Image 1: Deep obsidian-navy panel gradient stops
    static let panelTop = Color(red: 0.047, green: 0.067, blue: 0.102)          // #0C111A
    static let panelUpperMid = Color(red: 0.039, green: 0.055, blue: 0.098)     // #0A0E19
    static let panelMid = Color(red: 0.031, green: 0.043, blue: 0.086)          // #080B16
    static let panelBottom = Color(red: 0.020, green: 0.024, blue: 0.055)       // #05060E

    // Ambient radial glow & specular rim from Reference Image 1
    static let panelTopRightGlowCore = Color(red: 0.235, green: 0.455, blue: 0.690) // #3C74B0
    static let panelTopRightGlowMid = Color(red: 0.110, green: 0.165, blue: 0.267)  // #1C2A44
    static let panelTopLeftGlow = Color(red: 0.145, green: 0.275, blue: 0.480)      // #25467A

    // Inner cards & surfaces from Reference Image 1 (CNAME card)
    static let cardTop = Color(red: 0.078, green: 0.098, blue: 0.141)           // #141924
    static let cardBottom = Color(red: 0.047, green: 0.063, blue: 0.106)        // #0C101B
    static let cardHoverTop = Color(red: 0.102, green: 0.133, blue: 0.204)      // #1A2234
    static let cardHoverBottom = Color(red: 0.063, green: 0.086, blue: 0.149)   // #101626
    static let cardBorder = Color(red: 0.200, green: 0.275, blue: 0.410)        // #334669
    static let cardBottomGlow = Color(red: 0.302, green: 0.447, blue: 0.690)    // #4D72B0

    // Primary SSL Active button gradient & rim
    static let primaryBtnLeft = Color(red: 0.192, green: 0.286, blue: 0.553)    // #31498D
    static let primaryBtnMid = Color(red: 0.235, green: 0.388, blue: 0.608)     // #3C639B
    static let primaryBtnRight = Color(red: 0.208, green: 0.341, blue: 0.486)   // #35577C
    static let primaryBtnRimTop = Color(red: 0.530, green: 0.745, blue: 0.895)  // #87BEE4
    static let primaryBtnRimBottom = Color(red: 0.290, green: 0.455, blue: 0.700)

    // Secondary CNAME Verified pill gradient & rim
    static let cobaltPillLeft = Color(red: 0.106, green: 0.149, blue: 0.306)    // #1B264E
    static let cobaltPillRight = Color(red: 0.129, green: 0.180, blue: 0.349)   // #212E59
    static let cobaltPillHoverLeft = Color(red: 0.145, green: 0.208, blue: 0.412)
    static let cobaltPillHoverRight = Color(red: 0.173, green: 0.251, blue: 0.467)
    static let cobaltPillBorder = Color(red: 0.325, green: 0.490, blue: 0.765)  // #537DC3

    // Badge & cyan/sky text accents from Reference Image 1
    static let skyAccent = Color(red: 0.506, green: 0.776, blue: 0.976)         // #81C6F9
    static let cyanMuted = Color(red: 0.400, green: 0.624, blue: 0.788)         // #669FC9
    static let badgeFillTop = Color(red: 0.086, green: 0.165, blue: 0.255)      // #162A41
    static let badgeFillBottom = Color(red: 0.067, green: 0.125, blue: 0.204)   // #112034
    static let badgeBorder = Color(red: 0.245, green: 0.445, blue: 0.620)       // #3F719E
    static let textPrimary = Color(red: 0.945, green: 0.968, blue: 1.000)
    static let textSecondary = Color(red: 0.620, green: 0.695, blue: 0.810)
    static let textTertiary = Color(red: 0.465, green: 0.545, blue: 0.675)

    // Reference Image 2: Lightwave 5-stop iridescent spectrum
    static let waveCyan = Color(red: 0.455, green: 0.780, blue: 0.925)          // #74C7EC
    static let waveBlue = Color(red: 0.369, green: 0.596, blue: 0.976)          // #5E98F9
    static let wavePurple = Color(red: 0.588, green: 0.604, blue: 0.957)        // #969AF4
    static let wavePink = Color(red: 0.914, green: 0.580, blue: 0.624)          // #E9949F
    static let waveAmber = Color(red: 0.933, green: 0.741, blue: 0.298)         // #EEBD4C

    // Semantic colors harmonized with deep navy surfaces
    static let bodyBlack = Color.black
    static let emerald = Color(red: 0.280, green: 0.895, blue: 0.720)
    static let emeraldDot = Color(red: 0.230, green: 0.840, blue: 0.650)
    static let amber = Color(red: 0.961, green: 0.722, blue: 0.310)
    static let amberDeep = Color(red: 0.910, green: 0.580, blue: 0.180)
    static let coralRed = Color(red: 1.000, green: 0.510, blue: 0.525)
    static let softRed = Color(red: 0.955, green: 0.380, blue: 0.420)
    static let systemBlue = primaryBtnMid
    static let systemBlueDeep = primaryBtnLeft
    static let ollamaLight = Color(red: 0.945, green: 0.960, blue: 0.992)
    static let terracotta = Color(red: 0.902, green: 0.604, blue: 0.447)
    static let geminiBlue = waveBlue
    static let geminiViolet = wavePurple
    static let geminiCyan = skyAccent

    static let normalBorder = Color(red: 0.310, green: 0.455, blue: 0.675).opacity(0.45)
    static let amberBorder = amber.opacity(0.65)
    static let approvedBorder = emerald.opacity(0.68)
    static let deniedBorder = softRed.opacity(0.65)
    static let highNoticeBorder = skyAccent.opacity(0.62)

    static var panelBaseGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: panelTop, location: 0.0),
                .init(color: panelUpperMid, location: 0.34),
                .init(color: panelMid, location: 0.66),
                .init(color: panelBottom, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var panelBorderGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: Color(red: 0.520, green: 0.710, blue: 0.900).opacity(0.42), location: 0.0),
                .init(color: Color(red: 0.250, green: 0.370, blue: 0.570).opacity(0.40), location: 0.48),
                .init(color: Color(red: 0.360, green: 0.540, blue: 0.780).opacity(0.32), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var primaryGlowButtonGradient: LinearGradient {
        LinearGradient(
            colors: [primaryBtnLeft, primaryBtnMid, primaryBtnRight],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static var primaryGlowButtonBorder: LinearGradient {
        LinearGradient(
            colors: [
                primaryBtnRimTop.opacity(0.76),
                primaryBtnRimBottom.opacity(0.46)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var secondaryCobaltGradient: LinearGradient {
        LinearGradient(
            colors: [cobaltPillLeft, cobaltPillRight],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static var secondaryCobaltHoverGradient: LinearGradient {
        LinearGradient(
            colors: [cobaltPillHoverLeft, cobaltPillHoverRight],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static var innerCardGradient: LinearGradient {
        LinearGradient(
            colors: [cardTop, cardBottom],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var innerCardHoverGradient: LinearGradient {
        LinearGradient(
            colors: [cardHoverTop, cardHoverBottom],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var cardBottomGlowLine: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: cardBottomGlow.opacity(0.55), location: 0.18),
                .init(color: skyAccent.opacity(0.85), location: 0.50),
                .init(color: cardBottomGlow.opacity(0.55), location: 0.82),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static var separatorGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color.clear,
                cardBorder.opacity(0.55),
                skyAccent.opacity(0.28),
                cardBorder.opacity(0.55),
                Color.clear
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static func riskStyle(for level: ApprovalRiskLevel) -> (foreground: Color, background: Color, border: Color) {
        switch level {
        case .destructive:
            return (
                foreground: Color(red: 1.000, green: 0.540, blue: 0.545),
                background: Color(red: 0.520, green: 0.130, blue: 0.180).opacity(0.42),
                border: Color(red: 0.941, green: 0.380, blue: 0.420).opacity(0.50)
            )
        case .externalPush:
            return (
                foreground: Color(red: 0.984, green: 0.640, blue: 0.465),
                background: Color(red: 0.460, green: 0.195, blue: 0.145).opacity(0.42),
                border: Color(red: 0.945, green: 0.495, blue: 0.340).opacity(0.46)
            )
        case .shellCommand:
            return (
                foreground: amber,
                background: amber.opacity(0.16),
                border: amber.opacity(0.38)
            )
        case .fileAccess:
            return (
                foreground: Color(red: 0.990, green: 0.805, blue: 0.420),
                background: amber.opacity(0.14),
                border: amber.opacity(0.36)
            )
        case .externalTool:
            return (
                foreground: wavePurple,
                background: wavePurple.opacity(0.16),
                border: wavePurple.opacity(0.42)
            )
        case .fileWrite:
            return (
                foreground: skyAccent,
                background: badgeFillTop.opacity(0.95),
                border: badgeBorder.opacity(0.65)
            )
        case .normal:
            return (
                foreground: textPrimary.opacity(0.88),
                background: cobaltPillLeft.opacity(0.82),
                border: cobaltPillBorder.opacity(0.45)
            )
        }
    }

    static func noticeBadgeStyle(
        for style: NoticeStyle,
        priority: NoticePriority
    ) -> (foreground: Color, background: Color, border: Color) {
        switch style {
        case .completion:
            return (
                foreground: skyAccent,
                background: badgeFillTop.opacity(0.95),
                border: badgeBorder.opacity(0.75)
            )
        case .error:
            return (
                foreground: coralRed,
                background: Color(red: 0.420, green: 0.120, blue: 0.175).opacity(0.48),
                border: softRed.opacity(0.48)
            )
        case .warning:
            return (
                foreground: amber,
                background: amber.opacity(0.16),
                border: amber.opacity(0.38)
            )
        case .info:
            switch priority {
            case .urgent:
                return (
                    foreground: amber,
                    background: amber.opacity(0.16),
                    border: amber.opacity(0.38)
                )
            case .high:
                return (
                    foreground: skyAccent,
                    background: badgeFillTop.opacity(0.95),
                    border: badgeBorder.opacity(0.72)
                )
            case .normal:
                return (
                    foreground: cyanMuted,
                    background: cobaltPillLeft.opacity(0.80),
                    border: cobaltPillBorder.opacity(0.48)
                )
            }
        }
    }

    static func statusDotColor(for status: AgentRunStatus) -> Color {
        switch status {
        case .running, .thinking:
            return skyAccent
        case .active:
            return emeraldDot
        case .waitingApproval:
            return amber
        case .error:
            return softRed
        case .idle, .completed:
            return textTertiary
        }
    }

    static func formatRemainingCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped >= 60 {
            return String(format: "%d:%02d", clamped / 60, clamped % 60)
        }
        return "\(clamped)s"
    }

    static func shortSessionLabel(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "default"
        }
        if trimmed.contains("/") {
            let last = URL(fileURLWithPath: trimmed).lastPathComponent
            if !last.isEmpty {
                return last.count > 24 ? String(last.prefix(22)) + "…" : last
            }
        }
        if trimmed.count > 24 {
            return String(trimmed.prefix(12)) + "…"
        }
        return trimmed
    }
}

/// Reusable inner card background styled after Reference Image 1's nested card with glowing bottom rim.
struct OceanCardSurface: View {
    var cornerRadius: CGFloat = 13
    var isHovered: Bool = false
    var showBottomGlow: Bool = true
    var accentBorder: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack(alignment: .bottom) {
            shape
                .fill(isHovered ? IslandPalette.innerCardHoverGradient : IslandPalette.innerCardGradient)

            if showBottomGlow {
                Rectangle()
                    .fill(IslandPalette.cardBottomGlowLine)
                    .frame(height: 1.4)
                    .blur(radius: 0.4)
                    .opacity(isHovered ? 0.92 : 0.62)
            }
        }
        .clipShape(shape)
        .overlay(
            shape
                .strokeBorder(
                    accentBorder ?? IslandPalette.cardBorder.opacity(isHovered ? 0.72 : 0.48),
                    lineWidth: 0.8
                )
        )
    }
}

struct IslandPressButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 12
    var hoverScale: CGFloat = 1.015

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .brightness(configuration.isPressed ? 0.08 : 0.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Primary SSL Active-style glowing blue-cyan pill/rounded button from Reference Image 1.
struct IslandPrimaryGlowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 11
    var isCapsule: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: isCapsule ? 999 : cornerRadius,
            style: .continuous
        )

        configuration.label
            .background {
                ZStack {
                    shape
                        .fill(IslandPalette.primaryGlowButtonGradient)

                    shape
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(configuration.isPressed ? 0.22 : 0.14),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
            }
            .overlay(
                shape
                    .strokeBorder(IslandPalette.primaryGlowButtonBorder, lineWidth: 0.9)
            )
            .shadow(
                color: IslandPalette.panelTopRightGlowCore.opacity(configuration.isPressed ? 0.18 : 0.36),
                radius: 7,
                x: 0,
                y: 1
            )
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .brightness(configuration.isPressed ? 0.06 : 0.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(shape)
    }
}

/// Secondary CNAME Verified-style deep cobalt pill button from Reference Image 1.
struct IslandPillButtonStyle: ButtonStyle {
    var isHighlighted: Bool = false
    var borderColor: Color = IslandPalette.cobaltPillBorder.opacity(0.55)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Capsule()
                    .fill(
                        configuration.isPressed || isHighlighted
                            ? IslandPalette.secondaryCobaltHoverGradient
                            : IslandPalette.secondaryCobaltGradient
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        configuration.isPressed
                            ? IslandPalette.primaryBtnRimTop.opacity(0.70)
                            : borderColor,
                        lineWidth: 0.8
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .brightness(configuration.isPressed ? 0.06 : 0.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}
