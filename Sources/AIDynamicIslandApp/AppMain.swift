import AppKit
import Foundation
import IslandCore

@MainActor
final class AIDynamicIslandAppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = Array(CommandLine.arguments.dropFirst())
        let demoMode = args.contains("--demo")
        let socketPath = Self.parseOption("--socket", from: args) ?? IslandPaths.defaultSocketPath

        let coordinator = AppCoordinator(
            socketPath: socketPath,
            launchInDemoMode: demoMode
        )
        self.coordinator = coordinator
        coordinator.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }

    private static func parseOption(_ flag: String, from args: [String]) -> String? {
        for (idx, arg) in args.enumerated() {
            if arg == flag, idx + 1 < args.count {
                return args[idx + 1]
            }
            if arg.hasPrefix("\(flag)=") {
                return String(arg.dropFirst(flag.count + 1))
            }
        }
        return nil
    }
}

@main
@MainActor
struct AIDynamicIslandMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AIDynamicIslandAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
