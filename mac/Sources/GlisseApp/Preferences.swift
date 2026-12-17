import Foundation
import GlisseCore

/// Les réglages, dans UserDefaults (`io.snouzy.glisse`).
final class Preferences {
    static let shared = Preferences()
    private let defaults = UserDefaults.standard

    init() {
        migrateToDualSlotsIfNeeded()
        migrateResistanceBeyondOldMaxIfNeeded()
    }

    /// L'ancien curseur de résistance au bord allait jusqu'à 300 pt ; il va maintenant jusqu'à 600 pt.
    /// Quelqu'un qui l'avait mis au maximum (300 pt) voulait plus de poussée : on le monte à 450 pt,
    /// à mi-chemin du nouveau maximum, une seule fois. Toute autre valeur réglée reste telle quelle.
    private func migrateResistanceBeyondOldMaxIfNeeded() {
        guard defaults.integer(forKey: "edgeResistanceRangeVersion") < 1 else { return }
        if let current = defaults.object(forKey: "resistance") as? Double, current == 300 {
            defaults.set(450, forKey: "resistance")
        }
        defaults.set(1, forKey: "edgeResistanceRangeVersion")
    }

    /// L'ancienne version n'avait qu'un seul appareil ; la nouvelle a un dongle par bord. Au premier
    /// lancement, le côté réglé garde tout, et l'autre bord reçoit l'appareil opposé, sa taille par
    /// défaut et le port série libre restant, pour qu'il n'attende pas une configuration manuelle.
    private func migrateToDualSlotsIfNeeded() {
        guard defaults.integer(forKey: "dualSlotsVersion") < 1 else { return }
        let oldEdge = edge
        let oldDevice = device
        let oldPort = portPath
        let oldSize = phoneSize
        setPortPath(oldPort, for: oldEdge)
        setDevice(oldDevice, for: oldEdge)
        setPhoneSize(oldSize, for: oldEdge)
        let other: Edge = oldEdge == .right ? .left : .right
        let otherDevice: Device = oldDevice == .iPhone ? .iPad : .iPhone
        setDevice(otherDevice, for: other)
        setPhoneSize(otherDevice.screenSize, for: other)
        setPortPath(SerialPort.candidates().first { $0 != oldPort } ?? "", for: other)
        defaults.set(1, forKey: "dualSlotsVersion")
    }

    /// Le bord du Mac par lequel on passe sur l'iPhone.
    var edge: Edge {
        get { Edge(rawValue: defaults.string(forKey: "edge") ?? "") ?? .right }
        set { defaults.set(newValue.rawValue, forKey: "edge") }
    }

    /// L'appareil posé à côté du Mac : iPhone ou iPad. Donne la taille d'écran par défaut et le nom affiché.
    var device: Device {
        get { Device(rawValue: defaults.string(forKey: "device") ?? "") ?? .iPhone }
        set { defaults.set(newValue.rawValue, forKey: "device") }
    }

    /// Unités de souris envoyées par point de déplacement sur le Mac.
    var gain: Double {
        get { defaults.object(forKey: "gain") as? Double ?? 2.0 }
        set { defaults.set(newValue, forKey: "gain") }
    }

    /// Exposant de la courbe de réponse : 1 = proportionnel, en dessous les petits gestes sont amplifiés et
    /// les grands retenus, pour compenser l'accélération qu'iOS ajoute par-dessus celle de macOS.
    var linearity: Double {
        get { defaults.object(forKey: "linearity") as? Double ?? 0.75 }
        set { defaults.set(newValue, forKey: "linearity") }
    }

    /// Points de poussée contre le bord avant de passer sur l'iPhone.
    var resistance: Double {
        get { defaults.object(forKey: "resistance") as? Double ?? 80 }
        set { defaults.set(newValue, forKey: "resistance") }
    }

    /// Unités de poussée contre le bord côté Mac, sur l'iPhone, avant de revenir au Mac.
    var returnResistance: Double {
        get { defaults.object(forKey: "returnResistance") as? Double ?? 300 }
        set { defaults.set(newValue, forKey: "returnResistance") }
    }

    /// La taille de l'iPhone en unités de souris : ce que le curseur iOS parcourt d'un bord à l'autre.
    /// Dépend de la vitesse du pointeur réglée dans iOS ; à ajuster à l'usage.
    var phoneSize: CGSize {
        get {
            let fallback = device.screenSize
            let w = defaults.object(forKey: "phoneWidth") as? Double ?? fallback.width
            let h = defaults.object(forKey: "phoneHeight") as? Double ?? fallback.height
            return CGSize(width: w, height: h)
        }
        set {
            defaults.set(newValue.width, forKey: "phoneWidth")
            defaults.set(newValue.height, forKey: "phoneHeight")
        }
    }

    /// Inverser le sens de la molette envoyée à l'iPhone.
    var invertScroll: Bool {
        get { defaults.bool(forKey: "invertScroll") }
        set { defaults.set(newValue, forKey: "invertScroll") }
    }

    /// Le bouton arrière de la souris envoie ⌘[ à l'iPhone au lieu d'un clic de bouton 4.
    var backButtonSendsBack: Bool {
        get { defaults.object(forKey: "backButtonSendsBack") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "backButtonSendsBack") }
    }

    /// Les apps bloquées au bord : depuis elles, le curseur ne passe pas sur l'appareil
    /// en poussant le bord de l'écran (un jeu, par exemple). Le raccourci passe quand même.
    var blockedApps: BlockedApps {
        get { BlockedApps(defaults.stringArray(forKey: "blockedBundleIDs") ?? []) }
        set { defaults.set(newValue.bundleIDs, forKey: "blockedBundleIDs") }
    }

    /// Le raccourci qui bascule la souris entre le Mac et l'iPhone.
    var hotKey: HotKey {
        get {
            guard let code = defaults.object(forKey: "hotKeyCode") as? Int,
                  let mods = defaults.object(forKey: "hotKeyModifiers") as? Int else { return .default }
            return HotKey(keyCode: Int64(code), rawModifiers: UInt64(mods))
        }
        set {
            defaults.set(Int(newValue.keyCode), forKey: "hotKeyCode")
            defaults.set(Int(newValue.rawModifiers), forKey: "hotKeyModifiers")
        }
    }

    /// Le port série du dongle ; vide pour le trouver tout seul.
    var portPath: String {
        get { defaults.string(forKey: "portPath") ?? "" }
        set { defaults.set(newValue, forKey: "portPath") }
    }

    // MARK: - Par bord

    /// La clé d'un réglage pour un bord : `left` ou `right`, puis le nom du réglage.
    private func slotKey(_ base: String, _ slot: Edge) -> String {
        (slot == .right ? "right" : "left") + base
    }

    /// Le port série du dongle posé de ce bord ; vide pour le trouver tout seul.
    func portPath(for slot: Edge) -> String {
        defaults.string(forKey: slotKey("PortPath", slot)) ?? ""
    }

    func setPortPath(_ value: String, for slot: Edge) {
        defaults.set(value, forKey: slotKey("PortPath", slot))
    }

    /// L'appareil posé de ce bord : iPhone ou iPad.
    func device(for slot: Edge) -> Device {
        Device(rawValue: defaults.string(forKey: slotKey("Device", slot)) ?? "")
            ?? (slot == .right ? .iPhone : .iPad)
    }

    func setDevice(_ device: Device, for slot: Edge) {
        defaults.set(device.rawValue, forKey: slotKey("Device", slot))
    }

    /// La taille de l'écran de cet appareil en unités de souris.
    func phoneSize(for slot: Edge) -> CGSize {
        let fallback = device(for: slot).screenSize
        let w = defaults.object(forKey: slotKey("PhoneWidth", slot)) as? Double ?? fallback.width
        let h = defaults.object(forKey: slotKey("PhoneHeight", slot)) as? Double ?? fallback.height
        return CGSize(width: w, height: h)
    }

    func setPhoneSize(_ size: CGSize, for slot: Edge) {
        defaults.set(size.width, forKey: slotKey("PhoneWidth", slot))
        defaults.set(size.height, forKey: slotKey("PhoneHeight", slot))
    }

    /// Numéro de série USB du dongle posé de ce bord ; permet de le retrouver si le port série change.
    func dongleSerial(for slot: Edge) -> String {
        defaults.string(forKey: slotKey("DongleSerial", slot)) ?? ""
    }

    func setDongleSerial(_ value: String, for slot: Edge) {
        defaults.set(value, forKey: slotKey("DongleSerial", slot))
    }

    /// Commande shell optionnelle exécutée si le dongle reste déconnecté en Bluetooth (vide par défaut).
    func reconnectCommand(for slot: Edge) -> String {
        defaults.string(forKey: slotKey("ReconnectCommand", slot)) ?? ""
    }
}
