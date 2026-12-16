import Foundation
import OSLog

private final class PowerHelperSession: NSObject, PowerHelperProtocol {
    private let helper: PowerHelperDelegate
    private let id = UUID()
    private var disconnected = false

    init(helper: PowerHelperDelegate) {
        self.helper = helper
    }

    func setSleepDisabled(_ disabled: Bool, withReply reply: @escaping (Bool, String?) -> Void) {
        helper.enqueue {
            guard !self.disconnected else {
                reply(false, "The Macchiato connection ended.")
                return
            }
            do {
                try self.helper.setSleepDisabled(disabled, for: self.id)
                reply(true, nil)
            } catch {
                self.helper.recoverIfUnowned()
                reply(false, error.localizedDescription)
            }
        }
    }

    func getSleepDisabled(withReply reply: @escaping (Bool, String?) -> Void) {
        helper.enqueue {
            do {
                reply(try PowerHelperDelegate.readSleepDisabled(), nil)
            } catch {
                reply(false, error.localizedDescription)
            }
        }
    }

    func disconnect() {
        helper.enqueue {
            self.disconnected = true
            self.helper.disconnect(self.id)
        }
    }
}

private final class PowerHelperDelegate: NSObject, NSXPCListenerDelegate {
    private let queue = DispatchQueue(label: "app.macchiato.Macchiato.PowerHelper")
    private let logger = Logger(subsystem: "app.macchiato.Macchiato.PowerHelper", category: "SleepOverride")
    private var recoveryPending = false
    private let sleepOverride = SleepOverride(
        marker: URL(fileURLWithPath: "/private/var/db/app.macchiato.Macchiato.sleep-override"),
        read: PowerHelperDelegate.readSleepDisabled,
        write: PowerHelperDelegate.writeSleepDisabled
    )

    func enqueue(_ operation: @escaping @Sendable () -> Void) {
        queue.async(execute: operation)
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = PowerHelperSession(helper: self)
        connection.exportedInterface = NSXPCInterface(with: PowerHelperProtocol.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.disconnect() }
        connection.resume()
        return true
    }

    func setSleepDisabled(_ disabled: Bool, for client: UUID) throws {
        if disabled {
            try sleepOverride.acquire(for: client)
        } else {
            try sleepOverride.release(for: client)
        }
    }

    func disconnect(_ client: UUID) {
        do {
            try sleepOverride.disconnect(client)
        } catch {
            scheduleRecovery(after: error)
        }
    }

    func recoverIfUnowned() {
        do {
            try sleepOverride.recoverIfUnowned()
        } catch {
            scheduleRecovery(after: error)
        }
    }

    private func scheduleRecovery(after error: Error) {
        logger.error("Could not restore sleep: \(error.localizedDescription, privacy: .public)")
        guard !recoveryPending else { return }
        recoveryPending = true
        queue.asyncAfter(deadline: .now() + 15) {
            self.recoveryPending = false
            self.recoverIfUnowned()
        }
    }

    static func readSleepDisabled() throws -> Bool {
        let output = try runProcess(executable: "/usr/bin/pmset", arguments: ["-g", "live"])
        return output.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
    }

    private static func writeSleepDisabled(_ disabled: Bool) throws {
        _ = try runProcess(executable: "/usr/bin/pmset", arguments: ["-a", "disablesleep", disabled ? "1" : "0"])
    }

    private static func runProcess(executable: String, arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output

        try process.run()
        process.waitUntilExit()

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let message = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard process.terminationStatus == 0 else {
            throw PowerHelperError.commandFailed(message)
        }

        return message
    }
}

private enum PowerHelperError: LocalizedError {
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let message):
            return message.isEmpty ? "pmset failed." : message
        }
    }
}

@main
struct PowerHelperMain {
    static func main() {
        let listener = NSXPCListener(machServiceName: PowerHelperConstants.machServiceName)
        let delegate = PowerHelperDelegate()
#if !DEBUG
        listener.setConnectionCodeSigningRequirement(PowerHelperConstants.appCodeSigningRequirement)
#endif
        listener.delegate = delegate
        delegate.enqueue { delegate.recoverIfUnowned() }
        listener.resume()

        withExtendedLifetime((listener, delegate)) {
            RunLoop.main.run()
        }
    }
}
