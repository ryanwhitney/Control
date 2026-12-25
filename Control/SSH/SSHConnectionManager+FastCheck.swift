import Foundation

/// How long each step of choosing a Mac's mode waits. Replaceable so tests
/// don't take seconds.
struct FastCheckTiming {
    /// Silence on a new Fast connection before anything else is tried:
    /// several times the slowest first reply measured, 0.9 s.
    var quietBeforeOneOff: TimeInterval = 3
    /// An answer to the one-off command slower than this isn't used.
    var oneOffLimit: TimeInterval = 8
    /// Once the one-off has answered, the interactive channels get this much
    /// longer, or `finalWaitPerOneOffSecond` times what the one-off took if
    /// that is more. A slow Mac is slow at both, so it earns more time.
    var minimumFinalWait: TimeInterval = 3
    var finalWaitPerOneOffSecond: Double = 3
    /// From a Compatibility connect to trying Fast again, so the screen's
    /// first refresh goes ahead of it.
    var testDelay: TimeInterval = 5
    var testLimit: TimeInterval = 15
}

// MARK: - Choosing between Fast and Compatibility
/// Every Mac starts on Fast, and a Mac is moved to Compatibility only when
/// Fast itself is what doesn't work there. A lost connection, a sleeping Mac
/// and a slow one all look the same from a Fast connection that hasn't
/// answered: silence. So silence alone decides nothing. A command run
/// Compatibility's way is sent down the same connection, and only if that one
/// is answered, before the wait and again after it, while the interactive
/// channels stay silent is the Mac moved.
extension SSHConnectionManager {

    /// True while a Fast connection that has never answered is being judged.
    var isCheckingFast: Bool {
        fastCheck != nil && !connectionEverResponded
    }

    /// Starts whichever applies to the connection: the check that Fast works,
    /// or from Compatibility the test of whether it does now.
    func startModeChecks() {
        switch activeConnectionMethod {
        case .streaming: startFastCheck()
        case .compatibility: startFastTestIfDue()
        case nil: break
        }
    }

    func cancelModeChecks() {
        fastCheck?.cancel()
        fastCheck = nil
        fastTest?.cancel()
        fastTest = nil
    }

    /// The user asked for Fast on the connected Mac, from its controls.
    func useFastOnConnectedMac() {
        guard let host = currentCredentials?.host else { return }
        modeStore.setUsesCompatibility(false, byUserFor: host)
        reconnectForModeChange()
    }

    // MARK: Fast connections

    private func startFastCheck() {
        guard fastCheck == nil, connectionState == .connected, !connectionEverResponded,
              lastScenePhaseChange?.to != .background else { return }
        let serial = connectionSerial
        fastCheck = Task { [weak self] in
            guard let self else { return }
            let needsCompatibility = await self.onlyFastIsSilent(serial: serial)
            // Cancelled means replaced or no longer wanted: nothing to tidy.
            guard !Task.isCancelled else { return }
            self.fastCheck = nil
            guard needsCompatibility, !self.connectionEverResponded, self.connectionSerial == serial,
                  self.connectionState == .connected, let host = self.currentCredentials?.host else { return }
            self.modeStore.recordFastUnanswered(
                for: host,
                appVersion: self.appVersion,
                macOSVersion: self.knownMacOSVersion(of: host)
            )
            self.compatibilityNoticeHost = host
            self.reconnectForModeChange()
        }
    }

    /// Whether this connection shows a Mac where Fast is what doesn't work.
    private func onlyFastIsSilent(serial: UInt64) async -> Bool {
        let timing = fastCheckTiming
        let client = self.client
        let command = "return \"\(ScriptTokens.healthCheck())\""
        let answered: (Result<String, Error>) -> Void = { [weak self] result in
            guard case .success = result else { return }
            Task { @MainActor [weak self] in
                guard let self, self.connectionSerial == serial else { return }
                self.creditCommandReply()
            }
        }

        // Sent by the manager so the proof doesn't wait on whichever screen
        // is showing to run a command of its own.
        client.executeCommandOnDedicatedChannel("heartbeat", command, description: "Fast check", completion: answered)
        if await interactiveChannelAnswers(within: timing.quietBeforeOneOff) { return false }
        guard !Task.isCancelled else { return false }

        connectionLog("Fast check: no reply in \(timing.quietBeforeOneOff)s, trying a one-off command and a second channel")
        // A second channel, in case the first alone is stuck.
        client.executeCommandOnFreshInteractiveChannel(command, completion: answered)
        let firstOneOff = await compatibilityReplyTime(on: client, limit: timing.oneOffLimit)
        guard !Task.isCancelled else { return false }
        guard let oneOff = firstOneOff else {
            // The connection or the Mac, then, and Compatibility would fare
            // no better.
            connectionLog("Fast check: the one-off command wasn't answered either, so the mode stays")
            return false
        }

        let finalWait = max(timing.minimumFinalWait, oneOff * timing.finalWaitPerOneOffSecond)
        if await interactiveChannelAnswers(within: finalWait) { return false }
        guard !Task.isCancelled else { return false }

        // Asked again, as the connection could have gone during the wait, and
        // that silences Fast just the same.
        let secondOneOff = await compatibilityReplyTime(on: client, limit: timing.oneOffLimit)
        guard !Task.isCancelled else { return false }
        guard secondOneOff != nil else {
            connectionLog("Fast check: the one-off command stopped being answered, so the mode stays")
            return false
        }
        connectionLog("🩹 Fast check: a one-off command answered in \(String(format: "%.2f", oneOff))s and Fast stayed silent \(String(format: "%.1f", finalWait))s more, so this Mac moves to Compatibility")
        return true
    }

    /// True as soon as an interactive channel has answered on this
    /// connection; false once `seconds` pass without that.
    private func interactiveChannelAnswers(within seconds: TimeInterval) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !connectionEverResponded {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// How long a command run Compatibility's way takes on this connection.
    /// Nil if it isn't answered in time, or with anything but what was asked
    /// for: whatever else is in the reply (text from a shell startup file,
    /// say) would be in every reply on Compatibility too.
    private func compatibilityReplyTime(on client: SSHClientProtocol, limit: TimeInterval) async -> TimeInterval? {
        let token = ScriptTokens.healthCheck()
        let started = ContinuousClock.now
        let reply: String? = await firstResult(within: limit) { finish in
            client.executeCommandAsCompatibility("return \"\(token)\"", description: "Fast check: one-off") { result in
                finish(try? result.get())
            }
        }
        guard reply == token else { return nil }
        return (ContinuousClock.now - started) / .seconds(1)
    }

    // MARK: Compatibility connections

    /// Tries Fast again on a Mac that Control moved to Compatibility itself,
    /// once for each new version of the app or of macOS. The user carries on
    /// in Compatibility meanwhile, and a pass takes effect at the next
    /// connect.
    func startFastTestIfDue() {
        guard fastTest == nil, !hasTestedFastOnThisConnection,
              activeConnectionMethod == .compatibility, connectionState == .connected,
              lastScenePhaseChange?.to != .background,
              let host = currentCredentials?.host,
              let macOS = knownMacOSVersion(of: host) else { return }
        guard modeStore.isFastTestDue(for: host, appVersion: appVersion, macOSVersion: macOS) else {
            modeStore.noteMacOSVersion(macOS, for: host)
            return
        }
        let serial = connectionSerial
        fastTest = Task { [weak self] in
            guard let self else { return }
            let passed = await self.fastAnswersNow(serial: serial)
            // Cancelled means replaced or no longer wanted: nothing to tidy.
            guard !Task.isCancelled else { return }
            self.fastTest = nil
            guard let passed, self.connectionSerial == serial, self.connectionState == .connected else { return }
            self.hasTestedFastOnThisConnection = true
            self.modeStore.recordFastTest(passed: passed, for: host, appVersion: self.appVersion, macOSVersion: macOS)
            connectionLog(passed
                ? "Fast test: Fast answers on this Mac now, so its next connection uses it"
                : "Fast test: Fast still goes unanswered on this Mac")
        }
    }

    /// Whether an interactive channel answers on this Compatibility
    /// connection; nil if nothing was learned.
    private func fastAnswersNow(serial: UInt64) async -> Bool? {
        let timing = fastCheckTiming
        try? await Task.sleep(for: .seconds(timing.testDelay))
        guard !Task.isCancelled, connectionSerial == serial, connectionState == .connected else { return nil }

        let client = self.client
        let token = ScriptTokens.healthCheck()
        let reply: String? = await firstResult(within: timing.testLimit) { finish in
            client.executeCommandOnFreshInteractiveChannel("return \"\(token)\"") { result in
                finish(try? result.get())
            }
        }
        guard !Task.isCancelled else { return nil }
        if reply?.contains(token) == true { return true }
        // Silence only counts against Fast on a connection that still answers.
        return await compatibilityReplyTime(on: client, limit: timing.oneOffLimit) == nil ? nil : false
    }

    private func knownMacOSVersion(of host: String) -> String? {
        guard macOSVersionHost == HostKeyStore.normalize(host), let version = macOSVersion else { return nil }
        return "\(version.major).\(version.minor).\(version.patch)"
    }

    /// What `start` hands to `finish`, or nil if `seconds` pass or the task is
    /// cancelled first. Whichever comes later is dropped.
    private func firstResult<T: Sendable>(
        within seconds: TimeInterval,
        _ start: (@escaping @Sendable (T?) -> Void) -> Void
    ) async -> T? {
        let first = FirstResult<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard first.wait(continuation, for: seconds) else { return }
                start { first.finish($0) }
            }
        } onCancel: {
            first.finish(nil)
        }
    }
}

/// Resumes a continuation once, from whichever thread gets there first.
private final class FirstResult<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var isFinished = false
    private var continuation: CheckedContinuation<T?, Never>?
    private var timeout: Task<Void, Never>?

    /// False, with the continuation already resumed, if the task was
    /// cancelled before the wait began.
    func wait(_ continuation: CheckedContinuation<T?, Never>, for seconds: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else {
            continuation.resume(returning: nil)
            return false
        }
        self.continuation = continuation
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.finish(nil)
        }
        return true
    }

    func finish(_ value: T?) {
        lock.lock()
        isFinished = true
        let waiting = continuation
        continuation = nil
        let timeout = timeout
        self.timeout = nil
        lock.unlock()
        timeout?.cancel()
        waiting?.resume(returning: value)
    }
}
