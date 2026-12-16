import Foundation

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: directory) }
let marker = directory.appendingPathComponent("sleep-override")
let first = UUID()
let second = UUID()
var disabled = false
var failWrite = false

enum TestError: Error { case writeFailed, expectedFailure }

func makeOverride() -> SleepOverride {
    SleepOverride(marker: marker, read: { disabled }, write: {
        if failWrite { throw TestError.writeFailed }
        disabled = $0
    })
}

func expectFailure(_ operation: () throws -> Void) throws {
    do {
        try operation()
        throw TestError.expectedFailure
    } catch TestError.expectedFailure {
        throw TestError.expectedFailure
    } catch {}
}

let active = makeOverride()
try active.recoverIfUnowned()
precondition(!disabled)
try active.acquire(for: first)
precondition(disabled && FileManager.default.fileExists(atPath: marker.path))
try expectFailure { try active.acquire(for: second) }
try expectFailure { try active.release(for: second) }
try active.disconnect(second)
precondition(disabled)

// The system clears the override during an active session. Its owner can reacquire it.
disabled = false
try active.acquire(for: first)
precondition(disabled)
try active.disconnect(first)
precondition(!disabled && !FileManager.default.fileExists(atPath: marker.path))

// Simulate the helper and app both ending while the setting is still on.
try active.acquire(for: first)
let restarted = makeOverride()
failWrite = true
try expectFailure { try restarted.recoverIfUnowned() }
precondition(disabled && FileManager.default.fileExists(atPath: marker.path))
failWrite = false
try restarted.recoverIfUnowned()
precondition(!disabled && !FileManager.default.fileExists(atPath: marker.path))

// A setting we did not write must survive startup, failure to acquire, and disconnect.
disabled = true
try restarted.recoverIfUnowned()
try expectFailure { try restarted.acquire(for: second) }
try restarted.disconnect(second)
precondition(disabled && !FileManager.default.fileExists(atPath: marker.path))

print("Sleep override lifecycle checks passed.")
