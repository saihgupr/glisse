import Foundation

/// Le chien de garde du dongle, côté Mac : quoi faire quand le dongle ouvert ne répond plus.
///
/// Le dongle peut se taire sans que le port se ferme (USB série coincé après un sommeil du Mac,
/// DTR tombé, firmware planté) : `read` ne renvoie alors jamais d'erreur, le descripteur reste
/// ouvert pour toujours et l'app interrogeait un dongle muet toutes les deux secondes — il fallait
/// débrancher le dongle pour repartir. Ici, le silence déclenche une récupération en deux temps,
/// espacée pour laisser le temps de redémarrer : rouvrir le port (DTR remonté, descripteur propre),
/// puis, si ça ne suffit pas, tirer la broche de reset de la carte, l'équivalent logiciel de
/// débrancher/rebrancher (les liens Bluetooth sont gardés).
public struct DongleWatchdog: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case reopenPort
        case resetBoard
    }

    /// Silence complet au-delà duquel le dongle ouvert est présumé muet. Le démarrage prend ~2 s
    /// (le dongle redémarre à l'ouverture du port) et la réponse à `?` est immédiate ensuite.
    public var silenceThreshold: TimeInterval
    /// Délai minimal entre deux tentatives, pour laisser le dongle redémarrer entre chacune.
    public var attemptCooldown: TimeInterval

    private var lastRx: Date?
    private var openedAt: Date?
    private var lastAttempt: Date?
    private var attemptsSinceRx = 0

    public init(silenceThreshold: TimeInterval = 8, attemptCooldown: TimeInterval = 10) {
        self.silenceThreshold = silenceThreshold
        self.attemptCooldown = attemptCooldown
    }

    /// De l'activité série, même partielle : le dongle vit, la prochaine panne repartira de zéro.
    public mutating func noteRx(at date: Date) {
        lastRx = date
        attemptsSinceRx = 0
    }

    /// Le port vient d'être (ré)ouvert : le silence se mesure à partir de maintenant.
    public mutating func noteOpened(at date: Date) {
        openedAt = date
    }

    /// La carte vient d'être redémarrée par la broche de reset : même chose.
    public mutating func noteReset(at date: Date) {
        openedAt = date
    }

    /// À appeler à chaque interrogation : rien tant que le dongle répond ou vient de démarrer,
    /// sinon une tentative, en alternant réouverture du port et reset de la carte.
    public mutating func action(at date: Date) -> Action {
        let baseline = [lastRx, openedAt, lastAttempt].compactMap { $0 }.max()
        guard let baseline, date.timeIntervalSince(baseline) >= silenceThreshold else { return .none }
        if let lastAttempt, date.timeIntervalSince(lastAttempt) < attemptCooldown { return .none }
        attemptsSinceRx += 1
        lastAttempt = date
        return attemptsSinceRx % 2 == 1 ? .reopenPort : .resetBoard
    }
}
