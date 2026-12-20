import AppKit
import CoreGraphics
import Foundation
import IslandCore
import SwiftUI

public enum DisplaySelectionMode: String, CaseIterable, Sendable {
    case automatic
    case mainDisplay
    case externalPreferred
}

@MainActor
public final class NotchPanelController {
    public static let canvasSize = CGSize(width: 520, height: 320)

    public let store: IslandStore
    public let callbacks: IslandActionCallbacks
    public private(set) var displayMode: DisplaySelectionMode = .automatic
    public private(set) var isVisible: Bool = false

    private let displayContext: IslandDisplayContext
    private var panel: IslandPanel?
    private var hostingView: PassThroughHostingView<IslandRootView>?
    nonisolated(unsafe) private var screenParametersObserver: NSObjectProtocol?
    nonisolated(unsafe) private var globalClickMonitor: Any?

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
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func show() {
        ensurePanelCreated()
        reposition()
        installGlobalClickMonitorIfNeeded()
        panel?.orderFrontRegardless()
        isVisible = true
    }

    public func hide() {
        removeGlobalClickMonitor()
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

    private func activeHitRect(in bounds: CGRect, isFlipped: Bool) -> CGRect {
        let layout = IslandGeometryCalculator.layoutFrame(
            for: store.presentationMode,
            runningCompanyCount: store.collapsedRunningCompanies.count,
            screen: displayContext.screenMetrics,
            hasWorkingAgent: store.hasWorkingAgent
        )
        let earRadius = IslandRootView.earRadius(for: layout.attachmentStyle)
        let topMargin = IslandRootView.topMargin(for: layout.attachmentStyle)
        let padX: CGFloat = 6
        let padBottom: CGFloat = 6

        let totalWidth = layout.contentSize.width + earRadius * 2
        let totalHeight = layout.contentSize.height
        let minX = (bounds.width - totalWidth) / 2 - padX
        let minY = isFlipped
            ? topMargin
            : (bounds.height - topMargin - totalHeight - padBottom)

        return CGRect(
            x: minX,
            y: minY,
            width: totalWidth + padX * 2,
            height: totalHeight + padBottom
        )
    }

    private func activeScreenRect() -> CGRect {
        guard let panel else { return .zero }
        let localRect = activeHitRect(in: CGRect(origin: .zero, size: panel.frame.size), isFlipped: false)
        return CGRect(
            x: panel.frame.minX + localRect.minX,
            y: panel.frame.minY + localRect.minY,
            width: localRect.width,
            height: localRect.height
        )
    }

    private func installGlobalClickMonitorIfNeeded() {
        guard globalClickMonitor == nil else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseDown()
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    private func handleGlobalMouseDown() {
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
        ignoresMouseEvents = false
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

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
