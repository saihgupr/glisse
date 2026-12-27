import Testing
@testable import GlisseCore

@Suite("Regroupement des mouvements")
struct MotionCoalescerTests {
    @Test func accumulatesMovesWithoutLosingDeltas() {
        var c = MotionCoalescer()
        #expect(c.isEmpty)
        c.addMove(dx: 3, dy: -2)
        c.addMove(dx: 5, dy: 4)
        c.addMove(dx: -1, dy: 0)
        #expect(c.hasMove)
        #expect(!c.hasScroll)
        #expect(c.drainLines() == ["M 7 2\n"])
        #expect(c.isEmpty)
        #expect(c.drainWirePayload().isEmpty)
    }

    @Test func cancelingMovesEmitNothing() {
        var c = MotionCoalescer()
        c.addMove(dx: 4, dy: -3)
        c.addMove(dx: -4, dy: 3)
        #expect(c.isEmpty)
        #expect(c.drainLines().isEmpty)
    }

    @Test func drainsMoveBeforeScrollInSinglePayload() {
        var c = MotionCoalescer()
        c.addScroll(dz: -1, dh: 2)
        c.addMove(dx: 10, dy: -5)
        c.addScroll(dz: -2, dh: 0)
        #expect(c.drainWirePayload() == "M 10 -5\nS -3 2\n")
        #expect(c.isEmpty)
    }

    @Test func resetDropsPendingDeltas() {
        var c = MotionCoalescer()
        c.addMove(dx: 12, dy: 8)
        c.addScroll(dz: 1, dh: -1)
        c.reset()
        #expect(c.isEmpty)
        #expect(c.drainWirePayload().isEmpty)
    }

    @Test func queueSendsFirstMoveImmediatelyThenCoalescesDuringCooldown() {
        var q = SerialWriteQueue(minMotionIntervalNs: 6_000_000)
        #expect(q.nextStep(nowNs: 1_000_000) == .idle)

        q.enqueueMove(dx: 3, dy: -2)
        #expect(q.nextStep(nowNs: 1_000_000) == .write("M 3 -2\n"))
        #expect(q.nextStep(nowNs: 1_500_000) == .idle)

        // Deux mouvements pendant la fenêtre de 6 ms : attente du reste, puis un seul paquet cumulé.
        q.enqueueMove(dx: 4, dy: 1)
        #expect(q.nextStep(nowNs: 3_000_000) == .wait(4_000_000))
        q.enqueueMove(dx: -1, dy: 5)
        #expect(q.nextStep(nowNs: 6_000_000) == .wait(1_000_000))
        #expect(q.nextStep(nowNs: 7_000_000) == .write("M 3 6\n"))
        #expect(q.nextStep(nowNs: 7_000_000) == .idle)
    }

    @Test func queuePreservesStrictFifoOrderAcrossClickAndPostClickDrag() {
        var q = SerialWriteQueue(minMotionIntervalNs: 6_000_000)
        q.enqueueMove(dx: 10, dy: 0)
        q.enqueueCommand(Wire.buttons(.left), nowNs: 10_000_000)
        q.enqueueMove(dx: 5, dy: 0)

        // Le clic (avec le mouvement précédent replié devant) part strictement avant le glisser qui suit.
        #expect(q.nextStep(nowNs: 10_000_000) == .write("M 10 0\nB 1\n"))
        #expect(q.nextStep(nowNs: 12_000_000) == .wait(4_000_000))
        #expect(q.nextStep(nowNs: 16_000_000) == .write("M 5 0\n"))
        #expect(q.nextStep(nowNs: 16_000_000) == .idle)
    }

    @Test func queueSendsCommandImmediatelyEvenDuringMotionCooldown() {
        var q = SerialWriteQueue(minMotionIntervalNs: 6_000_000)
        q.enqueueMove(dx: 2, dy: 0)
        #expect(q.nextStep(nowNs: 1_000_000) == .write("M 2 0\n"))

        q.enqueueCommand(Wire.buttons(.left), nowNs: 2_000_000)
        #expect(q.nextStep(nowNs: 2_000_000) == .write("B 1\n"))
        #expect(q.nextStep(nowNs: 2_000_000) == .idle)
    }

    @Test func queueResetClearsEverythingAndRestoresImmediateFirstMove() {
        var q = SerialWriteQueue(minMotionIntervalNs: 6_000_000)
        q.enqueueMove(dx: 2, dy: 0)
        #expect(q.nextStep(nowNs: 1_000_000) == .write("M 2 0\n"))
        q.enqueueCommand(Wire.buttons(.left), nowNs: 2_000_000)
        q.enqueueMove(dx: 7, dy: -3)

        q.reset()
        #expect(q.isEmpty)
        #expect(q.nextStep(nowNs: 2_500_000) == .idle)

        q.enqueueMove(dx: 1, dy: 1)
        #expect(q.nextStep(nowNs: 2_500_000) == .write("M 1 1\n"))
    }
}
