import Foundation
import IslandCore
import SwiftUI

@MainActor
public struct IslandActionCallbacks {
    public var onFocusAgent: (AgentInstance) -> Void
    public var onExtensionAction: (ExtensionNotice) -> Void
    public var onDismissNotice: (String) -> Void

    public init(
        onFocusAgent: @escaping (AgentInstance) -> Void = { _ in },
        onExtensionAction: @escaping (ExtensionNotice) -> Void = { _ in },
        onDismissNotice: @escaping (String) -> Void = { _ in }
    ) {
        self.onFocusAgent = onFocusAgent
        self.onExtensionAction = onExtensionAction
        self.onDismissNotice = onDismissNotice
    }
}

enum IslandPalette {
    static let bodyBlack = Color.black
    static let emerald = Color(red: 0.235, green: 0.902, blue: 0.678) // #3CE6AD
    static let emeraldDot = Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
    static let amber = Color(red: 0.961, green: 0.690, blue: 0.255) // #F5B041
    static let amberDeep = Color(red: 0.941, green: 0.592, blue: 0.145)
    static let coralRed = Color(red: 1.000, green: 0.482, blue: 0.447) // #FF7B72
    static let softRed = Color(red: 0.980, green: 0.369, blue: 0.369)
    static let systemBlue = Color(red: 0.086, green: 0.533, blue: 1.000) // #1688FF
    static let systemBlueDeep = Color(red: 0.039, green: 0.478, blue: 1.000) // #0A7AFF
    static let ollamaLight = Color(red: 0.949, green: 0.953, blue: 0.980) // #F2F3FA
    static let terracotta = Color(red: 0.902, green: 0.604, blue: 0.447) // #E69A72
    static let geminiBlue = Color(red: 0.353, green: 0.588, blue: 1.000)
    static let geminiViolet = Color(red: 0.608, green: 0.471, blue: 1.000)
    static let geminiCyan = Color(red: 0.310, green: 0.855, blue: 0.984)

    static let normalBorder = Color.white.opacity(0.16)
    static let amberBorder = amber.opacity(0.62)
    static let approvedBorder = emerald.opacity(0.65)
    static let deniedBorder = softRed.opacity(0.60)
    static let highNoticeBorder = geminiBlue.opacity(0.55)

    static func riskStyle(for level: ApprovalRiskLevel) -> (foreground: Color, background: Color, border: Color) {
        switch level {
        case .destructive:
            return (
                foreground: Color(red: 1.000, green: 0.514, blue: 0.490),
                background: Color(red: 0.941, green: 0.275, blue: 0.275).opacity(0.20),
                border: Color(red: 0.941, green: 0.353, blue: 0.353).opacity(0.42)
            )
        case .externalPush:
            return (
                foreground: Color(red: 0.984, green: 0.604, blue: 0.447),
                background: Color(red: 0.720, green: 0.265, blue: 0.165).opacity(0.32),
                border: Color(red: 0.945, green: 0.478, blue: 0.318).opacity(0.38)
            )
        case .shellCommand:
            return (
                foreground: amber,
                background: amber.opacity(0.15),
                border: amber.opacity(0.34)
            )
        case .fileWrite:
            return (
                foreground: Color(red: 0.490, green: 0.761, blue: 1.000),
                background: systemBlue.opacity(0.16),
                border: systemBlue.opacity(0.32)
            )
        case .normal:
            return (
                foreground: Color.white.opacity(0.84),
                background: Color.white.opacity(0.10),
                border: Color.white.opacity(0.18)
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
                foreground: emerald,
                background: emerald.opacity(0.18),
                border: emerald.opacity(0.36)
            )
        case .error:
            return (
                foreground: coralRed,
                background: softRed.opacity(0.20),
                border: softRed.opacity(0.38)
            )
        case .warning:
            return (
                foreground: amber,
                background: amber.opacity(0.16),
                border: amber.opacity(0.34)
            )
        case .info:
            switch priority {
            case .urgent:
                return (
                    foreground: amber,
                    background: amber.opacity(0.16),
                    border: amber.opacity(0.34)
                )
            case .high:
                return (
                    foreground: geminiBlue,
                    background: geminiBlue.opacity(0.18),
                    border: geminiBlue.opacity(0.32)
                )
            case .normal:
                return (
                    foreground: Color.white.opacity(0.80),
                    background: Color.white.opacity(0.11),
                    border: Color.white.opacity(0.14)
                )
            }
        }
    }

    static func statusDotColor(for status: AgentRunStatus) -> Color {
        switch status {
        case .running, .thinking:
            return geminiCyan
        case .active:
            return emeraldDot
        case .waitingApproval:
            return amber
        case .error:
            return softRed
        case .idle, .completed:
            return Color.white.opacity(0.36)
        }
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

struct IslandPillButtonStyle: ButtonStyle {
    var normalFill: Color = Color.white.opacity(0.10)
    var pressedFill: Color = Color.white.opacity(0.20)
    var borderColor: Color = Color.white.opacity(0.14)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Capsule()
                    .fill(configuration.isPressed ? pressedFill : normalFill)
            )
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}
