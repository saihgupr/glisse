import Foundation
import Testing
@testable import GlisseCore

@Suite("ReconnectPolicy")
struct ReconnectPolicyTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func connectedAndPairedResetsState() {
        var policy = ReconnectPolicy()
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0
        ) == .none)
        #expect(policy.disconnectedSince == t0)

        #expect(policy.evaluate(
            connected: true, paired: true, advertising: false,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(5)
        ) == .none)
        #expect(policy.disconnectedSince == nil)
        #expect(policy.advertisingStuckSince == nil)
        #expect(policy.unencryptedSince == nil)
    }

    @Test func advertisingOffResetsAfter10SecondsEvenWhenIdle() {
        var policy = ReconnectPolicy()
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: false,
            userActive: false, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: false,
            userActive: false, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(9)
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: false,
            userActive: false, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(10)
        ) == .resetBoard)
    }

    @Test func advertisingOnEscalatesRestartThenCommandThenReset() {
        var policy = ReconnectPolicy()
        func eval(_ offset: TimeInterval, hasCommand: Bool = true, commandInFlight: Bool = false) -> ReconnectPolicy.Action {
            policy.evaluate(
                connected: false, paired: false, advertising: true,
                userActive: true, hasCommand: hasCommand, commandInFlight: commandInFlight,
                supportsAdvRestart: true, at: t0.addingTimeInterval(offset)
            )
        }

        #expect(eval(0) == .none)
        #expect(eval(14) == .none)
        #expect(eval(15) == .restartAdvertising)
        #expect(eval(20) == .none)
        #expect(eval(30) == .runCommand)
        #expect(eval(32, commandInFlight: true) == .none)
        // First adv restart cooldown is 60s -> eligible again at 75s
        #expect(eval(74) == .none)
        #expect(eval(75) == .restartAdvertising)
        // First command cooldown is 60s -> eligible again at 90s
        #expect(eval(90) == .runCommand)
        // Board reset threshold is 120s
        #expect(eval(119) == .none)
        #expect(eval(120) == .resetBoard)
        // Second board reset waits 120s (adv restart cooldown is 120s from t=75 -> t=195)
        #expect(eval(194, hasCommand: false) == .none)
        #expect(eval(200, hasCommand: false) == .restartAdvertising)
        #expect(eval(240, hasCommand: false) == .resetBoard)
        // Third board reset waits 600s (adv restart cooldown is 300s from t=200 -> t=500)
        #expect(eval(499, hasCommand: false) == .none)
        #expect(eval(800, hasCommand: false) == .restartAdvertising)
        #expect(eval(840, hasCommand: false) == .resetBoard)
        // Fourth board reset waits 900s (adv restart cooldown is 300s from t=800 -> t=1100)
        #expect(eval(1099, hasCommand: false) == .none)
        #expect(eval(1739, hasCommand: false) == .restartAdvertising)
        #expect(eval(1740, hasCommand: false) == .resetBoard)
    }

    @Test func idleDefersRecoveryUntilUserReturns() {
        var policy = ReconnectPolicy()
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: false, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: t0
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: false, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(300)
        ) == .none)
        // As soon as the user returns, prolonged disconnect escalates immediately.
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(301)
        ) == .resetBoard)
    }

    @Test func unencryptedConnectionResetsAfter15Seconds() {
        var policy = ReconnectPolicy()
        #expect(policy.evaluate(
            connected: true, paired: false, advertising: false,
            userActive: false, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0
        ) == .none)
        #expect(policy.evaluate(
            connected: true, paired: false, advertising: false,
            userActive: false, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(14)
        ) == .none)
        #expect(policy.evaluate(
            connected: true, paired: false, advertising: false,
            userActive: false, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(15)
        ) == .resetBoard)
    }

    @Test func legacyFirmwareWithoutAdvRestartStillEscalatesToReset() {
        var policy = ReconnectPolicy()
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: nil,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: false, at: t0
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: nil,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: false, at: t0.addingTimeInterval(15)
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: nil,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: false, at: t0.addingTimeInterval(120)
        ) == .resetBoard)
    }

    @Test func noteBoardResetPreservesResetBackoffAndClearsAdvCounter() {
        var policy = ReconnectPolicy()
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(120)
        ) == .resetBoard)

        policy.noteBoardReset(at: t0.addingTimeInterval(121))
        // After reset, soft adv restart is eligible again at +15s
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(136)
        ) == .restartAdvertising)
        // Board reset backoff stays in effect (soft adv restart still fires at +60s cooldown)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(239)
        ) == .restartAdvertising)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: false, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(241)
        ) == .resetBoard)
    }

    @Test func manualReconnectStartsAFreshCycle() {
        var policy = ReconnectPolicy()
        // Éligible à une relance d'annonce, à une commande et à un reset de carte.
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: t0
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: t0.addingTimeInterval(200)
        ) == .resetBoard)
        // Reconnect demandé à la main : rien de plus pendant les délais, puis le cycle reprend.
        let manual = t0.addingTimeInterval(210)
        policy.noteManualReconnect(at: manual)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: manual.addingTimeInterval(20)
        ) == .none)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: manual.addingTimeInterval(60)
        ) == .runCommand)
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: manual.addingTimeInterval(70)
        ) == .restartAdvertising)
        // Le reset de carte reste soumis au délai déjà consommé avant la demande manuelle.
        #expect(policy.evaluate(
            connected: false, paired: false, advertising: true,
            userActive: true, hasCommand: true, commandInFlight: false,
            supportsAdvRestart: true, at: manual.addingTimeInterval(600)
        ) == .resetBoard)
    }
}
