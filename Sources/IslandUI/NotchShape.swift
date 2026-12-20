import IslandCore
import SwiftUI

public struct IslandSilhouetteShape: Shape, Animatable {
    public var bottomCornerRadius: CGFloat
    public var earRadius: CGFloat
    public var isNotchMerged: Bool
    public var closeTopEdge: Bool

    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomCornerRadius, earRadius) }
        set {
            bottomCornerRadius = newValue.first
            earRadius = newValue.second
        }
    }

    public init(
        bottomCornerRadius: CGFloat,
        attachmentStyle: DisplayAttachmentStyle,
        closeTopEdge: Bool = true
    ) {
        self.bottomCornerRadius = bottomCornerRadius
        self.closeTopEdge = closeTopEdge
        switch attachmentStyle {
        case .notchMerged(let radius):
            self.earRadius = radius
            self.isNotchMerged = true
        case .floatingCapsule:
            self.earRadius = 0
            self.isNotchMerged = false
        }
    }

    public init(
        bottomCornerRadius: CGFloat,
        earRadius: CGFloat,
        isNotchMerged: Bool,
        closeTopEdge: Bool = true
    ) {
        self.bottomCornerRadius = bottomCornerRadius
        self.earRadius = earRadius
        self.isNotchMerged = isNotchMerged
        self.closeTopEdge = closeTopEdge
    }

    public func path(in rect: CGRect) -> Path {
        if !isNotchMerged {
            let maxRadius = min(rect.width, rect.height) * 0.5
            let clamped = max(0, min(bottomCornerRadius, maxRadius))
            return RoundedRectangle(cornerRadius: clamped, style: .continuous).path(in: rect)
        }

        let w = rect.width
        let h = rect.height
        let minX = rect.minX
        let maxX = rect.maxX
        let minY = rect.minY
        let maxY = rect.maxY

        let ear = max(0, min(earRadius, w * 0.25, h * 0.48))
        let bodyWidth = max(0, w - ear * 2)
        let br = max(0, min(bottomCornerRadius, bodyWidth * 0.5, max(0, h - ear)))

        var path = Path()
        // Outer top-left flare tip touching the top bezel
        path.move(to: CGPoint(x: minX, y: minY))

        if ear > 0 {
            path.addArc(
                center: CGPoint(x: minX, y: minY + ear),
                radius: ear,
                startAngle: .degrees(-90),
                endAngle: .degrees(0),
                clockwise: false
            )
        }

        // Left vertical wall
        path.addLine(to: CGPoint(x: minX + ear, y: maxY - br))

        // Bottom-left rounded corner
        if br > 0 {
            path.addArc(
                center: CGPoint(x: minX + ear + br, y: maxY - br),
                radius: br,
                startAngle: .degrees(180),
                endAngle: .degrees(90),
                clockwise: true
            )
        }

        // Bottom horizontal edge
        path.addLine(to: CGPoint(x: maxX - ear - br, y: maxY))

        // Bottom-right rounded corner
        if br > 0 {
            path.addArc(
                center: CGPoint(x: maxX - ear - br, y: maxY - br),
                radius: br,
                startAngle: .degrees(90),
                endAngle: .degrees(0),
                clockwise: true
            )
        }

        // Right vertical wall
        path.addLine(to: CGPoint(x: maxX - ear, y: minY + ear))

        // Outer top-right flare tip
        if ear > 0 {
            path.addArc(
                center: CGPoint(x: maxX, y: minY + ear),
                radius: ear,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        }

        if closeTopEdge {
            path.closeSubpath()
        }

        return path
    }
}
