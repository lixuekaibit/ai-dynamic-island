import AppKit
import Foundation
import IslandCore

@MainActor
public final class WindowFocusActivator {
    public static let preferredTerminalBundleIdentifiers: [String] = [
        "com.mitchellh.ghostty",
        "com.googlecode.iterm2",
        "com.apple.Terminal",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm"
    ]

    public init() {}

    @discardableResult
    public func focus(agent: AgentInstance) -> Bool {
        if let pid = agent.processIdentifier,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           app.activationPolicy == .regular {
            return app.activate()
        }

        if let bundleID = agent.bundleIdentifier,
           let app = bestRunningApplication(bundleIdentifier: bundleID) {
            return app.activate()
        }

        if agent.source == .agyCLI || agent.source == .cliProcess {
            for terminalBundleID in Self.preferredTerminalBundleIdentifiers {
                if let app = bestRunningApplication(bundleIdentifier: terminalBundleID) {
                    return app.activate()
                }
            }
        }

        return false
    }

    private func bestRunningApplication(bundleIdentifier: String) -> NSRunningApplication? {
        let candidates = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }

        return candidates.first(where: { $0.activationPolicy == .regular }) ?? candidates.first
    }
}
