import AppKit
import Darwin
import Dispatch
import Foundation
import IOKit.ps
import OSLog
import notify

@MainActor
final class SleepDisabledWatchdog {
    enum Trigger: String, Sendable {
        case activation
        case powerPreferences
        case wake
        case powerSource
        case fallbackTimer
    }

    struct Configuration {
        var powerPreferencesPath = "/Library/Preferences/com.apple.PowerManagement.plist"
        var fallbackInterval: DispatchTimeInterval = .seconds(60)
        var fallbackLeeway: DispatchTimeInterval = .seconds(6)
        var eventDebounceNanoseconds: UInt64 = 500_000_000
        var wakeDebounceNanoseconds: UInt64 = 1_000_000_000
        var rearmDelayNanoseconds: UInt64 = 250_000_000
        var rearmRetryNanoseconds: UInt64 = 60_000_000_000
        var observesSystemEvents = true
    }

    private let configuration: Configuration
    private let logger = Logger(
        subsystem: "app.macchiato.Macchiato",
        category: "SleepWatchdog"
    )

    private var checkHandler: ((Trigger) -> Void)?
    private var generation: UInt64 = 0
    private(set) var isRunning = false

    private var powerPreferencesSource: DispatchSourceFileSystemObject?
    private var powerPreferencesRearmTask: Task<Void, Never>?
    private var fallbackTimer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?
    private var powerSourceNotificationToken: Int32?
    private var debounceTask: Task<Void, Never>?
    private var didLogWatcherOpenFailure = false

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    func start(onCheck: @escaping (Trigger) -> Void) {
        guard !isRunning else { return }

        isRunning = true
        generation &+= 1
        checkHandler = onCheck

        armPowerPreferencesWatcher(for: generation)
        startFallbackTimer(for: generation)

        if configuration.observesSystemEvents {
            startWakeObserver(for: generation)
            startPowerSourceObserver(for: generation)
        }
    }

    func stop() {
        guard isRunning || checkHandler != nil else { return }

        isRunning = false
        generation &+= 1
        checkHandler = nil

        debounceTask?.cancel()
        debounceTask = nil

        powerPreferencesRearmTask?.cancel()
        powerPreferencesRearmTask = nil

        powerPreferencesSource?.cancel()
        powerPreferencesSource = nil

        fallbackTimer?.cancel()
        fallbackTimer = nil

        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }

        if let powerSourceNotificationToken {
            notify_cancel(powerSourceNotificationToken)
            self.powerSourceNotificationToken = nil
        }
    }

    private func armPowerPreferencesWatcher(for expectedGeneration: UInt64) {
        guard isCurrent(expectedGeneration) else { return }

        powerPreferencesSource?.cancel()
        powerPreferencesSource = nil

        let descriptor = open(configuration.powerPreferencesPath, O_EVTONLY)
        guard descriptor >= 0 else {
            if !didLogWatcherOpenFailure {
                logger.error(
                    "Could not watch power preferences at \(self.configuration.powerPreferencesPath, privacy: .public); errno=\(errno)"
                )
                didLogWatcherOpenFailure = true
            }
            schedulePowerPreferencesRearm(
                for: expectedGeneration,
                after: configuration.rearmRetryNanoseconds
            )
            return
        }

        didLogWatcherOpenFailure = false

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .attrib, .extend, .rename, .delete, .revoke],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.handlePowerPreferencesEvent(for: expectedGeneration)
        }

        source.setCancelHandler {
            close(descriptor)
        }

        powerPreferencesSource = source
        source.resume()
    }

    private func handlePowerPreferencesEvent(for expectedGeneration: UInt64) {
        guard isCurrent(expectedGeneration), let source = powerPreferencesSource else { return }

        let events = source.data
        requestCheck(
            .powerPreferences,
            for: expectedGeneration,
            debounceNanoseconds: configuration.eventDebounceNanoseconds
        )

        if !events.intersection([.rename, .delete, .revoke]).isEmpty {
            powerPreferencesSource?.cancel()
            powerPreferencesSource = nil
            schedulePowerPreferencesRearm(
                for: expectedGeneration,
                after: configuration.rearmDelayNanoseconds
            )
        }
    }

    private func schedulePowerPreferencesRearm(
        for expectedGeneration: UInt64,
        after delayNanoseconds: UInt64
    ) {
        guard isCurrent(expectedGeneration) else { return }

        powerPreferencesRearmTask?.cancel()
        powerPreferencesRearmTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }

            guard let self, self.isCurrent(expectedGeneration) else { return }
            self.armPowerPreferencesWatcher(for: expectedGeneration)
        }
    }

    private func startFallbackTimer(for expectedGeneration: UInt64) {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + configuration.fallbackInterval,
            repeating: configuration.fallbackInterval,
            leeway: configuration.fallbackLeeway
        )
        timer.setEventHandler { [weak self] in
            self?.requestCheck(
                .fallbackTimer,
                for: expectedGeneration,
                debounceNanoseconds: 0
            )
        }
        fallbackTimer = timer
        timer.resume()
    }

    private func startWakeObserver(for expectedGeneration: UInt64) {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.requestCheck(
                    .wake,
                    for: expectedGeneration,
                    debounceNanoseconds: self?.configuration.wakeDebounceNanoseconds ?? 0
                )
            }
        }
    }

    private func startPowerSourceObserver(for expectedGeneration: UInt64) {
        var token: Int32 = 0
        let status = notify_register_dispatch(
            kIOPSNotifyPowerSource,
            &token,
            .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.requestCheck(
                    .powerSource,
                    for: expectedGeneration,
                    debounceNanoseconds: self.configuration.eventDebounceNanoseconds
                )
            }
        }

        guard status == NOTIFY_STATUS_OK else {
            logger.error("Could not register for power-source changes; status=\(status)")
            return
        }

        powerSourceNotificationToken = token
    }

    private func requestCheck(
        _ trigger: Trigger,
        for expectedGeneration: UInt64,
        debounceNanoseconds: UInt64
    ) {
        guard isCurrent(expectedGeneration) else { return }

        if debounceNanoseconds == 0 {
            checkHandler?(trigger)
            return
        }

        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: debounceNanoseconds)
            } catch {
                return
            }

            guard let self, self.isCurrent(expectedGeneration) else { return }
            self.checkHandler?(trigger)
        }
    }

    private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        isRunning && generation == expectedGeneration
    }
}
