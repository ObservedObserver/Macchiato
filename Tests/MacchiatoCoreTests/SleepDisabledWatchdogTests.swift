import Foundation
import XCTest
@testable import MacchiatoCore

final class SleepDisabledWatchdogTests: XCTestCase {
    @MainActor
    func testFileWriteTriggersCheck() async throws {
        let fixture = try WatchdogFixture()
        defer { fixture.cleanup() }

        let event = expectation(description: "Power preferences event")
        let watchdog = SleepDisabledWatchdog(configuration: fixture.configuration)
        watchdog.start { trigger in
            if trigger == .powerPreferences {
                event.fulfill()
            }
        }

        try Data("changed".utf8).write(to: fixture.fileURL)
        await fulfillment(of: [event], timeout: 2)
        watchdog.stop()
    }

    @MainActor
    func testAtomicReplacementRearmsWatcher() async throws {
        let fixture = try WatchdogFixture()
        defer { fixture.cleanup() }

        let events = expectation(description: "Events before and after replacement")
        events.expectedFulfillmentCount = 2

        let watchdog = SleepDisabledWatchdog(configuration: fixture.configuration)
        watchdog.start { trigger in
            if trigger == .powerPreferences {
                events.fulfill()
            }
        }

        let replacementURL = fixture.directoryURL.appendingPathComponent("replacement.plist")
        try Data("replacement".utf8).write(to: replacementURL)
        _ = try FileManager.default.replaceItemAt(fixture.fileURL, withItemAt: replacementURL)

        try await Task.sleep(nanoseconds: 300_000_000)
        try Data("changed-again".utf8).write(to: fixture.fileURL)

        await fulfillment(of: [events], timeout: 3)
        watchdog.stop()
    }

    @MainActor
    func testFallbackTimerTriggersCheck() async throws {
        let fixture = try WatchdogFixture(fallbackInterval: .milliseconds(100))
        defer { fixture.cleanup() }

        let event = expectation(description: "Fallback timer")
        let watchdog = SleepDisabledWatchdog(configuration: fixture.configuration)
        watchdog.start { trigger in
            if trigger == .fallbackTimer {
                event.fulfill()
            }
        }

        await fulfillment(of: [event], timeout: 1)
        watchdog.stop()
    }

    @MainActor
    func testStopPreventsLaterEvents() async throws {
        let fixture = try WatchdogFixture(fallbackInterval: .milliseconds(100))
        defer { fixture.cleanup() }

        let event = expectation(description: "No event after stop")
        event.isInverted = true

        let watchdog = SleepDisabledWatchdog(configuration: fixture.configuration)
        watchdog.start { _ in event.fulfill() }
        watchdog.stop()

        try Data("changed".utf8).write(to: fixture.fileURL)
        await fulfillment(of: [event], timeout: 0.4)
    }
}

@MainActor
private final class WatchdogFixture {
    let directoryURL: URL
    let fileURL: URL
    let configuration: SleepDisabledWatchdog.Configuration

    init(fallbackInterval: DispatchTimeInterval = .seconds(10)) throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        fileURL = directoryURL.appendingPathComponent("com.apple.PowerManagement.plist")

        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try Data("initial".utf8).write(to: fileURL)

        configuration = SleepDisabledWatchdog.Configuration(
            powerPreferencesPath: fileURL.path,
            fallbackInterval: fallbackInterval,
            fallbackLeeway: .milliseconds(10),
            eventDebounceNanoseconds: 50_000_000,
            wakeDebounceNanoseconds: 50_000_000,
            rearmDelayNanoseconds: 50_000_000,
            rearmRetryNanoseconds: 50_000_000,
            observesSystemEvents: false
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directoryURL)
    }
}
