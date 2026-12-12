/// Les apps depuis lesquelles le curseur ne passe jamais sur l'appareil en poussant le bord :
/// un jeu, par exemple, où un grand geste de souris ne doit pas quitter le Mac par accident.
/// Le raccourci de passage reste libre : c'est un geste voulu, pas un dépassement.
public struct BlockedApps: Sendable {
    public private(set) var bundleIDs: [String]

    public init(_ bundleIDs: [String] = []) {
        var seen = Set<String>()
        self.bundleIDs = bundleIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func contains(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleIDs.contains(bundleID)
    }

    /// Ajoute une app. `false` si elle y est déjà, ou si l'identifiant est vide.
    @discardableResult
    public mutating func add(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty, !bundleIDs.contains(bundleID) else { return false }
        bundleIDs.append(bundleID)
        return true
    }

    public mutating func remove(_ bundleID: String) {
        bundleIDs.removeAll { $0 == bundleID }
    }
}
