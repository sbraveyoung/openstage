import AppKit
import OpenStageSystem
import Foundation

@main
struct OpenStageMain {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--watchdog") {
            let exitCode = WatchdogEntryHandler.run(arguments: arguments)
            if exitCode != 0 {
                Foundation.exit(exitCode)
            }
            return
        }

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}
