import AppKit
import Darwin
import OpenStageSystem
import Foundation

@main
struct OpenStageMain {
    private final class SignalHandlerState: @unchecked Sendable {
        var terminationRequested = false
        var sources: [DispatchSourceSignal] = []
    }

    private static let signalState = SignalHandlerState()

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
        if arguments.contains("--cli") {
            let exitCode = OpenStageCLIEntryHandler.run(arguments: arguments)
            Foundation.exit(exitCode)
        }
        if arguments.contains("--mcp") {
            let exitCode = OpenStageMCPEntryHandler.run(arguments: arguments)
            Foundation.exit(exitCode)
        }

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        installTerminationSignalHandlers(application: application, delegate: delegate)
        application.run()
    }

    @MainActor
    private static func installTerminationSignalHandlers(
        application: NSApplication,
        delegate: AppDelegate
    ) {
        for sig in [SIGTERM, SIGINT] {
            Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    guard !signalState.terminationRequested else { return }
                    signalState.terminationRequested = true
                    OpenStageLog.app.info("Received termination signal \(sig); shutting down cleanly.")
                    application.terminate(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1500)) {
                        MainActor.assumeIsolated {
                            if !delegate.container.isShutDown {
                                delegate.container.shutdown()
                            }
                            Foundation.exit(0)
                        }
                    }
                }
            }
            source.resume()
            signalState.sources.append(source)
        }
    }
}
