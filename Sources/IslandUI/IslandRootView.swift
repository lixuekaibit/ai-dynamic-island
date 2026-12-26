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

    @State private var translationViewModel = TranslationViewModel()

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
        let hasPendingApprovals = store.hasAnyPendingOrRetainedApprovals
        let hasParkedLiveApprovals = store.pendingApprovalCount > 0
        let layout = IslandGeometryCalculator.layoutFrame(
            for: mode,
            runningCompanyCount: companyCount,
            screen: displayContext.screenMetrics,
            hasWorkingAgent: store.hasWorkingAgent,
            hasPendingApprovals: hasPendingApprovals,
            expandedHeight: store.preferredExpandedHeight,
            hasUnhandledReminders: store.hasUnhandledReminders
        )
        let centerReminder = store.centerReminderNotice
        let earRadius = Self.earRadius(for: layout.attachmentStyle)
        let topMargin = Self.topMargin(for: layout.attachmentStyle)
        let isNotch = earRadius > 0 || Self.isNotchStyle(layout.attachmentStyle)
        let borderColor = Self.borderColor(
            for: mode,
            hasParkedLiveApprovals: hasParkedLiveApprovals,
            centerReminder: centerReminder
        )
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
                // Deep obsidian-navy layered gradient silhouette inspired by Reference Image 1
                ZStack {
                    FrostedGlassBackdrop(
                        material: .hudWindow,
                        blendingMode: .behindWindow,
                        appearanceName: .vibrantDark
                    )
                    .opacity(0.45)

                    // Primary deep-sea navy vertical gradient (#0C111A -> #080B16 -> #05060E)
                    IslandPalette.panelBaseGradient
                        .opacity(panelGradientOpacity(for: mode))

                    // Top-right cool cyan-blue radial aura (matching Reference Image 1's SSL Active glow)
                    RadialGradient(
                        stops: [
                            .init(color: IslandPalette.panelTopRightGlowCore.opacity(showSpecular ? 0.34 : 0.22), location: 0.0),
                            .init(color: IslandPalette.panelTopRightGlowMid.opacity(showSpecular ? 0.28 : 0.16), location: 0.42),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.78, y: 0.16),
                        startRadius: 4,
                        endRadius: showSpecular ? 190 : 120
                    )

                    // Subtle top-left sapphire ambient depth
                    RadialGradient(
                        stops: [
                            .init(color: IslandPalette.panelTopLeftGlow.opacity(showSpecular ? 0.22 : 0.14), location: 0.0),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.16, y: 0.14),
                        startRadius: 2,
                        endRadius: showSpecular ? 140 : 90
                    )

                    // Status-tinted translucent aura during approval / confirmation / alert / reminder
                    if let statusTint = statusGlassTint(
                        for: mode,
                        hasParkedLiveApprovals: hasParkedLiveApprovals,
                        centerReminder: centerReminder
                    ) {
                        statusTint
                    }

                    // Top subtle specular rim highlight
                    LinearGradient(
                        stops: [
                            .init(color: IslandPalette.skyAccent.opacity(showSpecular ? 0.11 : 0.08), location: 0.0),
                            .init(color: Color.white.opacity(showSpecular ? 0.03 : 0.02), location: 0.16),
                            .init(color: Color.clear, location: 0.55),
                            .init(color: IslandPalette.cardBottomGlow.opacity(showSpecular ? 0.08 : 0.04), location: 1.0)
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
                    color: ambientGlowColor(
                        for: mode,
                        hasParkedLiveApprovals: hasParkedLiveApprovals,
                        centerReminder: centerReminder
                    ),
                    radius: ambientGlowRadius(
                        for: mode,
                        hasParkedLiveApprovals: hasParkedLiveApprovals,
                        centerReminder: centerReminder
                    ),
                    x: 0,
                    y: 2
                )
                .overlay {
                    if Self.usesDefaultGlassBorder(
                        for: mode,
                        hasParkedLiveApprovals: hasParkedLiveApprovals,
                        centerReminder: centerReminder
                    ) {
                        strokeShape
                            .stroke(
                                IslandPalette.panelBorderGradient,
                                lineWidth: borderLineWidth(
                                    for: mode,
                                    hasParkedLiveApprovals: hasParkedLiveApprovals,
                                    centerReminder: centerReminder
                                )
                            )
                    } else {
                        strokeShape
                            .stroke(
                                borderColor,
                                lineWidth: borderLineWidth(
                                    for: mode,
                                    hasParkedLiveApprovals: hasParkedLiveApprovals,
                                    centerReminder: centerReminder
                                )
                            )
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
        .animation(animation(for: mode), value: hasParkedLiveApprovals)
        .animation(animation(for: mode), value: store.unhandledNoticeCount)
        .animation(animation(for: mode), value: store.centerReminderNotice?.id)
    }

    @ViewBuilder
    private func contentView(for mode: IslandPresentationMode) -> some View {
        switch mode {
        case .collapsed:
            CollapsedIslandView(
                store: store,
                screenMetrics: displayContext.screenMetrics
            )
        case .alertPeek(let request):
            AlertPeekIslandView(
                request: request,
                queueCount: store.pendingApprovalCount
            ) {
                _ = store.advanceAlertPeekToApproval(requestID: request.id)
            }
        case .expanded(let tab):
            ExpandedDockView(
                store: store,
                activeTab: tab,
                callbacks: callbacks,
                translationViewModel: translationViewModel
            )
        case .approval(let request):
            ApprovalCardView(
                store: store,
                request: request,
                callbacks: callbacks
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

    private func panelGradientOpacity(for mode: IslandPresentationMode) -> Double {
        switch mode {
        case .collapsed, .alertPeek:
            return 0.90
        case .expanded, .approval, .confirmation, .extensionAlert:
            return 0.95
        }
    }

    private func statusGlassTint(
        for mode: IslandPresentationMode,
        hasParkedLiveApprovals: Bool = false,
        centerReminder: ExtensionNotice? = nil
    ) -> Color? {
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
        case .collapsed:
            guard !hasParkedLiveApprovals, let reminder = centerReminder else {
                return nil
            }
            return Self.collapsedReminderAccent(for: reminder).tint
        case .expanded:
            return nil
        }
    }

    private static func usesDefaultGlassBorder(
        for mode: IslandPresentationMode,
        hasParkedLiveApprovals: Bool = false,
        centerReminder: ExtensionNotice? = nil
    ) -> Bool {
        switch mode {
        case .collapsed:
            return !hasParkedLiveApprovals && centerReminder == nil
        case .expanded:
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

    private func ambientGlowColor(
        for mode: IslandPresentationMode,
        hasParkedLiveApprovals: Bool = false,
        centerReminder: ExtensionNotice? = nil
    ) -> Color {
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
        case .collapsed:
            if hasParkedLiveApprovals {
                return IslandPalette.amber.opacity(0.18)
            }
            if let reminder = centerReminder {
                return Self.collapsedReminderAccent(for: reminder).glow
            }
            return IslandPalette.panelTopRightGlowCore.opacity(0.10)
        case .expanded:
            return IslandPalette.panelTopRightGlowCore.opacity(0.22)
        }
    }

    private func ambientGlowRadius(
        for mode: IslandPresentationMode,
        hasParkedLiveApprovals: Bool = false,
        centerReminder: ExtensionNotice? = nil
    ) -> CGFloat {
        switch mode {
        case .alertPeek, .approval, .confirmation, .extensionAlert:
            return 11
        case .expanded:
            return 14
        case .collapsed:
            if hasParkedLiveApprovals {
                return 9
            }
            return centerReminder != nil ? 8 : 6
        }
    }

    private func borderLineWidth(
        for mode: IslandPresentationMode,
        hasParkedLiveApprovals: Bool = false,
        centerReminder: ExtensionNotice? = nil
    ) -> CGFloat {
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
        case .collapsed:
            if hasParkedLiveApprovals {
                return 1.1
            }
            return centerReminder != nil ? 1.02 : 0.95
        case .expanded:
            return 0.95
        }
    }

    static func borderColor(
        for mode: IslandPresentationMode,
        hasParkedLiveApprovals: Bool = false,
        centerReminder: ExtensionNotice? = nil
    ) -> Color {
        switch mode {
        case .collapsed:
            if hasParkedLiveApprovals {
                return IslandPalette.amberBorder
            }
            if let reminder = centerReminder {
                return collapsedReminderAccent(for: reminder).border
            }
            return IslandPalette.normalBorder
        case .expanded:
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

    private static func collapsedReminderAccent(
        for notice: ExtensionNotice
    ) -> (border: Color, glow: Color, tint: Color) {
        if notice.style == .error {
            return (
                border: IslandPalette.softRed.opacity(0.62),
                glow: IslandPalette.softRed.opacity(0.18),
                tint: IslandPalette.softRed.opacity(0.045)
            )
        }
        if notice.style == .warning || notice.priority == .urgent {
            return (
                border: IslandPalette.amber.opacity(0.58),
                glow: IslandPalette.amber.opacity(0.16),
                tint: IslandPalette.amber.opacity(0.04)
            )
        }
        return (
            border: IslandPalette.skyAccent.opacity(0.54),
            glow: IslandPalette.skyAccent.opacity(0.15),
            tint: IslandPalette.skyAccent.opacity(0.032)
        )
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
