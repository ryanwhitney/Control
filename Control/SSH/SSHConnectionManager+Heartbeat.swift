import Foundation

// MARK: - Heartbeat
/// Adaptive heartbeat: pings on a dedicated channel, speeding up right after
/// user activity and backing off when idle. Failures drive the
/// recovering → connected/lost transitions.
extension SSHConnectionManager {

    func startHeartbeat() {
        // The scene handler pauses the heartbeat on backgrounding and resumes it
        // on foreground — but a connect flow that finishes *while* backgrounded
        // (running under the 30s background task) would re-arm it here. Don't:
        // background QoS throttles the reply path and the timeout watchdog, so
        // pings measure the throttling, not the connection, and healthy
        // connections get dropped. The `.active` handler starts it on return.
        guard lastScenePhaseChange?.to != .background else {
            connectionLog("♡ Skipping heartbeat start while app is backgrounded")
            return
        }
        // A screen asks for this once its first refresh is done, and the
        // connection may have been replaced meanwhile. Pings sent while the
        // new one is still being made would all fail, and count against it.
        guard connectionState == .connected else {
            connectionLog("♡ Skipping heartbeat start while not connected")
            return
        }
        stopHeartbeat()
        consecutiveHeartbeatFailures = 0
        currentHeartbeatInterval = minHeartbeatInterval
        heartbeatTask = Task { [weak self] in
            guard let self else { return }
            await self.performHeartbeat() // immediate first ping
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(self.currentHeartbeatInterval * 1_000_000_000))
                if Task.isCancelled { break }
                await self.performHeartbeat()
                // Fast pings right after activity; otherwise gradually back off.
                let recentlyActive = Date().timeIntervalSince(self.lastActivityAt) < 3
                self.currentHeartbeatInterval = recentlyActive
                    ? self.minHeartbeatInterval
                    : min(self.currentHeartbeatInterval + 1, self.maxHeartbeatInterval)
            }
        }
        connectionLog("♡ Heartbeat started (interval \(minHeartbeatInterval)s -> \(maxHeartbeatInterval)s)")

        recoveryDeadline = nil
    }

    func stopHeartbeat() {
        // Invalidate in-flight pings: their watchdogs/replies captured the old
        // generation and become no-ops (startHeartbeat calls this too, so a
        // restart also orphans the previous heartbeat's pings).
        heartbeatGeneration &+= 1
        heartbeatTask?.cancel()
        heartbeatTask = nil
        connectionLog("⛔︎ Heartbeat stopped")
        recoveryDeadline = nil
    }

    private func performHeartbeat() async {
        let hbId = heartbeatCounter
        heartbeatCounter &+= 1
        let idString = ScriptTokens.heartbeat(hbId)
        let script = "return \"\(idString)\""
        let sendTime = Date()
        let generation = heartbeatGeneration
        var completed = false

        // Timeout watchdog
        let timeoutTask = DispatchWorkItem { [weak self] in
            guard let self, !completed, self.heartbeatGeneration == generation else { return }
            completed = true
            self.handleHeartbeatFailure(reason: "timeout waiting > \(heartbeatReplyTimeout)s for \(idString)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + heartbeatReplyTimeout, execute: timeoutTask)

        self.client.executeCommandOnDedicatedChannel("heartbeat", script, description: "heartbeat-\(idString)") { [weak self] result in
            // Hop to the MainActor before touching anything: this callback
            // arrives on a transport thread, while `completed` and the
            // handle… methods (which publish connectionState to SwiftUI) are
            // main-thread state. The watchdog above runs on the main queue, so
            // both writers of `completed` are now serialized.
            Task { @MainActor [weak self] in
                guard let self, !completed, self.heartbeatGeneration == generation else { return }
                completed = true
                timeoutTask.cancel()

                switch result {
                case .success(let output):
                    if output.contains(idString) {
                        self.handleHeartbeatSuccess(rtt: Date().timeIntervalSince(sendTime), id: idString)
                    } else {
                        let preview = output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)
                        self.handleHeartbeatFailure(reason: "mismatched reply for \(idString): '\(preview)'")
                    }
                case .failure(let error):
                    self.handleHeartbeatFailure(reason: error.localizedDescription)
                }
            }
        }
    }

    private func handleHeartbeatSuccess(rtt: TimeInterval, id: String) {
        consecutiveHeartbeatFailures = 0
        connectionEverResponded = true
        // A stable heartbeat means any reconnect that got us here has settled;
        // clear the flap budget so future drops get a fresh set of retries.
        consecutiveReconnects = 0
        if connectionState == .recovering {
            connectionState = .connected
            connectionLog("✅ Recovery complete – connection restored (\(String(format: "%.0f", rtt*1000)) ms)")
        } else {
            connectionLog("♡ Heartbeat OK (\(id), \(String(format: "%.0f", rtt*1000)) ms)")
        }
        recoveryDeadline = nil
    }

    /// A command round-tripped successfully on the current connection. That's
    /// liveness evidence equal to a heartbeat echo: it shows the transport
    /// works (so a busy Mac starving ping echoes while serving commands is
    /// never taken for one where Fast doesn't) and credits any in-progress
    /// recovery, the same way `handleHeartbeatSuccess` does. Nonisolated so
    /// transport-thread completion callbacks can call it directly.
    nonisolated func noteCommandResponded() {
        Task { @MainActor [weak self] in
            self?.creditCommandReply()
        }
    }

    func creditCommandReply() {
        connectionEverResponded = true
        consecutiveReconnects = 0
        if consecutiveHeartbeatFailures > 0 {
            consecutiveHeartbeatFailures = 0
            recoveryDeadline = nil
            connectionLog("♡ Command reply while heartbeat lagging — counting as liveness")
        }
        if connectionState == .recovering {
            connectionState = .connected
            connectionLog("✅ Recovery confirmed by command reply")
        }
    }

    /// A reply that came by a channel of its own, apart from the interactive
    /// ones Fast runs its commands on: a line from the pointer stream, or a
    /// one-off command. Those can work on a Mac whose interactive channels
    /// don't, so it shows a connection that has already answered is still
    /// alive, but says nothing for one that never has.
    nonisolated func noteSideChannelResponded() {
        Task { @MainActor [weak self] in
            guard let self, self.connectionEverResponded else { return }
            self.creditCommandReply()
        }
    }

    /// A one-off command was answered. Compatibility runs every command that
    /// way, so there it counts as any other reply does.
    nonisolated func noteOneOffResponded() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.activeConnectionMethod == .compatibility || self.connectionEverResponded {
                self.creditCommandReply()
            }
        }
    }

    private func handleHeartbeatFailure(reason: String) {
        // Silence on a Fast connection that has never answered is the check's
        // to judge: it can tell a Mac where Fast doesn't work from a lost
        // connection, which this can't.
        guard !isCheckingFast else {
            connectionLog("♡ Heartbeat unanswered while Fast is being checked: \(reason)")
            return
        }
        consecutiveHeartbeatFailures += 1
        connectionLog("⚠️ Heartbeat failure (#\(consecutiveHeartbeatFailures)): \(reason)")
        if consecutiveHeartbeatFailures == 1 {
            connectionState = .recovering
            recoveryDeadline = Date().addingTimeInterval(2)
            // Re-ping faster than the idle cadence so Compatibility (2s floor)
            // still gets more than one self-heal attempt inside the window;
            // 1s stays above LAN RTTs, so recovery pings don't overlap.
            currentHeartbeatInterval = min(minHeartbeatInterval, 1)
            connectionLog("🛠️ Entering recovering state – monitoring for 2s")
        } else {
            let shouldDrop = consecutiveHeartbeatFailures >= maxHeartbeatFailures && (recoveryDeadline.map { Date() >= $0 } ?? false)
            if shouldDrop {
                connectionLog("🚨 Recovery failed – treating as connection loss")
                handleConnectionLost()
                stopHeartbeat()
            }
        }
    }
}
