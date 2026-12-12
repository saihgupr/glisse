import CoreGraphics

/// Le bord de l'écran du Mac par lequel on passe sur l'iPhone.
public enum Edge: String, Sendable, Codable, CaseIterable {
    case left, right
}

/// Décide quand le curseur quitte le Mac : il doit être collé au bord, dans le tiers central de la
/// hauteur de l'écran, et la souris continuer à pousser dehors sur `resistance` points cumulés.
/// Pousser dans l'autre sens, s'écarter du bord ou sortir du tiers central remet le compte à zéro.
/// Le tiers central et la résistance évitent de partir sur l'iPhone en visant un bouton au bord de l'écran.
public struct EdgeGuard: Sendable {
    public var edge: Edge
    public var resistance: Double
    private var pushed: Double = 0

    public init(edge: Edge, resistance: Double) {
        self.edge = edge
        self.resistance = resistance
    }

    /// `at` est la position du curseur dans `screen`, `dx` le déplacement horizontal que la souris vient de faire.
    /// Renvoie true quand il faut passer sur l'iPhone.
    public mutating func push(at point: CGPoint, dx: Double, in screen: CGRect) -> Bool {
        let atEdge: Bool
        let outward: Double
        switch edge {
        case .right:
            atEdge = point.x >= screen.maxX - 1
            outward = dx
        case .left:
            atEdge = point.x <= screen.minX
            outward = -dx
        }
        // Seul le tiers central du bord ouvre le passage : pousser plus haut ou plus bas ne compte pas,
        // et quitter ce tiers remet le compte à zéro, comme s'écarter du bord.
        let inMiddleThird = screen.height > 0
            && point.y >= screen.minY + screen.height / 3
            && point.y <= screen.minY + 2 * screen.height / 3
        guard atEdge, inMiddleThird, outward > 0 else {
            pushed = 0
            return false
        }
        pushed += outward
        if pushed >= resistance {
            pushed = 0
            return true
        }
        return false
    }

    public mutating func reset() { pushed = 0 }
}
