import IslandCore
import SwiftUI

public struct CompanyLogoView: View {
    public let company: AICompany
    public var size: CGFloat
    public var amberAlert: Bool

    public init(company: AICompany, size: CGFloat = 16, amberAlert: Bool = false) {
        self.company = company
        self.size = size
        self.amberAlert = amberAlert
    }

    public var body: some View {
        switch company {
        case .google:
            GeminiSparkleShape()
                .fill(
                    amberAlert
                        ? LinearGradient(
                            colors: [
                                Color(red: 1.000, green: 0.847, blue: 0.420),
                                IslandPalette.amber,
                                IslandPalette.amberDeep
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        : LinearGradient(
                            colors: [
                                IslandPalette.geminiCyan,
                                IslandPalette.geminiBlue,
                                IslandPalette.geminiViolet
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                )
                .frame(width: size, height: size)
        case .openai:
            OpenAIRosetteShape()
                .stroke(
                    amberAlert ? IslandPalette.amber : IslandPalette.emerald,
                    style: StrokeStyle(
                        lineWidth: max(1.1, size * 0.115),
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .frame(width: size, height: size)
        case .ollama:
            OllamaLlamaView(
                tint: amberAlert ? IslandPalette.amber : IslandPalette.ollamaLight,
                eyeColor: Color.black.opacity(0.85)
            )
            .frame(width: size, height: size)
        case .anthropic:
            AnthropicStarburstShape()
                .stroke(
                    amberAlert ? IslandPalette.amber : IslandPalette.terracotta,
                    style: StrokeStyle(
                        lineWidth: max(1.2, size * 0.13),
                        lineCap: .round
                    )
                )
                .frame(width: size, height: size)
        case .custom(let raw):
            let initial = customInitial(from: raw)
            ZStack {
                Circle()
                    .strokeBorder(
                        (amberAlert ? IslandPalette.amber : Color.white.opacity(0.75)),
                        lineWidth: max(1.0, size * 0.08)
                    )
                Text(initial)
                    .font(.system(size: max(8, size * 0.54), weight: .semibold, design: .rounded))
                    .foregroundStyle(amberAlert ? IslandPalette.amber : Color.white.opacity(0.92))
            }
            .frame(width: size, height: size)
        }
    }

    private func customInitial(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "A" }
        return String(first).uppercased()
    }
}

public struct CompanyLogoBadgeView: View {
    public let size: CGFloat
    public let company: AICompany
    public var amberAlert: Bool
    public var showActiveRing: Bool

    @State private var ringPulsed = false

    public init(
        size: CGFloat,
        company: AICompany,
        amberAlert: Bool = false,
        showActiveRing: Bool = false
    ) {
        self.size = size
        self.company = company
        self.amberAlert = amberAlert
        self.showActiveRing = showActiveRing
    }

    public var body: some View {
        ZStack {
            if showActiveRing && !amberAlert {
                Circle()
                    .stroke(
                        IslandPalette.geminiBlue.opacity(ringPulsed ? 0.80 : 0.34),
                        lineWidth: max(1.0, size * 0.06)
                    )
                    .scaleEffect(ringPulsed ? 1.07 : 0.99)
                    .opacity(ringPulsed ? 0.95 : 0.55)
            }

            Circle()
                .fill(badgeBackground)
                .overlay(
                    Circle()
                        .strokeBorder(badgeBorder, lineWidth: 0.9)
                )

            CompanyLogoView(
                company: company,
                size: logoSize,
                amberAlert: amberAlert
            )
        }
        .frame(width: size, height: size)
        .onAppear {
            if showActiveRing && !amberAlert {
                startBreathing()
            }
        }
        .onChange(of: showActiveRing) { _, active in
            if active && !amberAlert {
                startBreathing()
            } else {
                ringPulsed = false
            }
        }
        .onChange(of: amberAlert) { _, isAlert in
            if isAlert {
                ringPulsed = false
            } else if showActiveRing {
                startBreathing()
            }
        }
    }

    private var logoSize: CGFloat {
        switch company {
        case .google:
            return size * 0.62
        case .openai:
            return size * 0.60
        case .ollama:
            return size * 0.60
        case .anthropic:
            return size * 0.58
        case .custom:
            return size * 0.62
        }
    }

    private var badgeBackground: Color {
        if amberAlert {
            return IslandPalette.amber.opacity(0.20)
        }
        switch company {
        case .google:
            return Color(red: 0.149, green: 0.165, blue: 0.294).opacity(0.95)
        case .openai:
            return Color(red: 0.075, green: 0.165, blue: 0.145).opacity(0.95)
        case .ollama:
            return Color.white.opacity(0.11)
        case .anthropic:
            return Color(red: 0.215, green: 0.140, blue: 0.110).opacity(0.95)
        case .custom:
            return Color.white.opacity(0.12)
        }
    }

    private var badgeBorder: Color {
        if amberAlert {
            return IslandPalette.amber.opacity(0.55)
        }
        switch company {
        case .google:
            return IslandPalette.geminiBlue.opacity(0.45)
        case .openai:
            return IslandPalette.emerald.opacity(0.32)
        case .ollama:
            return Color.white.opacity(0.18)
        case .anthropic:
            return IslandPalette.terracotta.opacity(0.35)
        case .custom:
            return Color.white.opacity(0.20)
        }
    }

    private func startBreathing() {
        withAnimation(.easeInOut(duration: 1.9).repeatForever(autoreverses: true)) {
            ringPulsed = true
        }
    }
}

private struct GeminiSparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.50
        let ry = rect.height * 0.50
        let pinchX = rect.width * 0.125
        let pinchY = rect.height * 0.125

        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - ry))
        path.addQuadCurve(
            to: CGPoint(x: cx + rx, y: cy),
            control: CGPoint(x: cx + pinchX, y: cy - pinchY)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: cy + ry),
            control: CGPoint(x: cx + pinchX, y: cy + pinchY)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx - rx, y: cy),
            control: CGPoint(x: cx - pinchX, y: cy + pinchY)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: cy - ry),
            control: CGPoint(x: cx - pinchX, y: cy - pinchY)
        )
        path.closeSubpath()
        return path
    }
}

private struct OpenAIRosetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerRadius = min(rect.width, rect.height) * 0.44
        let loopRadius = outerRadius * 0.52
        let offset = outerRadius - loopRadius * 0.90

        var path = Path()
        for index in 0..<6 {
            let angle = CGFloat(index) * (.pi / 3.0) - (.pi / 2.0)
            let loopCenter = CGPoint(
                x: center.x + cos(angle) * offset,
                y: center.y + sin(angle) * offset
            )
            let ellipseRect = CGRect(
                x: loopCenter.x - loopRadius * 0.72,
                y: loopCenter.y - loopRadius,
                width: loopRadius * 1.44,
                height: loopRadius * 2.0
            )
            let transform = CGAffineTransform(translationX: loopCenter.x, y: loopCenter.y)
                .rotated(by: angle + .pi / 2.0)
                .translatedBy(x: -loopCenter.x, y: -loopCenter.y)
            path.addPath(Path(ellipseIn: ellipseRect).applying(transform))
        }
        return path
    }
}

private struct OllamaLlamaView: View {
    let tint: Color
    let eyeColor: Color

    var body: some View {
        ZStack {
            OllamaLlamaShape()
                .fill(tint)

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                HStack(spacing: w * 0.16) {
                    Capsule()
                        .fill(eyeColor)
                        .frame(width: max(1.1, w * 0.10), height: max(1.8, h * 0.20))
                    Capsule()
                        .fill(eyeColor)
                        .frame(width: max(1.1, w * 0.10), height: max(1.8, h * 0.20))
                }
                .position(x: w * 0.50, y: h * 0.65)
            }
        }
    }
}

private struct OllamaLlamaShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()

        // Left ear outer to tip to inner valley
        path.move(to: CGPoint(x: w * 0.17, y: h * 0.56))
        path.addLine(to: CGPoint(x: w * 0.17, y: h * 0.20))
        path.addQuadCurve(
            to: CGPoint(x: w * 0.36, y: h * 0.18),
            control: CGPoint(x: w * 0.25, y: h * 0.01)
        )
        path.addLine(to: CGPoint(x: w * 0.39, y: h * 0.39))

        // Forehead bridge
        path.addQuadCurve(
            to: CGPoint(x: w * 0.61, y: h * 0.39),
            control: CGPoint(x: w * 0.50, y: h * 0.36)
        )

        // Right ear inner to tip to outer
        path.addLine(to: CGPoint(x: w * 0.64, y: h * 0.18))
        path.addQuadCurve(
            to: CGPoint(x: w * 0.83, y: h * 0.20),
            control: CGPoint(x: w * 0.75, y: h * 0.01)
        )
        path.addLine(to: CGPoint(x: w * 0.83, y: h * 0.56))

        // Rounded cheeks and chin
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.94),
            control1: CGPoint(x: w * 0.85, y: h * 0.83),
            control2: CGPoint(x: w * 0.69, y: h * 0.94)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.17, y: h * 0.56),
            control1: CGPoint(x: w * 0.31, y: h * 0.94),
            control2: CGPoint(x: w * 0.15, y: h * 0.83)
        )
        path.closeSubpath()
        return path
    }
}

private struct AnthropicStarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let outerR = min(rect.width, rect.height) * 0.46
        let innerR = outerR * 0.16

        var path = Path()
        for index in 0..<8 {
            let angle = CGFloat(index) * (.pi / 4.0) - (.pi / 2.0)
            let start = CGPoint(
                x: cx + cos(angle) * innerR,
                y: cy + sin(angle) * innerR
            )
            let lengthFactor: CGFloat = (index % 2 == 0) ? 1.0 : 0.86
            let end = CGPoint(
                x: cx + cos(angle) * outerR * lengthFactor,
                y: cy + sin(angle) * outerR * lengthFactor
            )
            path.move(to: start)
            path.addLine(to: end)
        }
        return path
    }
}
