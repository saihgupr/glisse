import Foundation

/// Accumule les déplacements souris et molette entre deux envois série USB afin d'éviter
/// de saturer le port ou d'empiler des centaines de paquets périmés quand la souris tourne
/// à haute fréquence ou que le lien USB ralentit brièvement. Aucun delta n'est perdu.
public struct MotionCoalescer: Sendable {
    public private(set) var dx = 0
    public private(set) var dy = 0
    public private(set) var dz = 0
    public private(set) var dh = 0

    public init() {}

    public var hasMove: Bool { dx != 0 || dy != 0 }
    public var hasScroll: Bool { dz != 0 || dh != 0 }
    public var isEmpty: Bool { !hasMove && !hasScroll }

    public mutating func addMove(dx: Int, dy: Int) {
        self.dx += dx
        self.dy += dy
    }

    public mutating func addScroll(dz: Int, dh: Int) {
        self.dz += dz
        self.dh += dh
    }

    /// Extrait les commandes texte prêtes à écrire (`M` puis `S`) et vide l'accumulateur.
    public mutating func drainLines() -> [String] {
        var lines: [String] = []
        if hasMove {
            lines.append(Wire.move(dx: dx, dy: dy))
            dx = 0
            dy = 0
        }
        if hasScroll {
            lines.append(Wire.scroll(dz: dz, dh: dh))
            dz = 0
            dh = 0
        }
        return lines
    }

    /// Extrait tout en un seul bloc UTF-8 prêt pour un appel `write` unique.
    public mutating func drainWirePayload() -> String {
        var out = ""
        if hasMove {
            out += Wire.move(dx: dx, dy: dy)
            dx = 0
            dy = 0
        }
        if hasScroll {
            out += Wire.scroll(dz: dz, dh: dh)
            dz = 0
            dh = 0
        }
        return out
    }

    public mutating func reset() {
        dx = 0
        dy = 0
        dz = 0
        dh = 0
    }
}

/// Prochaine action d'écriture série décidée par `SerialWriteQueue`.
public enum SerialWriteStep: Equatable, Sendable {
    /// Écrire immédiatement ces lignes en respectant l'ordre FIFO.
    case write(String)
    /// Aucune commande en attente ; le mouvement regroupé attend la fin de ce délai (en ns).
    case wait(UInt64)
    /// Rien à envoyer.
    case idle
}

/// File d'écriture FIFO avec regroupement des mouvements en queue et cadence minimale.
/// Garantit qu'un clic, une touche ou un relâchement ne peut jamais être doublé par un
/// mouvement arrivé après lui, ni partir avant les mouvements arrivés avant lui.
public struct SerialWriteQueue: Sendable {
    public let minMotionIntervalNs: UInt64
    private var queued: [String] = []
    private var motion = MotionCoalescer()
    private var lastMotionWriteNs: UInt64 = 0
    private var hasWrittenMotion = false

    public init(minMotionIntervalNs: UInt64 = 6_000_000) {
        self.minMotionIntervalNs = minMotionIntervalNs
    }

    public var isEmpty: Bool { queued.isEmpty && motion.isEmpty }

    public mutating func enqueueMove(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        motion.addMove(dx: dx, dy: dy)
    }

    public mutating func enqueueScroll(dz: Int, dh: Int) {
        guard dz != 0 || dh != 0 else { return }
        motion.addScroll(dz: dz, dh: dh)
    }

    /// Barrière FIFO stricte : replie tout mouvement en attente devant `text`.
    public mutating func enqueueCommand(_ text: String, nowNs: UInt64) {
        let pending = motion.drainWirePayload()
        if !pending.isEmpty {
            queued.append(pending + text)
            lastMotionWriteNs = nowNs
            hasWrittenMotion = true
        } else {
            queued.append(text)
        }
    }

    /// Extrait la prochaine étape à exécuter à l'instant `nowNs`.
    /// Vide toujours `queued` en premier pour que les mouvements ajoutés après une commande
    /// ne puissent jamais la dépasser.
    public mutating func nextStep(nowNs: UInt64) -> SerialWriteStep {
        if !queued.isEmpty {
            return .write(queued.removeFirst())
        }
        guard !motion.isEmpty else { return .idle }
        if hasWrittenMotion {
            let elapsed = nowNs >= lastMotionWriteNs ? nowNs - lastMotionWriteNs : minMotionIntervalNs
            if elapsed < minMotionIntervalNs {
                return .wait(minMotionIntervalNs - elapsed)
            }
        }
        let payload = motion.drainWirePayload()
        lastMotionWriteNs = nowNs
        hasWrittenMotion = true
        return .write(payload)
    }

    public mutating func reset() {
        queued.removeAll()
        motion.reset()
        hasWrittenMotion = false
        lastMotionWriteNs = 0
    }
}
