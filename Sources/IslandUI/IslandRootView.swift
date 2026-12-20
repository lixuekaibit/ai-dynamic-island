import IslandCore
import Observation
import SwiftUI

@MainActor
@Observable
public final class IslandDisplayContext {
    public var screenMetrics: ScreenMetrics

    public init(screenMetrics: ScreenMetrics) {
        self.screenMetrics = screenMetrics
    }

    public static let defaultFallback = ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
        safeAreaTop: 0,
        auxiliaryTopLeftWidth: 0,
        auxiliaryTopRightWidth: 0,
        backingScaleFactor: 2.0
    )
}

public struct IslandRootView: View {
    public let store: IslandStore
    public let callbacks: IslandActionCallbacks
    public let displayContext: IslandDisplayContext

    public init(
        store: IslandStore,
        callbacks: IslandActionCallbacks = IslandActionCallbacks(),
        displayContext: IslandDisplayContext? = nil
    ) {
        self.store = store
        self.callbacks = callbacks
        self.displayContext = displayContext ?? IslandDisplayContext(
            screenMetrics: IslandDisplayContext.defaultFallback
        )
    }

    public init(
        store: IslandStore,
        callbacks: IslandActionCallbacks = IslandActionCallbacks(),
        screenMetrics: ScreenMetrics
    ) {
        self.store = store
        self.callbacks = callbacks
        self.displayContext = IslandDisplayContext(screenMetrics: screenMetrics)
    }

    public var body: some View {
        let mode = store.presentationMode
        let companyCount = store.collapsedRunningCompanies.count
        let layout = IslandGeometryCalculator.layoutFrame(
            for: mode,
            runningCompanyCount: companyCount,
            screen: displayContext.screenMetrics,
            hasWorkingAgent: store.hasWorkingAgent
        )
        let earRadius = Self.earRadius(for: layout.attachmentStyle)
        let topMargin = Self.topMargin(for: layout.attachmentStyle)
        let isNotch = earRadius > 0 || Self.isNotchStyle(layout.attachmentStyle)
        let borderColor = Self.borderColor(for: mode)
        let showSpecular = Self.showsSpecularSheen(for: mode)
        let fillShape = IslandSilhouetteShape(
            bottomCornerRadius: layout.bottomCornerRadius,
            attachmentStyle: layout.attachmentStyle,
            closeTopEdge: true
        )
        let strokeShape = IslandSilhouetteShape(
            bottomCornerRadius: layout.bottomCornerRadius,
            attachmentStyle: layout.attachmentStyle,
            closeTopEdge: !isNotch
        )

        ZStack(alignment: .top) {
            ZStack {
                // Native macOS transparent frosted glass silhouette + specular sheen + refractive rim
                ZStack {
                    FrostedGlassBackdrop(
                        material: .hudWindow,
                        blendingMode: .behindWindow,
                        appearanceName: .vibrantDark
                    )

                    // Subtle translucent dark-smoke glass veil for crisp readability on light & dark wallpapers
                    Color(red: 0.06, green: 0.07, blue: 0.11)
                        .opacity(glassTintOpacity(for: mode))

                    // Status-tinted translucent glass aura during approval / confirmation
                    if let statusTint = statusGlassTint(for: mode) {
                        statusTint
                    }

                    // Liquid frosted glass top-to-bottom specular refraction sheen
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(showSpecular ? 0.20 : 0.14), location: 0.0),
                            .init(color: Color.white.opacity(showSpecular ? 0.06 : 0.04), location: 0.24),
                            .init(color: Color.clear, location: 0.58),
                            .init(color: Color.white.opacity(0.05), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .allowsHitTesting(false)
                .clipShape(fillShape)
                .shadow(
                    color: shadowColor(for: mode),
                    radius: shadowRadius(for: mode),
                    x: 0,
                    y: shadowOffsetY(for: mode)
                )
                .shadow(
                    color: ambientGlowColor(for: mode),
                    radius: ambientGlowRadius(for: mode),
                    x: 0,
                    y: 2
                )
                .overlay {
                    if Self.usesDefaultGlassBorder(for: mode) {
                        strokeShape
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.36),
                                        Color.white.opacity(0.16),
                                        Color.white.opacity(0.24)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: borderLineWidth(for: mode)
                            )
                    } else {
                        strokeShape
                            .stroke(borderColor, lineWidth: borderLineWidth(for: mode))
                    }
                }
                .padding(.horizontal, isNotch ? -earRadius : 0)

                // Active content clipped cleanly inside the main body rect
                contentView(for: mode)
                    .id(contentTransitionID(for: mode))
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                            removal: .opacity
                        )
                    )
                    .frame(width: layout.contentSize.width, height: layout.contentSize.height)
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: max(0, layout.bottomCornerRadius - 1),
                            style: .continuous
                        )
                    )
            }
            .frame(width: layout.contentSize.width, height: layout.contentSize.height)
            .padding(.top, topMargin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .animation(animation(for: mode), value: mode)
        .animation(animation(for: mode), value: layout)
    }

    @ViewBuilder
    private func contentView(for mode: IslandPresentationMode) -> some View {
        switch mode {
        case .collapsed:
            CollapsedIslandView(store: store)
        case .alertPeek(let request):
            AlertPeekIslandView(request: request) {
                _ = store.advanceAlertPeekToApproval(requestID: request.id)
            }
        case .expanded(let tab):
            ExpandedDockView(
                store: store,
                activeTab: tab,
                callbacks: callbacks
            )
        case .approval(let request):
            ApprovalCardView(
                store: store,
                request: request
            )
        case .confirmation(let banner):
            ConfirmationBannerView(banner: banner)
        case .extensionAlert(let notice):
            ExtensionAlertView(
                store: store,
                notice: notice,
                callbacks: callbacks
            )
        }
    }

    private func contentTransitionID(for mode: IslandPresentationMode) -> String {
        switch mode {
        case .collapsed:
            return "collapsed"
        case .alertPeek(let request):
            return "alertPeek:\(request.id)"
        case .expanded:
            return "expanded"
        case .approval(let request):
            return "approval:\(request.id)"
        case .confirmation(let banner):
            return "confirmation:\(banner.title):\(banner.isApproved)"
        case .extensionAlert(let notice):
            return "extensionAlert:\(notice.id)"
        }
    }

    private func animation(for mode: IslandPresentationMode) -> Animation {
        switch mode {
        case .alertPeek:
            return .spring(response: 0.28, dampingFraction: 0.80)
        case .collapsed, .expanded, .approval, .confirmation, .extensionAlert:
            return .spring(response: 0.36, dampingFraction: 0.78)
        }
    }

    private func shadowColor(for mode: IslandPresentationMode) -> Color {
        switch mode {
        case .collapsed:
            return Color.black.opacity(0.20)
        case .alertPeek:
            return Color.black.opacity(0.26)
        case .expanded, .approval, .confirmation, .extensionAlert:
            return Color.black.opacity(0.32)
        }
    }

    private func glassTintOpacity(for mode: IslandPresentationMode) -> Double {
        switch mode {
        case .collapsed, .alertPeek:
            return 0.18
        case .expanded, .approval, .confirmation, .extensionAlert:
            return 0.24
        }
    }

    private func statusGlassTint(for mode: IslandPresentationMode) -> Color? {
        switch mode {
        case .alertPeek, .approval:
            return IslandPalette.amber.opacity(0.07)
        case .confirmation(let banner):
            return (banner.isApproved ? IslandPalette.emerald : IslandPalette.softRed).opacity(0.08)
        case .extensionAlert(let notice):
            switch notice.style {
            case .completion:
                return IslandPalette.emerald.opacity(0.08)
            case .error:
                return IslandPalette.softRed.opacity(0.09)
            case .warning:
                return IslandPalette.amber.opacity(0.07)
            case .info:
                return notice.priority == .urgent ? IslandPalette.amber.opacity(0.07) : nil
            }
        case .collapsed, .expanded:
            return nil
        }
    }

    private static func usesDefaultGlassBorder(for mode: IslandPresentationMode) -> Bool {
        switch mode {
        case .collapsed, .expanded:
            return true
        case .extensionAlert(let notice):
            return notice.style == .info && notice.priority == .normal
        case .alertPeek, .approval, .confirmation:
            return false
        }
    }

    private func shadowRadius(for mode: IslandPresentationMode) -> CGFloat {
        switch mode {
        case .collapsed:
            return 6
        case .alertPeek:
            return 8
        case .expanded, .approval:
            return 14
        case .confirmation, .extensionAlert:
            return 12
        }
    }

    private func shadowOffsetY(for mode: IslandPresentationMode) -> CGFloat {
        switch mode {
        case .collapsed:
            return 2
        case .alertPeek:
            return 3
        case .expanded, .approval, .confirmation, .extensionAlert:
            return 8
        }
    }

    private func ambientGlowColor(for mode: IslandPresentationMode) -> Color {
        switch mode {
        case .alertPeek, .approval:
            return IslandPalette.amber.opacity(0.20)
        case .confirmation(let banner):
            return (banner.isApproved ? IslandPalette.emerald : IslandPalette.softRed).opacity(0.20)
        case .extensionAlert(let notice):
            switch notice.style {
            case .completion:
                return IslandPalette.emerald.opacity(0.22)
            case .error:
                return IslandPalette.softRed.opacity(0.20)
            case .warning:
                return IslandPalette.amber.opacity(0.18)
            case .info:
                if notice.priority == .urgent {
                    return IslandPalette.amber.opacity(0.18)
                }
                if notice.priority == .high {
                    return IslandPalette.geminiBlue.opacity(0.18)
                }
                return .clear
            }
        case .collapsed, .expanded:
            return .clear
        }
    }

    private func ambientGlowRadius(for mode: IslandPresentationMode) -> CGFloat {
        switch mode {
        case .alertPeek, .approval, .confirmation, .extensionAlert:
            return 10
        case .collapsed, .expanded:
            return 0
        }
    }

    private func borderLineWidth(for mode: IslandPresentationMode) -> CGFloat {
        switch mode {
        case .alertPeek, .approval, .confirmation:
            return 1.15
        case .extensionAlert(let notice):
            switch notice.style {
            case .completion, .error, .warning:
                return 1.1
            case .info:
                return notice.priority != .normal ? 1.05 : 0.95
            }
        case .collapsed, .expanded:
            return 0.95
        }
    }

    static func borderColor(for mode: IslandPresentationMode) -> Color {
        switch mode {
        case .collapsed, .expanded:
            return IslandPalette.normalBorder
        case .alertPeek, .approval:
            return IslandPalette.amberBorder
        case .confirmation(let banner):
            return banner.isApproved ? IslandPalette.approvedBorder : IslandPalette.deniedBorder
        case .extensionAlert(let notice):
            switch notice.style {
            case .completion:
                return IslandPalette.emerald.opacity(0.72)
            case .error:
                return IslandPalette.softRed.opacity(0.72)
            case .warning:
                return IslandPalette.amberBorder
            case .info:
                switch notice.priority {
                case .urgent:
                    return IslandPalette.amberBorder
                case .high:
                    return IslandPalette.highNoticeBorder
                case .normal:
                    return IslandPalette.normalBorder
                }
            }
        }
    }

    static func showsSpecularSheen(for mode: IslandPresentationMode) -> Bool {
        switch mode {
        case .expanded, .approval, .confirmation, .extensionAlert:
            return true
        case .collapsed, .alertPeek:
            return false
        }
    }

    static func earRadius(for style: DisplayAttachmentStyle) -> CGFloat {
        switch style {
        case .notchMerged(let radius):
            return radius
        case .floatingCapsule:
            return 0
        }
    }

    static func topMargin(for style: DisplayAttachmentStyle) -> CGFloat {
        switch style {
        case .notchMerged:
            return 0
        case .floatingCapsule(let margin):
            return margin
        }
    }

    static func isNotchStyle(_ style: DisplayAttachmentStyle) -> Bool {
        if case .notchMerged = style {
            return true
        }
        return false
    }
}
