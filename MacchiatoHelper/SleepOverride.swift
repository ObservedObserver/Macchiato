import Foundation

/// The helper owns the persistent system setting for the lifetime of one XPC client.
final class SleepOverride {
    private let marker: URL
    private let read: () throws -> Bool
    private let write: (Bool) throws -> Void
    private var owner: UUID?

    init(marker: URL, read: @escaping () throws -> Bool, write: @escaping (Bool) throws -> Void) {
        self.marker = marker
        self.read = read
        self.write = write
    }

    func acquire(for client: UUID) throws {
        if let owner {
            guard owner == client else { throw Failure.inUse }
            try setAndVerify(true)
            return
        }

        try recoverIfUnowned()
        guard try !read() else { throw Failure.alreadyDisabled }

        // Record ownership before changing a setting that survives the helper and a reboot.
        try Data().write(to: marker, options: .atomic)
        try setAndVerify(true)
        owner = client
    }

    func release(for client: UUID) throws {
        if let owner, owner != client { throw Failure.inUse }
        self.owner = nil
        try recoverIfUnowned()
    }

    func disconnect(_ client: UUID) throws {
        guard owner == client else { return }
        try release(for: client)
    }

    func recoverIfUnowned() throws {
        guard owner == nil else { return }
        do {
            _ = try Data(contentsOf: marker)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        }

        try setAndVerify(false)
        try FileManager.default.removeItem(at: marker)
    }

    private func setAndVerify(_ disabled: Bool) throws {
        if try read() != disabled {
            try write(disabled)
        }
        guard try read() == disabled else { throw Failure.verification }
    }

    private enum Failure: LocalizedError {
        case inUse, alreadyDisabled, verification

        var errorDescription: String? {
            switch self {
            case .inUse:
                return "Keep Awake is already active in another Macchiato session."
            case .alreadyDisabled:
                return "System sleep was already disabled. Restore normal sleep in Terminal with sudo pmset -a disablesleep 0, then try again."
            case .verification:
                return "Could not verify the system sleep setting."
            }
        }
    }
}
