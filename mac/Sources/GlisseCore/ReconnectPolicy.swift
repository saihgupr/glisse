import Foundation

/// Escalating Bluetooth recovery policy for a single dongle.
///
/// Even when the dongle reports `adv == true`, iPadOS/iOS can stop auto-reconnecting
/// after a dropout (or NimBLE can report advertising active on a stale controller state).
/// This policy restarts BLE advertising first (no USB disruption), runs an optional
/// reconnect command if configured, and escalates to a board reset (keeping bonds).
public struct ReconnectPolicy: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case restartAdvertising
        case runCommand
        case resetBoard
    }

    public var advOffResetDelay: TimeInterval
    public var unencryptedResetDelay: TimeInterval
    public var advRestartDelay: TimeInterval
    public var commandDelay: TimeInterval
    public var boardResetDelay: TimeInterval
    public var advRestartBackoffSchedule: [TimeInterval]
    public var commandBackoffSchedule: [TimeInterval]
    public var boardResetBackoffSchedule: [TimeInterval]

    private(set) public var disconnectedSince: Date?
    private(set) public var advertisingStuckSince: Date?
    private(set) public var unencryptedSince: Date?

    private var lastAdvRestart: Date?
    private var advRestartCount = 0

    private var lastCommandAttempt: Date?
    private var commandCount = 0

    private var lastBoardReset: Date?
    private var boardResetCount = 0

    public init(
        advOffResetDelay: TimeInterval = 10,
        unencryptedResetDelay: TimeInterval = 15,
        advRestartDelay: TimeInterval = 15,
        commandDelay: TimeInterval = 30,
        boardResetDelay: TimeInterval = 120,
        advRestartBackoffSchedule: [TimeInterval] = [60, 120, 300],
        commandBackoffSchedule: [TimeInterval] = [60, 120, 300],
        boardResetBackoffSchedule: [TimeInterval] = [120, 600, 900]
    ) {
        self.advOffResetDelay = advOffResetDelay
        self.unencryptedResetDelay = unencryptedResetDelay
        self.advRestartDelay = advRestartDelay
        self.commandDelay = commandDelay
        self.boardResetDelay = boardResetDelay
        self.advRestartBackoffSchedule = advRestartBackoffSchedule
        self.commandBackoffSchedule = commandBackoffSchedule
        self.boardResetBackoffSchedule = boardResetBackoffSchedule
    }

    public mutating func reset() {
        disconnectedSince = nil
        advertisingStuckSince = nil
        unencryptedSince = nil
        lastAdvRestart = nil
        advRestartCount = 0
        lastCommandAttempt = nil
        commandCount = 0
        lastBoardReset = nil
        boardResetCount = 0
    }

    /// Call on each status poll while a reconnect command is not currently running.
    public mutating func evaluate(
        connected: Bool,
        paired: Bool,
        advertising: Bool?,
        userActive: Bool,
        hasCommand: Bool,
        commandInFlight: Bool,
        supportsAdvRestart: Bool,
        at now: Date
    ) -> Action {
        if connected && paired {
            reset()
            return .none
        }

        if connected && !paired {
            disconnectedSince = nil
            advertisingStuckSince = nil
            if let since = unencryptedSince {
                if now.timeIntervalSince(since) >= unencryptedResetDelay,
                   cooldownElapsed(since: lastBoardReset, schedule: boardResetBackoffSchedule, attempt: boardResetCount, now: now) {
                    lastBoardReset = now
                    boardResetCount += 1
                    unencryptedSince = now
                    return .resetBoard
                }
            } else {
                unencryptedSince = now
            }
            return .none
        }

        // Disconnected
        unencryptedSince = nil
        if disconnectedSince == nil { disconnectedSince = now }
        let downFor = now.timeIntervalSince(disconnectedSince!)

        // Advertising is genuinely off: reset regardless of user activity.
        if advertising == false {
            if let stuckSince = advertisingStuckSince {
                if now.timeIntervalSince(stuckSince) >= advOffResetDelay,
                   cooldownElapsed(since: lastBoardReset, schedule: boardResetBackoffSchedule, attempt: boardResetCount, now: now) {
                    lastBoardReset = now
                    boardResetCount += 1
                    advertisingStuckSince = now
                    disconnectedSince = now
                    return .resetBoard
                }
            } else {
                advertisingStuckSince = now
            }
            return .none
        }

        advertisingStuckSince = nil

        // When advertising appears active (or unknown on older firmware), defer recovery
        // until the user is actually at the Mac so we don't churn while away.
        guard userActive else { return .none }

        // Step 3: escalate to board reset after prolonged disconnect (keeps bonds).
        if downFor >= boardResetDelay,
           cooldownElapsed(since: lastBoardReset, schedule: boardResetBackoffSchedule, attempt: boardResetCount, now: now) {
            lastBoardReset = now
            boardResetCount += 1
            return .resetBoard
        }

        // Step 2: optional external reconnect command (e.g. rc-ipad).
        if hasCommand, !commandInFlight, downFor >= commandDelay,
           cooldownElapsed(since: lastCommandAttempt, schedule: commandBackoffSchedule, attempt: commandCount, now: now) {
            lastCommandAttempt = now
            commandCount += 1
            return .runCommand
        }

        // Step 1: soft restart of BLE advertising (fresh 20 ms burst, zero USB interruption).
        if supportsAdvRestart, downFor >= advRestartDelay,
           cooldownElapsed(since: lastAdvRestart, schedule: advRestartBackoffSchedule, attempt: advRestartCount, now: now) {
            lastAdvRestart = now
            advRestartCount += 1
            return .restartAdvertising
        }

        return .none
    }

    /// Record that a board reset was triggered externally (or via policy), clearing per-boot timers
    /// while preserving `lastBoardReset` / `boardResetCount` backoff.
    public mutating func noteBoardReset(at now: Date) {
        disconnectedSince = now
        advertisingStuckSince = nil
        unencryptedSince = nil
        lastAdvRestart = nil
        advRestartCount = 0
        lastCommandAttempt = nil
        commandCount = 0
        if lastBoardReset == nil {
            lastBoardReset = now
            boardResetCount = 1
        }
    }

    /// Reconnect asked for by hand (menu or Settings): restart a full cycle from now, with the soft
    /// advertising restart and the reconnect command already spent so they are not repeated at once.
    /// The board-reset backoff already consumed is kept.
    public mutating func noteManualReconnect(at now: Date) {
        disconnectedSince = now
        advertisingStuckSince = nil
        unencryptedSince = nil
        lastAdvRestart = now
        advRestartCount = 1
        lastCommandAttempt = now
        commandCount = 1
    }

    private func cooldownElapsed(since last: Date?, schedule: [TimeInterval], attempt: Int, now: Date) -> Bool {
        guard let last else { return true }
        guard !schedule.isEmpty else { return true }
        let idx = min(max(attempt - 1, 0), schedule.count - 1)
        return now.timeIntervalSince(last) >= schedule[idx]
    }
}
