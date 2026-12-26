import AppKit
import CoreGraphics
import Foundation
import IslandCore
import Observation
import SwiftUI

public enum DisplaySelectionMode: String, CaseIterable, Sendable {
    case automatic
    case mainDisplay
    case externalPreferred
}

@MainActor
public final class NotchPanelController {
    public static let canvasSize = CGSize(width: 520, height: 430)

    public let store: IslandStore
    public let callbacks: IslandActionCallbacks
    public private(set) var displayMode: DisplaySelectionMode = .automatic
    public private(set) var isVisible: Bool = false

    private let displayContext: IslandDisplayContext
    private var panel: IslandPanel?
    private var hostingView: PassThroughHostingView<IslandRootView>?
    private var isObservingState: Bool = false
    nonisolated(unsafe) private var screenParametersObserver: NSObjectProtocol?
    nonisolated(unsafe) private var globalEventMonitor: Any?
    nonisolated(unsafe) private var localEventMonitor: Any?

    public init(
        store: IslandStore,
        callbacks: IslandActionCallbacks = IslandActionCallbacks(),
        displayMode: DisplaySelectionMode = .automatic
    ) {
        self.store = store
        self.callbacks = callbacks
        self.displayMode = displayMode

        let initialMetrics = Self.resolveMetrics(for: displayMode)
        self.displayContext = IslandDisplayContext(screenMetrics: initialMetrics)

        self.screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reposition()
            }
        }
    }

    deinit {
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func show() {
        ensurePanelCreated()
        reposition()
        installEventMonitorsIfNeeded()
        startObservingStateIfNeeded()
        syncKeyFocusHandling()
        syncMouseEventHandling()
        panel?.orderFrontRegardless()
        isVisible = true
    }

    public func hide() {
        isObservingState = false
        removeEventMonitors()
        panel?.allowsKeyFocus = false
        panel?.resignKey()
        panel?.ignoresMouseEvents = true
        store.setExtensionAlertHovered(false)
        store.setApprovalCardHovered(false)
        panel?.orderOut(nil)
        isVisible = false
    }

    public func setDisplayMode(_ mode: DisplaySelectionMode) {
        displayMode = mode
        reposition()
    }

    public func reposition() {
        guard let screen = Self.selectScreen(for: displayMode) else {
            return
        }
        let metrics = Self.screenMetrics(for: screen)
        displayContext.screenMetrics = metrics

        guard let panel else { return }
        let frame = Self.panelFrame(for: metrics.frame)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        syncKeyFocusHandling()
        syncMouseEventHandling()
    }

    public static func screenMetrics(for screen: NSScreen) -> ScreenMetrics {
        let safeTop = screen.safeAreaInsets.top
        let leftWidth = screen.auxiliaryTopLeftArea?.width ?? 0
        let rightWidth = screen.auxiliaryTopRightArea?.width ?? 0
        return ScreenMetrics(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: safeTop,
            auxiliaryTopLeftWidth: leftWidth,
            auxiliaryTopRightWidth: rightWidth,
            backingScaleFactor: screen.backingScaleFactor
        )
    }

    public static func selectScreen(for mode: DisplaySelectionMode) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            return NSScreen.main
        }

        switch mode {
        case .automatic:
            if let notchScreen = screens.first(where: { screenMetrics(for: $0).hasPhysicalNotch }) {
                return notchScreen
            }
            return NSScreen.main ?? screens.first
        case .mainDisplay:
            return NSScreen.main ?? screens.first
        case .externalPreferred:
            if let external = screens.first(where: { !screenMetrics(for: $0).hasPhysicalNotch }) {
                return external
            }
            return NSScreen.main ?? screens.first
        }
    }

    private static func resolveMetrics(for mode: DisplaySelectionMode) -> ScreenMetrics {
        if let screen = selectScreen(for: mode) {
            return screenMetrics(for: screen)
        }
        return IslandDisplayContext.defaultFallback
    }

    private static func panelFrame(for screenFrame: CGRect) -> CGRect {
        let width = canvasSize.width
        let height = canvasSize.height
        let originX = (screenFrame.midX - width / 2).rounded()
        let originY = (screenFrame.maxY - height).rounded()
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    private func ensurePanelCreated() {
        if panel != nil {
            return
        }

        let initialFrame = Self.panelFrame(for: displayContext.screenMetrics.frame)
        let newPanel = IslandPanel(contentRect: initialFrame)

        let rootView = IslandRootView(
            store: store,
            callbacks: callbacks,
            displayContext: displayContext
        )

        let host = PassThroughHostingView(rootView: rootView)
        host.safeAreaRegions = []
        host.frame = CGRect(origin: .zero, size: Self.canvasSize)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.hitRectProvider = { [weak self, weak host] in
            guard let self, let host else { return .zero }
            return self.activeHitRect(in: host.bounds, isFlipped: host.isFlipped)
        }

        newPanel.contentView = host
        self.hostingView = host
        self.panel = newPanel
    }

    private func currentLayoutFrame() -> IslandLayoutFrame {
        IslandGeometryCalculator.layoutFrame(
            for: store.presentationMode,
            runningCompanyCount: store.collapsedRunningCompanies.count,
            screen: displayContext.screenMetrics,
            hasWorkingAgent: store.hasWorkingAgent,
            hasPendingApprovals: store.hasAnyPendingOrRetainedApprovals,
            expandedHeight: store.preferredExpandedHeight,
            hasUnhandledReminders: store.hasUnhandledReminders
        )
    }

    private func activeHitRect(in bounds: CGRect, isFlipped: Bool) -> CGRect {
        IslandGeometryCalculator.activeLocalHitRect(
            for: currentLayoutFrame(),
            in: bounds,
            isFlipped: isFlipped
        )
    }

    private func activeScreenRect() -> CGRect {
        guard let panel else { return .zero }
        return IslandGeometryCalculator.activeScreenHitRect(
            for: currentLayoutFrame(),
            panelFrame: panel.frame
        )
    }

    private func startObservingStateIfNeeded() {
        guard !isObservingState else { return }
        isObservingState = true
        observeLayoutChanges()
    }

    private func observeLayoutChanges() {
        guard isObservingState else { return }
        withObservationTracking {
            _ = store.presentationMode
            _ = store.collapsedRunningCompanies.count
            _ = store.hasWorkingAgent
            _ = store.pendingApprovalCount
            _ = store.retainedApprovalCount
            _ = store.unhandledNoticeCount
            _ = store.hasUnhandledReminders
            _ = store.focusedNoticeID
            _ = store.preferredExpandedHeight
            _ = store.visibleAgentTree
            _ = displayContext.screenMetrics
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObservingState else { return }
                self.syncKeyFocusHandling()
                self.syncMouseEventHandling()
                self.observeLayoutChanges()
            }
        }
    }

    private func installEventMonitorsIfNeeded() {
        let pointerMask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDown,
            .leftMouseUp,
            .leftMouseDragged,
            .rightMouseDown,
            .rightMouseUp,
            .rightMouseDragged,
            .otherMouseDragged
        ]

        if globalEventMonitor == nil {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: pointerMask
            ) { [weak self] event in
                let eventType = event.type
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handlePointerEvent(type: eventType, isGlobal: true)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handlePointerEvent(type: eventType, isGlobal: true)
                    }
                }
            }
        }

        if localEventMonitor == nil {
            localEventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: pointerMask
            ) { [weak self] event in
                let eventType = event.type
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handlePointerEvent(type: eventType, isGlobal: false)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handlePointerEvent(type: eventType, isGlobal: false)
                    }
                }
                return event
            }
        }
    }

    private func removeEventMonitors() {
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func handlePointerEvent(type: NSEvent.EventType, isGlobal: Bool) {
        switch type {
        case .leftMouseDown, .rightMouseDown:
            if isGlobal || !activeScreenRect().contains(NSEvent.mouseLocation) {
                handleOutsideMouseDown()
            } else {
                syncKeyFocusHandling()
            }
            syncMouseEventHandling()
        case .leftMouseUp:
            let remainingButtons = NSEvent.pressedMouseButtons & ~1
            if isGlobal {
                syncMouseEventHandling(pressedMouseButtons: remainingButtons)
            } else {
                // Allow AppKit to finish delivering mouseUp to buttons before toggling pass-through.
                DispatchQueue.main.async { [weak self] in
                    self?.syncMouseEventHandling(pressedMouseButtons: remainingButtons)
                }
            }
        case .rightMouseUp:
            let remainingButtons = NSEvent.pressedMouseButtons & ~2
            if isGlobal {
                syncMouseEventHandling(pressedMouseButtons: remainingButtons)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.syncMouseEventHandling(pressedMouseButtons: remainingButtons)
                }
            }
        case .mouseMoved:
            syncMouseEventHandling(pressedMouseButtons: 0)
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            syncMouseEventHandling()
        default:
            syncMouseEventHandling()
        }
    }

    private func syncKeyFocusHandling() {
        guard let panel else { return }
        let needsKeyboardInput: Bool
        if case .expanded(.translate) = store.presentationMode {
            needsKeyboardInput = true
        } else {
            needsKeyboardInput = false
        }

        if panel.allowsKeyFocus != needsKeyboardInput {
            panel.allowsKeyFocus = needsKeyboardInput
        }
        if needsKeyboardInput {
            if !panel.isKeyWindow {
                panel.makeKey()
            }
        } else if panel.isKeyWindow {
            panel.resignKey()
        }
    }

    private func syncMouseEventHandling(
        mouseLocation: CGPoint = NSEvent.mouseLocation,
        pressedMouseButtons: Int = NSEvent.pressedMouseButtons
    ) {
        guard let panel else { return }
        let shouldIgnore = IslandGeometryCalculator.shouldIgnoreMouseEvents(
            mouseLocation: mouseLocation,
            activeScreenRect: activeScreenRect(),
            currentlyIgnoringMouseEvents: panel.ignoresMouseEvents,
            pressedMouseButtons: pressedMouseButtons
        )
        if panel.ignoresMouseEvents != shouldIgnore {
            panel.ignoresMouseEvents = shouldIgnore
            if shouldIgnore {
                store.setExtensionAlertHovered(false)
                store.setApprovalCardHovered(false)
            }
        }
    }

    private func handleOutsideMouseDown() {
        switch store.presentationMode {
        case .expanded, .extensionAlert:
            let location = NSEvent.mouseLocation
            if !activeScreenRect().contains(location) {
                store.collapse()
            }
        case .collapsed, .alertPeek, .approval, .confirmation:
            return
        }
    }
}

private final class IslandPanel: NSPanel {
    var allowsKeyFocus: Bool = false

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if allowsKeyFocus,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "v":
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) {
                    return true
                }
            case "c":
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) {
                    return true
                }
            case "x":
                if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) {
                    return true
                }
            case "a":
                if NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self) {
                    return true
                }
            case "z":
                if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) {
                    return true
                }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // Prevent AppKit from pushing the panel down below the macOS menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    var hitRectProvider: (() -> CGRect)?

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hitRectProvider else {
            return nil
        }
        let localPoint = superview?.convert(point, to: self) ?? point
        let activeRect = hitRectProvider()
        guard activeRect.contains(localPoint) else {
            return nil
        }
        return super.hitTest(point)
    }
}
