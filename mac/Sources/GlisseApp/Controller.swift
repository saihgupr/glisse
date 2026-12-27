import AppKit
import CoreGraphics
import GlisseCore

/// Ce qui définit le curseur virtuel d'un bord : changer l'un de ces réglages en plein vol laisserait
/// le curseur estimé sur l'ancienne géométrie. Sert d'empreinte pour ne reconstruire qu'à bon escient.
private struct CursorFingerprint: Equatable {
    var port: String
    var device: Device
    var size: CGSize
    var gain: Double
    var returnResistance: Double
}

/// Une cible : le dongle posé d'un côté du Mac, avec ses réglages, son curseur virtuel et son état Bluetooth.
private final class Target {
    let slot: Edge
    let serial: SerialPort
    var edgeGuard: EdgeGuard
    var cursor: PhoneCursor
    var response: Response
    var dongle: (paired: Bool, connected: Bool)?
    var intervalMs: Int?
    var firmwareVersion: String?
    /// Le dernier statut complet du dongle : adresse, raison du redémarrage de la carte, dernière coupure.
    var diagnostics: DongleDiagnostics?
    /// Politique de reconnexion et d'escalade Bluetooth pour ce dongle.
    var reconnect = ReconnectPolicy()
    var lastStatusSummary: String?
    var isReconnecting = false
    /// Le vrai pointeur iOS est-il collé au bord côté Mac ? Oui juste après un retour par le bord ;
    /// non au premier passage, après ⌃⌥⌘P ou une reconnexion du dongle : on l'y envoie alors d'une grande poussée.
    var pointerAtMacSide = false
    /// Ce avec quoi le curseur a été construit.
    var cursorFingerprint: CursorFingerprint

    init(slot: Edge, serial: SerialPort, edgeGuard: EdgeGuard, cursor: PhoneCursor,
         response: Response, cursorFingerprint: CursorFingerprint) {
        self.slot = slot
        self.serial = serial
        self.edgeGuard = edgeGuard
        self.cursor = cursor
        self.response = response
        self.cursorFingerprint = cursorFingerprint
    }
}

/// Le chef d'orchestre : regarde le curseur, passe sur l'appareil au bord, y envoie la souris, revient.
/// Deux dongles possibles, un par bord ; un seul appareil actif à la fois.
final class Controller {
    /// Le côté où est la souris ; nil quand elle est sur le Mac.
    private(set) var activeSlot: Edge? { didSet { if activeSlot != oldValue { onChange?() } } }
    /// Le dernier côté utilisé, pour le raccourci et le menu quand la souris est sur le Mac.
    private(set) var lastActiveSlot: Edge = Preferences.shared.edge
    var onChange: (() -> Void)?

    private var tap: EventTap!
    private var leftTarget: Target!
    private var rightTarget: Target!
    private var buttons: MouseButtons = []
    /// Le bouton arrière est tenu et sert de ⌘[ : il ne doit pas partir comme un clic de souris.
    private var backChordDown = false
    /// Le relâchement programmé de ⌘[, pour qu'un appui reste un appui même si le bouton ne remonte pas.
    private var backReleaseWork: DispatchWorkItem?
    private var keyboard = KeyboardState()
    /// L'écran et la hauteur où le curseur a quitté le Mac, pour le remettre au même endroit.
    private var exitDisplay: CGRect = .zero
    private let prefs = Preferences.shared
    private let shield = Shield()
    private let reconnectQueue = DispatchQueue(label: "io.snouzy.glisse.reconnect", qos: .utility)
    /// Où le curseur du Mac est parqué pendant que la souris est sur un appareil.
    private var parked: CGPoint = .zero

    /// L'app au premier plan et la liste des apps bloquées au bord, tenues à jour quand l'app
    /// active change : demander à macOS à chaque mouvement de souris coûterait trop cher.
    private var frontmostBundleID: String?
    private var blockedApps = Preferences.shared.blockedApps
    private var frontmostObserver: NSObjectProtocol?

    /// Le raccourci qui bascule à la main (⌃⌥⌘P par défaut), réglable.
    private(set) var hotKey = Preferences.shared.hotKey
    /// Suspendu pendant qu'on enregistre un nouveau raccourci dans les Réglages.
    var hotKeyEnabled = true
    /// Le tap tourne-t-il ? Sinon macOS refuse l'Accessibilité, ou le tap n'a pas pu se créer.
    var isListening: Bool { tap.isRunning }

    init() {
        leftTarget = makeTarget(.left)
        rightTarget = makeTarget(.right)
        // Pas de `self?.handle(…) ?? event` : le chaînage optionnel aplatit le nil qui veut dire « avaler »,
        // et l'événement passait. Un nil de handle doit rester un nil.
        tap = EventTap { [weak self] type, event in
            guard let self else { return event }
            return self.handle(type, event)
        }
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
    }

    deinit {
        if let frontmostObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostObserver)
        }
    }

    private func makeTarget(_ slot: Edge) -> Target {
        let serial = SerialPort(
            preferredPath: { Preferences.shared.portPath(for: slot) },
            preferredSerial: { Preferences.shared.dongleSerial(for: slot) },
            label: "io.snouzy.glisse.serial.\(slot.rawValue)")
        serial.onLine = { [weak self] line in self?.received(line, from: slot) }
        serial.onStateChange = { [weak self] in self?.serialStateChanged(slot) }
        return Target(
            slot: slot,
            serial: serial,
            edgeGuard: EdgeGuard(edge: slot, resistance: prefs.resistance),
            cursor: PhoneCursor(size: prefs.phoneSize(for: slot), macSide: slot.opposite,
                                gain: prefs.gain, returnResistance: prefs.returnResistance),
            response: Response(gain: 1, linearity: prefs.linearity),
            cursorFingerprint: fingerprint(for: slot))
    }

    private func target(_ slot: Edge) -> Target { slot == .left ? leftTarget : rightTarget }

    private func fingerprint(for slot: Edge) -> CursorFingerprint {
        CursorFingerprint(port: prefs.portPath(for: slot), device: prefs.device(for: slot),
                          size: prefs.phoneSize(for: slot), gain: prefs.gain,
                          returnResistance: prefs.returnResistance)
    }

    /// Le port série du dongle de ce côté.
    func serial(for slot: Edge) -> SerialPort { target(slot).serial }

    func start() {
        CursorHider.allowHidingInBackground()
        for slot in Edge.allCases { target(slot).serial.start() }
        // Pas de demande système au lancement : si l'Accessibilité manque, le panneau de
        // glisser-déposer s'affiche (voir AppDelegate) et le tap se créera quand elle arrivera.
        startTapWhenAllowed()
    }

    /// Sans l'autorisation Accessibilité le tap refuse de se créer : on réessaie jusqu'à ce qu'elle soit donnée.
    private func startTapWhenAllowed() {
        if tap.start() { onChange?(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startTapWhenAllowed() }
    }

    /// À rappeler quand un réglage change.
    func applyPreferences() {
        for slot in Edge.allCases {
            let target = target(slot)
            target.edgeGuard = EdgeGuard(edge: slot, resistance: prefs.resistance)
            target.response = Response(gain: 1, linearity: prefs.linearity)
        }
        hotKey = prefs.hotKey
        blockedApps = prefs.blockedApps

        // Changer la taille, le côté ou le gain en plein vol perdrait la position estimée : on ne remplace
        // le curseur virtuel que s'il a changé, et on rentre d'abord si la souris est sur cet appareil.
        let changed = Edge.allCases.filter { fingerprint(for: $0) != target($0).cursorFingerprint }
        if let active = activeSlot, changed.contains(active) {
            let target = target(active)
            returnToMac(yFraction: target.cursor.position.y / target.cursor.size.height, pointerAtMacSide: false)
        }
        for slot in changed {
            let target = target(slot)
            target.cursor = PhoneCursor(size: prefs.phoneSize(for: slot), macSide: slot.opposite,
                                        gain: prefs.gain, returnResistance: prefs.returnResistance)
            target.cursorFingerprint = fingerprint(for: slot)
            target.edgeGuard.reset()
        }

        // Port choisi à la main : un dongle ouvert sur l'ancien chemin le ferme, et la boucle de
        // reconnexion le rouvrira sur le nouveau, qu'elle relit à chaque tentative.
        for slot in Edge.allCases {
            let target = target(slot)
            let wanted = prefs.portPath(for: slot)
            if wanted.isEmpty {
                if !prefs.dongleSerial(for: slot).isEmpty { prefs.setDongleSerial("", for: slot) }
            } else if target.serial.path != wanted {
                prefs.setDongleSerial(SerialPort.usbSerialNumber(forCalloutPath: wanted) ?? "", for: slot)
                if target.serial.isOpen { target.serial.close() }
            }
        }
        onChange?()
    }

    /// Redémarre le dongle : quand il se croit encore relié à un appareil qui l'a oublié, par exemple.
    func resetDongle(for slot: Edge) {
        let target = target(slot)
        if activeSlot == slot { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
        target.pointerAtMacSide = false
        target.dongle = nil
        target.intervalMs = nil
        target.firmwareVersion = nil
        target.diagnostics = nil
        target.lastStatusSummary = nil
        target.reconnect.reset()
        target.serial.resetBoard()
        onChange?()
    }

    /// Demande tout de suite à l'appareil de revenir : relance l'annonce du dongle et exécute la
    /// commande de reconnexion réglée pour ce côté, si elle existe. Appelée du menu et des Réglages.
    func reconnectNow(for slot: Edge) {
        let target = target(slot)
        if activeSlot == slot { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
        log.notice("reconnexion demandée pour \(slot.rawValue, privacy: .public)")
        target.serial.write(Wire.restartAdvertising)
        target.reconnect.noteManualReconnect(at: Date())
        let cmd = prefs.reconnectCommand(for: slot)
        if !cmd.isEmpty { runReconnectCommand(cmd, for: slot) }
        onChange?()
    }

    /// Efface les liens Bluetooth de ce dongle : l'appareil devra oublier « Glisse » et se réappairer.
    func forgetPairing(for slot: Edge) {
        let target = target(slot)
        if activeSlot == slot { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
        target.pointerAtMacSide = false
        target.serial.write(Wire.forgetPairing)
        onChange?()
    }

    func statusText(for slot: Edge) -> String {
        let target = target(slot)
        let device = prefs.device(for: slot).name
        guard target.serial.isOpen, let path = target.serial.path else {
            return NSLocalizedString("Dongle absent", comment: "")
        }
        let name = (path as NSString).lastPathComponent
        guard let dongle = target.dongle else {
            return String(format: NSLocalizedString("Dongle sur %1$@, en attente", comment: ""), name)
        }
        if dongle.paired {
            if let intervalMs = target.intervalMs {
                return String(format: NSLocalizedString("Dongle sur %1$@, relié à l'%2$@ (%3$d ms)", comment: ""), name, device, intervalMs)
            }
            return String(format: NSLocalizedString("Dongle sur %1$@, relié à l'%2$@", comment: ""), name, device)
        }
        if dongle.connected {
            return String(format: NSLocalizedString("Dongle sur %1$@, %2$@ en cours d'appairage", comment: ""), name, device)
        }
        return String(format: NSLocalizedString("Dongle sur %1$@, %2$@ non relié", comment: ""), name, device)
    }

    /// Une ligne de diagnostic quand l'appareil n'est pas relié : d'où vient la coupure et pourquoi
    /// la carte a redémarré. Nil quand il n'y a rien à dire (relié, ou pas encore de statut).
    func diagnosticText(for slot: Edge) -> String? {
        let target = target(slot)
        guard target.serial.isOpen, target.dongle?.paired == false,
              let diagnostics = target.diagnostics else { return nil }
        var parts: [String] = []
        if let reason = diagnostics.disconnectReason, reason > 0 {
            parts.append(String(format: NSLocalizedString("Dernière coupure : %1$@", comment: ""),
                                DisconnectReason.label(reason)))
        }
        if let reset = diagnostics.resetReason, let resetLabel = Self.resetReasonLabel(reset) {
            parts.append(String(format: NSLocalizedString("carte redémarrée : %1$@", comment: ""), resetLabel))
        }
        if let drops = diagnostics.drops, drops > 0 {
            parts.append(String(format: NSLocalizedString("coupures : %1$d", comment: ""), drops))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func resetReasonLabel(_ token: String) -> String? {
        switch token {
        case "sw": return NSLocalizedString("redémarrage demandé", comment: "")
        case "poweron": return NSLocalizedString("mise sous tension", comment: "")
        case "panic": return NSLocalizedString("plantage", comment: "")
        case "int_wdt", "task_wdt", "wdt": return NSLocalizedString("chien de garde", comment: "")
        case "brownout": return NSLocalizedString("chute de tension", comment: "")
        case "deepsleep": return NSLocalizedString("veille profonde", comment: "")
        case "ext": return NSLocalizedString("broche de reset", comment: "")
        case "usb": return NSLocalizedString("USB", comment: "")
        case "jtag": return NSLocalizedString("JTAG", comment: "")
        case "other": return nil
        default: return token
        }
    }

    func canCross(_ slot: Edge) -> Bool {
        let target = target(slot)
        return target.serial.isOpen && (target.dongle?.paired ?? false)
    }

    func toggle() {
        if let slot = activeSlot {
            let target = target(slot)
            returnToMac(yFraction: target.cursor.position.y / target.cursor.size.height,
                        pointerAtMacSide: false, at: parked)
            return
        }
        let slot: Edge? = canCross(lastActiveSlot) ? lastActiveSlot
            : (canCross(lastActiveSlot.opposite) ? lastActiveSlot.opposite : nil)
        guard let slot else { NSSound.beep(); return }
        let location = CGEvent(source: nil)?.location ?? .zero
        let display = Displays.bounds(containing: location) ?? Displays.main
        // Parti par le raccourci : le curseur reste où il était, et il y sera au retour.
        enter(slot, from: display, yFraction: (location.y - display.minY) / display.height, parkAt: location)
    }

    // MARK: - Événements

    private func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        if type == .keyDown || type == .keyUp || type == .flagsChanged {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags.intersection(HotKey.modifierMask)
            if type == .keyDown, hotKeyEnabled, hotKey.matches(keyCode: code, flags: flags) {
                DispatchQueue.main.async { self.toggle() }
                return nil
            }
            guard let slot = activeSlot else { return event }
            // Le clavier suit la souris : tant qu'elle est sur l'appareil, les touches y vont.
            if type == .keyDown, code == 33, flags.contains(.maskCommand) {
                log.notice("⌘[ reçu du clavier du Mac, renvoyé à l'appareil")
            }
            let lineToSend: String?
            switch type {
            case .keyDown: lineToSend = keyboard.press(macKeyCode: code, flags: flags)
            case .keyUp: lineToSend = keyboard.release(macKeyCode: code, flags: flags)
            default: lineToSend = keyboard.flags(flags)
            }
            if let lineToSend { target(slot).serial.write(lineToSend) }
            return nil
        }
        if let slot = activeSlot { return forward(slot, type, event) }
        return watchEdge(type, event)
    }

    /// Sur le Mac : chaque bord a sa garde, évaluée sur le même mouvement. Chacune ne se déclenche que
    /// si le curseur est collé à SON bord et pousse vers l'extérieur.
    private func watchEdge(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        guard type == .mouseMoved else { return event }
        // Depuis une app bloquée (un jeu), le bord ne mène nulle part : on ne compte même pas
        // la poussée, pour qu'elle ne déclenche rien au retour dans une autre app.
        // Le raccourci, lui, passe toujours : c'est un geste voulu.
        if blockedApps.contains(frontmostBundleID) {
            for slot in Edge.allCases { target(slot).edgeGuard.reset() }
            return event
        }
        let location = event.location
        guard let display = Displays.bounds(containing: location) else { return event }
        let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
        for slot in Edge.allCases {
            guard canCross(slot) else { continue }
            // Un autre écran de ce côté : le curseur y passe, ce n'est pas le bord du Mac.
            let beyond = CGPoint(x: slot == .right ? display.maxX + 1 : display.minX - 2, y: location.y)
            if Displays.bounds(containing: beyond) != nil {
                target(slot).edgeGuard.reset()
                continue
            }
            if target(slot).edgeGuard.push(at: location, dx: dx, in: display) {
                enter(slot, from: display, yFraction: (location.y - display.minY) / display.height)
                return nil
            }
        }
        return event
    }

    private func forward(_ slot: Edge, _ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        let target = target(slot)
        // La dissociation souris/curseur ne tient pas pour une app en arrière-plan : on re-parque le curseur
        // quand il dévie de plus d'un demi-point, comme Synergy (sans marteler WindowServer à cause d'une
        // coordonnée fractionnaire). Les deltas de l'événement, eux, restent ceux de la souris.
        if abs(event.location.x - parked.x) > 0.5 || abs(event.location.y - parked.y) > 0.5 {
            CGWarpMouseCursorPosition(parked)
        }
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let raw = CGVector(dx: Double(event.getIntegerValueField(.mouseEventDeltaX)),
                               dy: Double(event.getIntegerValueField(.mouseEventDeltaY)))
            let shaped = target.response.apply(dx: raw.dx, dy: raw.dy)
            switch target.cursor.move(dx: shaped.dx, dy: shaped.dy) {
            case .moved(let ux, let uy):
                if ux != 0 || uy != 0 { target.serial.sendMove(dx: ux, dy: uy) }
            case .returnedToMac(let y):
                DispatchQueue.main.async { self.returnToMac(yFraction: y) }
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if prefs.backButtonSendsBack, event.getIntegerValueField(.mouseEventButtonNumber) == 3 {
                // Un appui = un ⌘[, jamais une touche tenue : iOS répéterait le raccourci jusqu'à la racine.
                guard !backChordDown else { return nil }
                backChordDown = true
                log.notice("bouton arrière → ⌘[")
                target.serial.write(Wire.back)
                let release = DispatchWorkItem { [weak self] in self?.releaseBackChord() }
                backReleaseWork = release
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: release)
                return nil
            }
            if let b = MouseButtons(macButton: event.getIntegerValueField(.mouseEventButtonNumber)) {
                buttons.insert(b)
                target.serial.write(Wire.buttons(buttons))
            }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if event.getIntegerValueField(.mouseEventButtonNumber) == 3, backChordDown {
                releaseBackChord()
                return nil
            }
            if let b = MouseButtons(macButton: event.getIntegerValueField(.mouseEventButtonNumber)) {
                buttons.remove(b)
                target.serial.write(Wire.buttons(buttons))
            }
        case .scrollWheel:
            var dz = Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            var dh = Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            if prefs.invertScroll { dz = -dz; dh = -dh }
            if dz != 0 || dh != 0 { target.serial.sendScroll(dz: dz, dh: dh) }
        default:
            return event
        }
        return nil
    }

    /// Relâche ⌘[ une seule fois, que le bouton remonte ou que le minuteur arrive en premier.
    private func releaseBackChord() {
        guard backChordDown else { return }
        backChordDown = false
        backReleaseWork?.cancel()
        backReleaseWork = nil
        if let slot = activeSlot { target(slot).serial.write(Wire.backRelease) }
    }

    // MARK: - Passages

    private func enter(_ slot: Edge, from display: CGRect, yFraction: Double, parkAt: CGPoint? = nil) {
        let target = target(slot)
        exitDisplay = display
        activeSlot = slot
        lastActiveSlot = slot
        buttons = []
        target.cursor.enter(yFraction: yFraction)
        let device = prefs.device(for: slot).name
        log.notice("→ \(device, privacy: .public), hauteur \(yFraction, format: .fixed(precision: 2))")
        if !target.pointerAtMacSide {
            // Dimensionne la poussée de recalage à l'écran au lieu d'un 4000 fixe qui figeait le
            // curseur près d'une demi-seconde à 15 ms (ou une seconde à 30 ms).
            let sweep = min(max(Int((target.cursor.size.width * 1.25).rounded()), 600), 4000)
            target.serial.write(Wire.move(dx: slot == .right ? -sweep : sweep, dy: 0))
            target.pointerAtMacSide = true
        }
        // Le curseur du Mac ne bouge plus, les deltas continuent d'arriver.
        CGAssociateMouseAndMouseCursorPosition(0)
        CursorHider.hide()
        let rawParked = parkAt ?? CGPoint(x: slot == .right ? display.maxX - 1 : display.minX,
                                          y: display.minY + yFraction * (display.height - 1))
        let clampedX = min(max(rawParked.x.rounded(), display.minX), display.maxX - 1)
        let clampedY = min(max(rawParked.y.rounded(), display.minY), display.maxY - 1)
        parked = CGPoint(x: clampedX, y: clampedY)
        CGWarpMouseCursorPosition(parked)
        shield.show(around: parked)
    }

    /// `at` : où remettre le curseur du Mac ; sinon au bord, à la hauteur `yFraction`.
    private func returnToMac(yFraction: Double, pointerAtMacSide: Bool = true, at point: CGPoint? = nil) {
        guard let slot = activeSlot else { return }
        let target = target(slot)
        log.notice("→ Mac, hauteur \(yFraction, format: .fixed(precision: 2)), pointeur iOS au bord : \(pointerAtMacSide)")
        target.pointerAtMacSide = pointerAtMacSide
        target.serial.write(Wire.release)
        buttons = []
        backChordDown = false
        backReleaseWork?.cancel()
        backReleaseWork = nil
        _ = keyboard.releaseAll()
        activeSlot = nil
        target.edgeGuard.reset()
        let display = exitDisplay == .zero ? Displays.main : exitDisplay
        let x = slot == .right ? display.maxX - 2 : display.minX + 1
        let y = display.minY + min(max(yFraction, 0), 1) * (display.height - 1)
        CGWarpMouseCursorPosition(point ?? CGPoint(x: x, y: y))
        CGAssociateMouseAndMouseCursorPosition(1)
        CursorHider.show()
        shield.hide()
    }

    // MARK: - Dongle

    /// Le port d'un dongle a été fermé, rouvert ou sa carte redémarrée : l'état Bluetooth connu de ce
    /// côté ne vaut plus rien, et si la souris y est, elle revient sur le Mac. L'autre dongle n'est pas touché.
    private func serialStateChanged(_ slot: Edge) {
        let target = target(slot)
        target.dongle = nil
        target.intervalMs = nil
        target.firmwareVersion = nil
        target.lastStatusSummary = nil
        target.reconnect.noteBoardReset(at: Date())
        if activeSlot == slot { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
        target.pointerAtMacSide = false
        log.notice("état série réinitialisé pour \(slot.rawValue, privacy: .public) (ouvert : \(target.serial.isOpen))")
        onChange?()
    }

    private func received(_ line: String, from slot: Edge) {
        let target = target(slot)
        switch Wire.parse(line) {
        case .status(let paired, let connected):
            let previousDongle = target.dongle
            let previousInterval = target.intervalMs
            target.dongle = (paired, connected)
            let interval = Wire.interval(in: line)
            target.intervalMs = interval
            let version = Wire.version(in: line)
            target.firmwareVersion = version
            let adv = Wire.isAdvertising(in: line)
            let bonds = Wire.bonds(in: line)
            let diagnostics = DongleDiagnostics.parse(line)
            // L'uptime repart de zéro quand la carte redémarre (reset demandé, chien de garde, plantage) :
            // on le journalise avec la cause, pour distinguer un redémarrage voulu d'une carte qui lâche.
            if let before = target.diagnostics?.uptime, let now = diagnostics?.uptime, now < before {
                let cause = diagnostics?.resetReason ?? "?"
                log.notice("la carte de \(slot.rawValue, privacy: .public) a redémarré (\(cause, privacy: .public))")
            }
            target.diagnostics = diagnostics
            let advText = adv.map { $0 ? "1" : "0" } ?? "?"
            let reason = diagnostics?.disconnectReason

            let summary = [
                "v=\(version ?? "?")",
                "paired=\(paired ? 1 : 0)",
                "connected=\(connected ? 1 : 0)",
                "interval=\(interval.map(String.init) ?? "?")",
                "bonds=\(bonds.map(String.init) ?? "?")",
                "adv=\(advText)",
                "reason=\(reason.map(DisconnectReason.label) ?? "?")",
                "restarts=\(diagnostics?.advRestarts.map(String.init) ?? "?")",
                "advfail=\(diagnostics?.advStartFailures.map(String.init) ?? "?")",
                "nfail=\(diagnostics?.notifyFailures.map(String.init) ?? "?")",
                "reset=\(diagnostics?.resetReason ?? "?")",
                "drops=\(diagnostics?.drops.map(String.init) ?? "?")",
                "dropup=\(diagnostics?.dropUptime.map(String.init) ?? "?")",
                "addr=\(diagnostics?.address ?? "?")",
            ].joined(separator: " ")
            let summaryChanged = summary != target.lastStatusSummary
            if summaryChanged {
                target.lastStatusSummary = summary
                let rssiText = diagnostics?.rssi.map(String.init) ?? "?"
                log.notice("statut \(slot.rawValue, privacy: .public) : \(summary, privacy: .public) rssi=\(rssiText, privacy: .public)")
            }

            let now = Date()
            let cmd = prefs.reconnectCommand(for: slot)
            let action = target.reconnect.evaluate(
                connected: connected,
                paired: paired,
                advertising: adv,
                userActive: Self.isUserActive(),
                hasCommand: !cmd.isEmpty,
                commandInFlight: target.isReconnecting,
                supportsAdvRestart: Self.supportsAdvRestart(version: version),
                at: now
            )
            switch action {
            case .none:
                break
            case .restartAdvertising:
                let down = target.reconnect.disconnectedSince.map { Int(now.timeIntervalSince($0)) } ?? 0
                log.notice("relance annonce Bluetooth pour \(slot.rawValue, privacy: .public) (déconnecté depuis \(down) s)")
                target.serial.write(Wire.restartAdvertising)
            case .runCommand:
                runReconnectCommand(cmd, for: slot)
            case .resetBoard:
                let down = target.reconnect.disconnectedSince.map { Int(now.timeIntervalSince($0)) } ?? 0
                log.notice("reset de la carte pour \(slot.rawValue, privacy: .public) (connected=\(connected ? 1 : 0), paired=\(paired ? 1 : 0), adv=\(advText, privacy: .public), raison \(reason.map(DisconnectReason.label) ?? "?", privacy: .public), déconnecté depuis \(down) s)")
                target.serial.resetBoard()
            }
            let stateChanged = summaryChanged
                || previousDongle?.paired != paired
                || previousDongle?.connected != connected
                || previousInterval != interval
            if stateChanged { onChange?() }
        case .paired(let paired):
            target.dongle = (paired, paired || (target.dongle?.connected ?? false))
            log.notice("appairage \(slot.rawValue, privacy: .public) : paired=\(paired ? 1 : 0)")
            if !paired {
                if activeSlot == slot { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
                target.pointerAtMacSide = false
            }
            onChange?()
        case nil:
            return
        }
    }

    private static func isUserActive() -> Bool {
        if let dict = CGSessionCopyCurrentDictionary() as? [String: Any],
           let locked = dict["CGSSessionScreenIsLocked"] as? Bool, locked {
            return false
        }
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return true }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 300
    }

    private static func supportsAdvRestart(version: String?) -> Bool {
        guard let version else { return false }
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        return parts[0] > 0 || (parts[0] == 0 && parts[1] >= 5)
    }

    /// Commande shell optionnelle (`leftReconnectCommand` / `rightReconnectCommand`, vide par défaut),
    /// déclenchée par `ReconnectPolicy` tant que le dongle reste non relié. Coupée au bout de 15 s.
    private func runReconnectCommand(_ cmd: String, for slot: Edge) {
        let target = target(slot)
        guard !cmd.isEmpty, !target.isReconnecting else { return }
        target.isReconnecting = true
        log.notice("reconnexion Bluetooth via commande pour \(slot.rawValue, privacy: .public)")

        reconnectQueue.async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", cmd]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let timeoutWork = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeoutWork)

            var status: Int32 = -1
            var output = ""
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timeoutWork.cancel()
                status = process.terminationStatus
                output = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } catch {
                timeoutWork.cancel()
                output = error.localizedDescription
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.target(slot).isReconnecting = false
                log.notice("reconnexion \(slot.rawValue, privacy: .public) (code \(status)) : \(output, privacy: .public)")
            }
        }
    }
}

extension Edge {
    var opposite: Edge { self == .right ? .left : .right }
}

/// Les écrans en coordonnées CoreGraphics (origine en haut à gauche de l'écran principal, y vers le bas).
enum Displays {
    static var main: CGRect { CGDisplayBounds(CGMainDisplayID()) }

    static func bounds(containing point: CGPoint) -> CGRect? {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        for id in ids.prefix(Int(count)) {
            let b = CGDisplayBounds(id)
            if b.contains(point) { return b }
        }
        return nil
    }
}
