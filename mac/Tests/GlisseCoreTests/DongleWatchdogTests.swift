import Testing
import Foundation
@testable import GlisseCore

@Suite("Chien de garde du dongle")
struct DongleWatchdogTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func aliveDongleNeedsNothing() {
        var w = DongleWatchdog()
        w.noteOpened(at: t0)
        #expect(w.action(at: t0.addingTimeInterval(3)) == .none)  // démarrage en cours
        w.noteRx(at: t0.addingTimeInterval(3))
        #expect(w.action(at: t0.addingTimeInterval(9)) == .none)  // répond toujours
    }

    @Test func silentDongleReopensThenResets() {
        var w = DongleWatchdog()
        w.noteOpened(at: t0)
        // Silence passé le seuil : d'abord rouvrir le port…
        #expect(w.action(at: t0.addingTimeInterval(8)) == .reopenPort)
        w.noteOpened(at: t0.addingTimeInterval(8))
        // …on laisse le temps de redémarrer, puis reset de la carte si toujours muet…
        #expect(w.action(at: t0.addingTimeInterval(17)) == .none)
        #expect(w.action(at: t0.addingTimeInterval(18)) == .resetBoard)
        w.noteReset(at: t0.addingTimeInterval(18))
        // …et on recommence en alternant.
        #expect(w.action(at: t0.addingTimeInterval(28)) == .reopenPort)
    }

    @Test func receptionResetsEscalation() {
        var w = DongleWatchdog()
        w.noteOpened(at: t0)
        #expect(w.action(at: t0.addingTimeInterval(8)) == .reopenPort)
        w.noteRx(at: t0.addingTimeInterval(9))
        #expect(w.action(at: t0.addingTimeInterval(18)) == .reopenPort)
    }

    @Test func neverOpenedStaysIdle() {
        var w = DongleWatchdog()
        #expect(w.action(at: t0) == .none)
    }

    @Test func longSleepLooksSilentOnWake() {
        var w = DongleWatchdog()
        w.noteOpened(at: t0)
        w.noteRx(at: t0.addingTimeInterval(2))
        // Huit heures plus tard (sommeil du Mac), la première interrogation rouvre le port.
        #expect(w.action(at: t0.addingTimeInterval(8 * 3600)) == .reopenPort)
    }
}
