import Foundation

/// Ce que le dongle dit de sa santé dans sa ligne de statut (`?`) : son adresse Bluetooth, la
/// raison du dernier redémarrage de la carte, la dernière coupure Bluetooth et son heure, le
/// nombre de coupures et les échecs de relance d'annonce. Sans ça, l'app redémarrait la carte
/// et effaçait la seule trace de ce qui avait lâché.
public struct DongleDiagnostics: Equatable, Sendable {
    public var address: String?
    public var resetReason: String?
    public var drops: Int?
    public var disconnectReason: Int?
    public var dropUptime: Int?
    public var advRestarts: Int?
    public var advStartFailures: Int?
    public var rssi: Int?
    public var notifyFailures: Int?
    public var uptime: Int?

    public init(address: String? = nil, resetReason: String? = nil, drops: Int? = nil,
                disconnectReason: Int? = nil, dropUptime: Int? = nil, advRestarts: Int? = nil,
                advStartFailures: Int? = nil, rssi: Int? = nil, notifyFailures: Int? = nil,
                uptime: Int? = nil) {
        self.address = address
        self.resetReason = resetReason
        self.drops = drops
        self.disconnectReason = disconnectReason
        self.dropUptime = dropUptime
        self.advRestarts = advRestarts
        self.advStartFailures = advStartFailures
        self.rssi = rssi
        self.notifyFailures = notifyFailures
        self.uptime = uptime
    }

    /// Lit la ligne de statut du dongle ; nil si ce n'en est pas une.
    public static func parse(_ line: String) -> DongleDiagnostics? {
        guard Wire.version(in: line) != nil else { return nil }
        return DongleDiagnostics(
            address: Wire.address(in: line),
            resetReason: Wire.resetReason(in: line),
            drops: Wire.drops(in: line),
            disconnectReason: Wire.disconnectReason(in: line),
            dropUptime: Wire.dropUptime(in: line),
            advRestarts: Wire.advRestarts(in: line),
            advStartFailures: Wire.advStartFailures(in: line),
            rssi: Wire.rssi(in: line),
            notifyFailures: Wire.notifyFailures(in: line),
            uptime: Wire.uptime(in: line))
    }

    /// La carte a-t-elle redémarré toute seule (plantage, chien de garde, chute de tension) ?
    /// Un redémarrage demandé par l'app, par la broche de reset, par l'USB ou une mise sous tension
    /// n'en est pas un.
    public var isSpontaneousReboot: Bool {
        guard let resetReason else { return false }
        switch resetReason {
        case "sw", "poweron", "ext", "usb", "jtag", "deepsleep", "other": return false
        default: return true
        }
    }
}

/// Les codes de coupure Bluetooth qu'on sait nommer : codes HCI et codes internes de NimBLE.
public enum DisconnectReason {
    /// Le nom du code, ou nil s'il n'est pas connu.
    public static func name(_ code: Int) -> String? {
        switch code {
        case 517: "auth-failure"
        case 518: "key-missing"
        case 520: "supervision-timeout"
        case 530: "role-change-not-allowed"
        case 531: "remote-user-terminated"
        case 532: "remote-low-resources"
        case 533: "remote-power-off"
        case 534: "local-host-terminated"
        case 552: "instant-passed"
        case 570: "controller-busy"
        case 571: "unacceptable-conn-params"
        case 573: "mic-failure"
        case 574: "failed-to-establish"
        default: nil
        }
    }

    /// Le code tel qu'il s'écrit dans les journaux et les Réglages : « 520(supervision-timeout) »,
    /// ou le code en hexadécimal quand il n'a pas de nom. Zéro veut dire « aucune coupure ».
    public static func label(_ code: Int) -> String {
        if code == 0 { return "0" }
        if let name = name(code) { return "\(code)(\(name))" }
        return "\(code)(0x\(String(code, radix: 16)))"
    }
}
