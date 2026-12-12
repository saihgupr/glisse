import Testing
import CoreGraphics
@testable import GlisseCore

@Suite("Passage du bord")
struct EdgeGuardTests {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)

    @Test func crossesAfterEnoughPushAgainstTheRightEdge() {
        var guardian = EdgeGuard(edge: .right, resistance: 60)
        // Le curseur est collé au bord droit, la souris pousse vers la droite.
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 30, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 30, in: screen) == true)
    }

    @Test func pushAwayFromTheEdgeResetsTheCount() {
        var guardian = EdgeGuard(edge: .right, resistance: 60)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 40, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: -5, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 40, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 40, in: screen) == true)
    }

    @Test func noCrossingAwayFromTheEdge() {
        var guardian = EdgeGuard(edge: .right, resistance: 10)
        #expect(guardian.push(at: CGPoint(x: 500, y: 300), dx: 100, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 500, y: 300), dx: 100, in: screen) == false)
    }

    @Test func leftEdgeNeedsALeftwardPush() {
        var guardian = EdgeGuard(edge: .left, resistance: 20)
        #expect(guardian.push(at: CGPoint(x: 0, y: 300), dx: 15, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 0, y: 300), dx: -15, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 0, y: 300), dx: -15, in: screen) == true)
    }

    @Test func onlyTheMiddleThirdOfTheEdgeCrosses() {
        // Écran de 600 de haut : le tiers central va de y=200 à y=400.
        var top = EdgeGuard(edge: .right, resistance: 10)
        #expect(top.push(at: CGPoint(x: 999, y: 100), dx: 100, in: screen) == false)
        var bottom = EdgeGuard(edge: .right, resistance: 10)
        #expect(bottom.push(at: CGPoint(x: 999, y: 500), dx: 100, in: screen) == false)
        var leftTop = EdgeGuard(edge: .left, resistance: 10)
        #expect(leftTop.push(at: CGPoint(x: 0, y: 100), dx: -100, in: screen) == false)
        var leftBottom = EdgeGuard(edge: .left, resistance: 10)
        #expect(leftBottom.push(at: CGPoint(x: 0, y: 500), dx: -100, in: screen) == false)
    }

    @Test func middleThirdIncludesItsBoundaries() {
        var upper = EdgeGuard(edge: .right, resistance: 10)
        #expect(upper.push(at: CGPoint(x: 999, y: 200), dx: 10, in: screen) == true)
        var lower = EdgeGuard(edge: .right, resistance: 10)
        #expect(lower.push(at: CGPoint(x: 999, y: 400), dx: 10, in: screen) == true)
        var justAbove = EdgeGuard(edge: .right, resistance: 10)
        #expect(justAbove.push(at: CGPoint(x: 999, y: 199), dx: 10, in: screen) == false)
        var justBelow = EdgeGuard(edge: .right, resistance: 10)
        #expect(justBelow.push(at: CGPoint(x: 999, y: 401), dx: 10, in: screen) == false)
    }

    @Test func pushingOutsideTheMiddleThirdDoesNotCountTowardsCrossing() {
        var guardian = EdgeGuard(edge: .right, resistance: 60)
        // Une poussée en haut ne s'accumule pas : il faut toujours 60 pt dans le tiers central.
        #expect(guardian.push(at: CGPoint(x: 999, y: 100), dx: 50, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 50, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 10, in: screen) == true)
    }

    @Test func leavingTheMiddleThirdResetsTheCount() {
        var guardian = EdgeGuard(edge: .right, resistance: 60)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 40, in: screen) == false)
        // Glisser hors du tiers central, toujours collé au bord, remet le compte à zéro.
        #expect(guardian.push(at: CGPoint(x: 999, y: 500), dx: 40, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 40, in: screen) == false)
        #expect(guardian.push(at: CGPoint(x: 999, y: 300), dx: 40, in: screen) == true)
    }

    @Test func middleThirdFollowsTheScreenOrigin() {
        // Un écran qui ne commence pas à y=0 : son tiers central est relatif à son origine.
        let shifted = CGRect(x: 1000, y: 100, width: 1000, height: 600)
        var outside = EdgeGuard(edge: .right, resistance: 10)
        #expect(outside.push(at: CGPoint(x: 1999, y: 150), dx: 100, in: shifted) == false)
        var inside = EdgeGuard(edge: .right, resistance: 10)
        #expect(inside.push(at: CGPoint(x: 1999, y: 400), dx: 10, in: shifted) == true)
    }

    @Test func zeroResistanceCrossesAtOnce() {
        var guardian = EdgeGuard(edge: .right, resistance: 0)
        #expect(guardian.push(at: CGPoint(x: 999.5, y: 300), dx: 1, in: screen) == true)
    }
}
