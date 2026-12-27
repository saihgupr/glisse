import Foundation

/// Les boutons de la souris, dans l'ordre du descripteur HID du dongle (gauche, droit, milieu, arrière, avant).
public struct MouseButtons: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let left = MouseButtons(rawValue: 1)
    public static let right = MouseButtons(rawValue: 2)
    public static let middle = MouseButtons(rawValue: 4)
    public static let back = MouseButtons(rawValue: 8)
    public static let forward = MouseButtons(rawValue: 16)

    /// Le numéro de bouton de CGEvent (`mouseEventButtonNumber`) : 0 gauche, 1 droit, 2 milieu, 3 arrière, 4 avant.
    public init?(macButton: Int64) {
        guard (0...4).contains(macButton) else { return nil }
        self.init(rawValue: 1 << UInt8(macButton))
    }
}

/// Ce que le dongle renvoie sur le port série.
public enum WireReply: Equatable, Sendable {
    case status(paired: Bool, connected: Bool)
    case paired(Bool)
}

/// Le protocole texte entre le Mac et le dongle : une commande par ligne.
public enum Wire {
    public static func move(dx: Int, dy: Int) -> String { "M \(dx) \(dy)\n" }
    public static func scroll(dz: Int, dh: Int) -> String { "S \(dz) \(dh)\n" }
    public static func buttons(_ buttons: MouseButtons) -> String { "B \(buttons.rawValue)\n" }
    /// Un rapport clavier complet : octet de modificateurs, puis jusqu'à six codes d'usage HID.
    public static func keyboard(modifiers: UInt8, keys: [UInt8]) -> String {
        var padded = keys
        while padded.count < 6 { padded.append(0) }
        return "K \(modifiers) " + padded.map(String.init).joined(separator: " ") + "\n"
    }
    /// ⌘[ : le retour en arrière standard d'iOS, pour le bouton arrière de la souris.
    public static let back = keyboard(modifiers: 0x08, keys: [0x2F])
    public static let backRelease = keyboard(modifiers: 0, keys: [])
    public static let release = "R\n"
    public static let status = "?\n"
    public static let restartAdvertising = "A\n"
    public static let forgetPairing = "!\n"

    /// Ce que le dongle renvoie à `?` :
    /// "glisse 0.5.0 paired 1 connected 1 interval 15 bonds 1 addr ... adv 1 reason 0 restarts 0 up 120".
    public static func version(in line: String) -> String? {
        let words = line.split(separator: " ").map(String.init)
        guard words.first == "glisse", words.count >= 2 else { return nil }
        return words[1]
    }

    public static func interval(in line: String) -> Int? {
        value(named: "interval", in: line).flatMap(Int.init)
    }

    public static func bonds(in line: String) -> Int? {
        value(named: "bonds", in: line).flatMap(Int.init)
    }

    public static func isAdvertising(in line: String) -> Bool? {
        guard let raw = value(named: "adv", in: line) else { return nil }
        return raw == "1"
    }

    public static func disconnectReason(in line: String) -> Int? {
        value(named: "reason", in: line).flatMap(Int.init)
    }

    public static func advRestarts(in line: String) -> Int? {
        value(named: "restarts", in: line).flatMap(Int.init)
    }

    public static func uptime(in line: String) -> Int? {
        value(named: "up", in: line).flatMap(Int.init)
    }

    public static func address(in line: String) -> String? {
        value(named: "addr", in: line)
    }

    public static func resetReason(in line: String) -> String? {
        value(named: "reset", in: line)
    }

    public static func drops(in line: String) -> Int? {
        value(named: "drops", in: line).flatMap(Int.init)
    }

    public static func dropUptime(in line: String) -> Int? {
        value(named: "dropup", in: line).flatMap(Int.init)
    }

    public static func advStartFailures(in line: String) -> Int? {
        value(named: "advfail", in: line).flatMap(Int.init)
    }

    public static func rssi(in line: String) -> Int? {
        value(named: "rssi", in: line).flatMap(Int.init)
    }

    public static func notifyFailures(in line: String) -> Int? {
        value(named: "nfail", in: line).flatMap(Int.init)
    }

    private static func value(named key: String, in line: String) -> String? {
        let words = line.split(separator: " ").map(String.init)
        guard let i = words.firstIndex(of: key), i + 1 < words.count else { return nil }
        return words[i + 1]
    }

    public static func parse(_ line: String) -> WireReply? {
        let words = line.split(separator: " ").map(String.init)
        if words.first == "glisse", let p = words.firstIndex(of: "paired"), p + 1 < words.count,
           let c = words.firstIndex(of: "connected"), c + 1 < words.count {
            return .status(paired: words[p + 1] == "1", connected: words[c + 1] == "1")
        }
        if words.count == 2, words[0] == "paired" {
            return .paired(words[1] == "1")
        }
        return nil
    }
}
