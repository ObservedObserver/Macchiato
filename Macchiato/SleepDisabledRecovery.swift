import Foundation

enum SleepDisabledRecoveryOutcome: Equatable {
    case alreadyEnabled
    case restored
}

enum SleepDisabledRecoveryError: LocalizedError {
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .verificationFailed:
            return "Could not verify lid-closed sleep prevention after restoring it."
        }
    }
}

enum SleepDisabledRecovery {
    @MainActor
    static func repairIfNeeded(
        isStillDesired: () -> Bool,
        isSleepDisabled: () async throws -> Bool,
        setSleepDisabled: () async throws -> Void
    ) async throws -> SleepDisabledRecoveryOutcome {
        try ensureStillDesired(isStillDesired)

        if try await perform(isStillDesired: isStillDesired, operation: isSleepDisabled) {
            return .alreadyEnabled
        }

        try await perform(isStillDesired: isStillDesired, operation: setSleepDisabled)

        guard try await perform(isStillDesired: isStillDesired, operation: isSleepDisabled) else {
            throw SleepDisabledRecoveryError.verificationFailed
        }

        return .restored
    }

    @MainActor
    private static func perform<Value>(
        isStillDesired: () -> Bool,
        operation: () async throws -> Value
    ) async throws -> Value {
        do {
            let value = try await operation()
            try ensureStillDesired(isStillDesired)
            return value
        } catch {
            try ensureStillDesired(isStillDesired)
            throw error
        }
    }

    @MainActor
    private static func ensureStillDesired(_ isStillDesired: () -> Bool) throws {
        guard !Task.isCancelled, isStillDesired() else {
            throw CancellationError()
        }
    }
}
