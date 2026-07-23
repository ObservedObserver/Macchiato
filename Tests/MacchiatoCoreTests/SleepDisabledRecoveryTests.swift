import XCTest
@testable import MacchiatoCore

final class SleepDisabledRecoveryTests: XCTestCase {
    @MainActor
    func testAlreadyEnabledDoesNotWrite() async throws {
        var readCount = 0
        var writeCount = 0

        let outcome = try await SleepDisabledRecovery.repairIfNeeded(
            isStillDesired: { true },
            isSleepDisabled: {
                readCount += 1
                return true
            },
            setSleepDisabled: {
                writeCount += 1
            }
        )

        XCTAssertEqual(outcome, .alreadyEnabled)
        XCTAssertEqual(readCount, 1)
        XCTAssertEqual(writeCount, 0)
    }

    @MainActor
    func testDisabledStateIsRestoredAndVerified() async throws {
        var values = [false, true]
        var writeCount = 0

        let outcome = try await SleepDisabledRecovery.repairIfNeeded(
            isStillDesired: { true },
            isSleepDisabled: { values.removeFirst() },
            setSleepDisabled: { writeCount += 1 }
        )

        XCTAssertEqual(outcome, .restored)
        XCTAssertEqual(writeCount, 1)
        XCTAssertTrue(values.isEmpty)
    }

    @MainActor
    func testFailedVerificationThrows() async {
        do {
            _ = try await SleepDisabledRecovery.repairIfNeeded(
                isStillDesired: { true },
                isSleepDisabled: { false },
                setSleepDisabled: {}
            )
            XCTFail("Expected verification failure")
        } catch is SleepDisabledRecoveryError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testCancellationBeforeRepairPreventsWrite() async {
        var desired = true
        var writeCount = 0

        do {
            _ = try await SleepDisabledRecovery.repairIfNeeded(
                isStillDesired: { desired },
                isSleepDisabled: {
                    desired = false
                    return false
                },
                setSleepDisabled: { writeCount += 1 }
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(writeCount, 0)
    }

    @MainActor
    func testCancellationDuringRepairSkipsVerification() async {
        var desired = true
        var readCount = 0

        do {
            _ = try await SleepDisabledRecovery.repairIfNeeded(
                isStillDesired: { desired },
                isSleepDisabled: {
                    readCount += 1
                    return false
                },
                setSleepDisabled: {
                    desired = false
                }
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(readCount, 1)
    }

    @MainActor
    func testStaleReadErrorBecomesCancellation() async {
        enum TestError: Error {
            case failed
        }

        var desired = true

        do {
            _ = try await SleepDisabledRecovery.repairIfNeeded(
                isStillDesired: { desired },
                isSleepDisabled: {
                    desired = false
                    throw TestError.failed
                },
                setSleepDisabled: {}
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
