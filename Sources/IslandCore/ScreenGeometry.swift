import CoreGraphics
import Foundation

public enum DisplayAttachmentStyle: Equatable, Sendable {
    case notchMerged(earRadius: CGFloat)
    case floatingCapsule(topMargin: CGFloat)
}

public struct ScreenMetrics: Equatable, Sendable {
    public var frame: CGRect
    public var visibleFrame: CGRect
    public var safeAreaTop: CGFloat
    public var auxiliaryTopLeftWidth: CGFloat
    public var auxiliaryTopRightWidth: CGFloat
    public var backingScaleFactor: CGFloat

    public var hasPhysicalNotch: Bool {
        safeAreaTop > 0 || (auxiliaryTopLeftWidth > 0 && auxiliaryTopRightWidth > 0)
    }

    public init(
        frame: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat = 0,
        auxiliaryTopLeftWidth: CGFloat = 0,
        auxiliaryTopRightWidth: CGFloat = 0,
        backingScaleFactor: CGFloat = 2.0
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeftWidth = auxiliaryTopLeftWidth
        self.auxiliaryTopRightWidth = auxiliaryTopRightWidth
        self.backingScaleFactor = backingScaleFactor
    }
}

public struct IslandLayoutFrame: Equatable, Sendable {
    public var windowFrame: CGRect
    public var contentSize: CGSize
    public var bottomCornerRadius: CGFloat
    public var attachmentStyle: DisplayAttachmentStyle

    public init(
        windowFrame: CGRect,
        contentSize: CGSize,
        bottomCornerRadius: CGFloat,
        attachmentStyle: DisplayAttachmentStyle
    ) {
        self.windowFrame = windowFrame
        self.contentSize = contentSize
        self.bottomCornerRadius = bottomCornerRadius
        self.attachmentStyle = attachmentStyle
    }
}

public enum IslandGeometryCalculator {
    public static let floatingTopMargin: CGFloat = 4
    public static let notchReminderChinHeight: CGFloat = 26

    public static func contentSize(
        for mode: IslandPresentationMode,
        runningCompanyCount: Int,
        hasPhysicalNotch: Bool,
        hasWorkingAgent: Bool = false,
        hasPendingApprovals: Bool = false,
        expandedHeight: CGFloat? = nil,
        hasUnhandledReminders: Bool = false
    ) -> CGSize {
        switch mode {
        case .collapsed:
            if hasUnhandledReminders && !hasPhysicalNotch {
                if runningCompanyCount >= 1 {
                    let extraCompanies = CGFloat(min(max(0, runningCompanyCount - 1), 3))
                    let width = min(444, 388 + extraCompanies * 12)
                    return CGSize(width: width, height: 34)
                }
                if hasPendingApprovals {
                    return CGSize(width: 368, height: 34)
                }
                return CGSize(width: 276, height: 34)
            }
            if runningCompanyCount >= 1 {
                let extraCompanies = CGFloat(min(max(0, runningCompanyCount - 1), 3))
                let width: CGFloat
                if hasWorkingAgent {
                    width = min(340, 308 + extraCompanies * 12)
                } else if hasPendingApprovals {
                    width = min(304, 272 + extraCompanies * 10)
                } else {
                    width = min(260, 236 + extraCompanies * 8)
                }
                return CGSize(width: width, height: 34)
            }
            if hasPendingApprovals {
                return CGSize(width: 248, height: 34)
            }
            return CGSize(width: 148, height: 34)
        case .alertPeek:
            return CGSize(width: 340, height: 36)
        case .expanded:
            let height = expandedHeight.map { max(264, min(392, $0)) } ?? 264
            return CGSize(width: 452, height: height)
        case .approval:
            return CGSize(width: 444, height: 206)
        case .confirmation:
            return CGSize(width: 444, height: 168)
        case .extensionAlert:
            return CGSize(width: 420, height: 164)
        }
    }

    public static func layoutFrame(
        for mode: IslandPresentationMode,
        runningCompanyCount: Int,
        screen: ScreenMetrics,
        hasWorkingAgent: Bool = false,
        hasPendingApprovals: Bool = false,
        expandedHeight: CGFloat? = nil,
        hasUnhandledReminders: Bool = false
    ) -> IslandLayoutFrame {
        var size = contentSize(
            for: mode,
            runningCompanyCount: runningCompanyCount,
            hasPhysicalNotch: screen.hasPhysicalNotch,
            hasWorkingAgent: hasWorkingAgent,
            hasPendingApprovals: hasPendingApprovals,
            expandedHeight: expandedHeight,
            hasUnhandledReminders: hasUnhandledReminders
        )

        let earRadius: CGFloat
        switch mode {
        case .collapsed:
            if screen.hasPhysicalNotch {
                size.height = max(size.height, screen.safeAreaTop)
                if hasUnhandledReminders {
                    size.height += notchReminderChinHeight
                }
            } else {
                let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
                if menuBarHeight > 0 {
                    size.height = max(32, min(36, menuBarHeight + 2))
                }
            }
            earRadius = 11
        case .alertPeek:
            if screen.hasPhysicalNotch {
                size.height = max(size.height, screen.safeAreaTop)
            } else {
                let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
                if menuBarHeight > 0 {
                    size.height = max(size.height, min(38, menuBarHeight + 2))
                }
            }
            earRadius = 11
        case .expanded, .approval, .confirmation, .extensionAlert:
            earRadius = 14
        }

        if screen.hasPhysicalNotch, case .collapsed = mode {
            let notchWidth: CGFloat
            if screen.auxiliaryTopLeftWidth > 0 && screen.auxiliaryTopRightWidth > 0 {
                notchWidth = max(
                    0,
                    screen.frame.width - screen.auxiliaryTopLeftWidth - screen.auxiliaryTopRightWidth
                )
            } else {
                notchWidth = 0
            }
            let padding: CGFloat = hasWorkingAgent ? 124 : (hasPendingApprovals ? 92 : 68)
            if hasUnhandledReminders {
                size.width = max(size.width, max(notchWidth + padding, 260))
                let widthCap = screen.frame.width > 0 ? min(460, screen.frame.width) : 460
                size.width = min(size.width, widthCap)
            } else if (runningCompanyCount >= 1 || hasPendingApprovals), notchWidth > 0 {
                size.width = max(size.width, notchWidth + padding)
            }
        }

        let attachmentStyle: DisplayAttachmentStyle = .notchMerged(earRadius: earRadius)
        let topMargin: CGFloat = 0
        let bottomCornerRadius = notchBottomCornerRadius(for: mode)

        if screen.frame.width > 0 {
            size.width = min(size.width, screen.frame.width)
        }

        let originX = screen.frame.midX - size.width / 2
        let originY = screen.frame.maxY - topMargin - size.height
        let windowFrame = CGRect(x: originX, y: originY, width: size.width, height: size.height)

        return IslandLayoutFrame(
            windowFrame: windowFrame,
            contentSize: size,
            bottomCornerRadius: bottomCornerRadius,
            attachmentStyle: attachmentStyle
        )
    }

    private static func notchBottomCornerRadius(for mode: IslandPresentationMode) -> CGFloat {
        switch mode {
        case .collapsed:
            return 14
        case .alertPeek:
            return 16
        case .expanded:
            return 24
        case .approval:
            return 22
        case .confirmation, .extensionAlert:
            return 20
        }
    }

    public static func activeLocalHitRect(
        for layout: IslandLayoutFrame,
        in bounds: CGRect,
        isFlipped: Bool,
        padX: CGFloat = 6,
        padBottom: CGFloat = 6,
        topEdgeOvershoot: CGFloat = 0
    ) -> CGRect {
        let earRadius: CGFloat
        let topMargin: CGFloat
        switch layout.attachmentStyle {
        case .notchMerged(let radius):
            earRadius = radius
            topMargin = 0
        case .floatingCapsule(let margin):
            earRadius = 0
            topMargin = margin
        }

        let topPad: CGFloat = topMargin == 0 ? topEdgeOvershoot : 0
        let totalWidth = layout.contentSize.width + earRadius * 2
        let totalHeight = layout.contentSize.height
        let minX = (bounds.width - totalWidth) / 2 - padX
        let minY = isFlipped
            ? (topMargin - topPad)
            : (bounds.height - topMargin - totalHeight - padBottom)

        return CGRect(
            x: minX,
            y: minY,
            width: totalWidth + padX * 2,
            height: totalHeight + padBottom + topPad
        )
    }

    public static func activeScreenHitRect(
        for layout: IslandLayoutFrame,
        panelFrame: CGRect,
        padX: CGFloat = 6,
        padBottom: CGFloat = 6,
        topEdgeOvershoot: CGFloat = 2
    ) -> CGRect {
        let localRect = activeLocalHitRect(
            for: layout,
            in: CGRect(origin: .zero, size: panelFrame.size),
            isFlipped: false,
            padX: padX,
            padBottom: padBottom,
            topEdgeOvershoot: topEdgeOvershoot
        )
        return CGRect(
            x: panelFrame.minX + localRect.minX,
            y: panelFrame.minY + localRect.minY,
            width: localRect.width,
            height: localRect.height
        )
    }

    public static func shouldIgnoreMouseEvents(
        mouseLocation: CGPoint,
        activeScreenRect: CGRect,
        currentlyIgnoringMouseEvents: Bool,
        pressedMouseButtons: Int
    ) -> Bool {
        if pressedMouseButtons != 0 {
            return currentlyIgnoringMouseEvents
        }
        guard !activeScreenRect.isEmpty else {
            return true
        }
        return !activeScreenRect.contains(mouseLocation)
    }
}
