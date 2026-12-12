import Testing
import CoreGraphics
@testable import GlisseCore

@Suite("Routage des deux bords")
struct EdgeRoutingTests {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)

    @Test func rightEdgeFiresOnlyOnItsOwnEdge() {
        var left = EdgeGuard(edge: .left, resistance: 50)
        var right = EdgeGuard(edge: .right, resistance: 50)
        // Le curseur est au bord droit, la souris pousse vers la droite : seul le bord droit compte.
        #expect(left.push(at: CGPoint(x: 999, y: 300), dx: 30, in: screen) == false)
        #expect(right.push(at: CGPoint(x: 999, y: 300), dx: 30, in: screen) == false)
        #expect(left.push(at: CGPoint(x: 999, y: 300), dx: 30, in: screen) == false)
        #expect(right.push(at: CGPoint(x: 999, y: 300), dx: 30, in: screen) == true)
    }

    @Test func leftEdgeFiresOnlyOnItsOwnEdge() {
        var left = EdgeGuard(edge: .left, resistance: 50)
        var right = EdgeGuard(edge: .right, resistance: 50)
        // Même flux, au bord gauche et vers la gauche.
        #expect(left.push(at: CGPoint(x: 0, y: 200), dx: -30, in: screen) == false)
        #expect(right.push(at: CGPoint(x: 0, y: 200), dx: -30, in: screen) == false)
        #expect(left.push(at: CGPoint(x: 0, y: 200), dx: -30, in: screen) == true)
        // Le bord droit n'a rien accumulé au passage : il ne partira pas sur le mouvement suivant.
        #expect(right.push(at: CGPoint(x: 999, y: 200), dx: 10, in: screen) == false)
    }

    @Test func pushingInwardNeverCrossesEitherEdge() {
        var left = EdgeGuard(edge: .left, resistance: 10)
        var right = EdgeGuard(edge: .right, resistance: 10)
        for _ in 0..<5 {
            // Collé au bord mais la souris rentre : aucun des deux ne se déclenche.
            #expect(left.push(at: CGPoint(x: 0, y: 300), dx: 40, in: screen) == false)
            #expect(right.push(at: CGPoint(x: 999, y: 300), dx: -40, in: screen) == false)
        }
    }

    @Test func bothGuardsSeeTheSameStreamWithoutLeaking() {
        var left = EdgeGuard(edge: .left, resistance: 40)
        var right = EdgeGuard(edge: .right, resistance: 40)
        var fired: [Edge] = []
        let moves: [(CGFloat, Double)] = [
            (999, 20), (999, 20),  // le bord droit part
            (0, -20), (0, -20),    // puis le bord gauche, sur le même genre de flux
        ]
        for (x, dx) in moves {
            let point = CGPoint(x: x, y: 300)
            if left.push(at: point, dx: dx, in: screen) { fired.append(.left) }
            if right.push(at: point, dx: dx, in: screen) { fired.append(.right) }
        }
        #expect(fired == [.right, .left])
    }
}
