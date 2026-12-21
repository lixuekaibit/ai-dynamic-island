import AppKit
import Foundation

@MainActor
public final class UserPresenceMonitor {
    public static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    public static let screenUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")

    public var onUserAway: (() -> Void)?
    public var onUserReturned: (() -> Void)?

    public private(set) var isRunning: Bool = false
    public private(set) var isUserAway: Bool = false

    private let workspaceNotificationCenter: NotificationCenter
    private let distributedNotificationCenter: NotificationCenter
    private nonisolated(unsafe) var workspaceObserverTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var distributedObserverTokens: [NSObjectProtocol] = []
    private var isScreenLocked: Bool = false
    private var isDisplayAsleep: Bool = false

    public init(
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedNotificationCenter: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.distributedNotificationCenter = distributedNotificationCenter
    }

    deinit {
        for token in workspaceObserverTokens {
            workspaceNotificationCenter.removeObserver(token)
        }
        for token in distributedObserverTokens {
            distributedNotificationCenter.removeObserver(token)
        }
    }

    public func start() {
        guard !isRunning else {
            return
        }

        isRunning = true
        registerObservers()
    }

    public func stop() {
        guard isRunning else {
            return
        }

        isRunning = false
        unregisterObservers()
    }

    private func registerObservers() {
        if workspaceObserverTokens.isEmpty {
            let screensSleepToken = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setDisplayAsleep(true)
                }
            }

            let willSleepToken = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setDisplayAsleep(true)
                }
            }

            let screensWakeToken = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setDisplayAsleep(false)
                }
            }

            let didWakeToken = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setDisplayAsleep(false)
                }
            }

            workspaceObserverTokens = [
                screensSleepToken,
                willSleepToken,
                screensWakeToken,
                didWakeToken
            ]
        }

        if distributedObserverTokens.isEmpty {
            let lockToken = distributedNotificationCenter.addObserver(
                forName: Self.screenLockedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setScreenLocked(true)
                }
            }

            let unlockToken = distributedNotificationCenter.addObserver(
                forName: Self.screenUnlockedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setScreenLocked(false)
                }
            }

            distributedObserverTokens = [lockToken, unlockToken]
        }
    }

    private func unregisterObservers() {
        for token in workspaceObserverTokens {
            workspaceNotificationCenter.removeObserver(token)
        }
        workspaceObserverTokens.removeAll()

        for token in distributedObserverTokens {
            distributedNotificationCenter.removeObserver(token)
        }
        distributedObserverTokens.removeAll()
    }

    private func setScreenLocked(_ locked: Bool) {
        isScreenLocked = locked
        updatePresence()
    }

    private func setDisplayAsleep(_ asleep: Bool) {
        isDisplayAsleep = asleep
        updatePresence()
    }

    private func updatePresence() {
        let nextAway = isScreenLocked || isDisplayAsleep
        guard nextAway != isUserAway else {
            return
        }

        isUserAway = nextAway
        if nextAway {
            onUserAway?()
        } else {
            onUserReturned?()
        }
    }
}
