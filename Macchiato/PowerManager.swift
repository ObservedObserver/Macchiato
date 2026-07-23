import Foundation
import IOKit.pwr_mgt
import Observation
import OSLog

@MainActor
@Observable
final class PowerManager {
    static let shared = PowerManager()

    private(set) var isActive = false
    private(set) var isChanging = false
    private(set) var lastError: String?

    private var assertionID: IOPMAssertionID = 0
    private let helper = PowerHelperClient.shared
    private let reason = "Macchiato is keeping your Mac awake" as CFString
    private let watchdog = SleepDisabledWatchdog()
    private let watchdogLogger = Logger(
        subsystem: "app.macchiato.Macchiato",
        category: "SleepWatchdog"
    )

    private var watchdogGeneration: UInt64 = 0
    private var reconciliationTask: Task<Void, Never>?
    private var pendingWatchdogTrigger: SleepDisabledWatchdog.Trigger?
    private var watchdogErrorIsDisplayed = false

    private init() {}

    func setActive(_ active: Bool) async {
        active ? await enable() : await disable()
    }

    func openHelperApprovalSettings() {
        helper.openHelperApprovalSettings()
    }

    func enable() async {
        guard !isActive, !isChanging else { return }

        isChanging = true
        lastError = nil
        watchdogErrorIsDisplayed = false

        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &assertionID
        )

        guard result == kIOReturnSuccess else {
            assertionID = 0
            lastError = "Could not create power assertion."
            isChanging = false
            return
        }

        do {
            try await helper.setSleepDisabled(true)
            guard try await helper.isSleepDisabled() else {
                releaseAssertion()
                lastError = "Could not verify lid-closed sleep prevention."
                isChanging = false
                return
            }
            isActive = true
            startWatchdog()
        } catch {
            releaseAssertion()
            lastError = error.localizedDescription
        }

        isChanging = false
    }

    func disable() async {
        guard isActive, !isChanging else { return }

        isChanging = true
        lastError = nil
        watchdogErrorIsDisplayed = false
        await stopWatchdog()

        do {
            try await helper.setSleepDisabled(false)
            guard try await !helper.isSleepDisabled() else {
                lastError = "Could not verify normal sleep restoration."
                startWatchdog()
                isChanging = false
                return
            }
            releaseAssertion()
            isActive = false
        } catch {
            lastError = error.localizedDescription
            startWatchdog()
        }

        isChanging = false
    }

    private func releaseAssertion() {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    private func startWatchdog() {
        guard isActive else { return }

        watchdogGeneration &+= 1
        let generation = watchdogGeneration

        watchdog.start { [weak self] trigger in
            self?.enqueueWatchdogCheck(trigger, generation: generation)
        }
        enqueueWatchdogCheck(.activation, generation: generation)
    }

    private func stopWatchdog() async {
        watchdogGeneration &+= 1
        watchdog.stop()
        pendingWatchdogTrigger = nil

        let activeReconciliation = reconciliationTask
        activeReconciliation?.cancel()
        await activeReconciliation?.value
        reconciliationTask = nil
    }

    private func enqueueWatchdogCheck(
        _ trigger: SleepDisabledWatchdog.Trigger,
        generation: UInt64
    ) {
        guard isActive, watchdog.isRunning, watchdogGeneration == generation else { return }

        if reconciliationTask != nil {
            pendingWatchdogTrigger = trigger
            return
        }

        reconciliationTask = Task { @MainActor [weak self] in
            await self?.runWatchdogChecks(firstTrigger: trigger, generation: generation)
        }
    }

    private func runWatchdogChecks(
        firstTrigger: SleepDisabledWatchdog.Trigger,
        generation: UInt64
    ) async {
        var trigger = firstTrigger

        while isActive, watchdog.isRunning, watchdogGeneration == generation {
            pendingWatchdogTrigger = nil
            await reconcileSleepDisabled(trigger: trigger, generation: generation)

            guard isActive, watchdog.isRunning, watchdogGeneration == generation else { break }

            guard let pendingWatchdogTrigger else { break }
            trigger = pendingWatchdogTrigger
        }

        pendingWatchdogTrigger = nil
        reconciliationTask = nil
    }

    private func reconcileSleepDisabled(
        trigger: SleepDisabledWatchdog.Trigger,
        generation: UInt64
    ) async {
        watchdogLogger.debug(
            "Checking SleepDisabled after trigger=\(trigger.rawValue, privacy: .public)"
        )

        do {
            let outcome = try await SleepDisabledRecovery.repairIfNeeded(
                isStillDesired: { [weak self] in
                    guard let self else { return false }
                    return self.isActive
                        && self.watchdog.isRunning
                        && self.watchdogGeneration == generation
                },
                isSleepDisabled: { [helper] in
                    try await helper.isSleepDisabled()
                },
                setSleepDisabled: { [helper] in
                    try await helper.setSleepDisabled(true)
                }
            )

            switch outcome {
            case .alreadyEnabled:
                break
            case .restored:
                watchdogLogger.notice(
                    "Restored SleepDisabled after trigger=\(trigger.rawValue, privacy: .public)"
                )
            }

            if watchdogErrorIsDisplayed {
                lastError = nil
                watchdogErrorIsDisplayed = false
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled,
                  isActive,
                  watchdog.isRunning,
                  watchdogGeneration == generation else {
                return
            }

            watchdogLogger.error(
                "SleepDisabled reconciliation failed after trigger=\(trigger.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            lastError = "Keep Awake could not restore the system sleep setting: \(error.localizedDescription)"
            watchdogErrorIsDisplayed = true
        }
    }
}
