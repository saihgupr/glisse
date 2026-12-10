import AppKit
import CoreGraphics
import GlisseCore

/// Où est la souris.
enum Side: Equatable {
    case mac
    case phone
}

/// Le chef d'orchestre : regarde le curseur, passe sur l'iPhone au bord, y envoie la souris, revient.
final class Controller {
    private(set) var side: Side = .mac { didSet { if side != oldValue { onChange?() } } }
    private(set) var dongle: (paired: Bool, connected: Bool)?
    var onChange: (() -> Void)?

    let serial: SerialPort
    private var tap: EventTap!
    private var edgeGuard: EdgeGuard
    private var cursor: PhoneCursor
    private var response: Response
    private var buttons: MouseButtons = []
    /// Le bouton arrière est tenu et sert de ⌘[ : il ne doit pas partir comme un clic de souris.
    private var backChordDown = false
    /// Le relâchement programmé de ⌘[, pour qu'un appui reste un appui même si le bouton ne remonte pas.
    private var backReleaseWork: DispatchWorkItem?
    private var keyboard = KeyboardState()
    private(set) var intervalMs: Int?
    /// L'écran et la hauteur où le curseur a quitté le Mac, pour le remettre au même endroit.
    private var exitDisplay: CGRect = .zero
    private let prefs = Preferences.shared
    private let shield = Shield()
    /// Où le curseur du Mac est parqué pendant que la souris est sur l'iPhone.
    private var parked: CGPoint = .zero
    /// Depuis quand le dongle se dit non relié en Bluetooth ; au-delà d'un délai, reset de la carte.
    private var disconnectedSince: Date?

    /// Le raccourci qui bascule à la main (⌃⌥⌘P par défaut), réglable.
    private(set) var hotKey = Preferences.shared.hotKey
    /// Suspendu pendant qu'on enregistre un nouveau raccourci dans les Réglages.
    var hotKeyEnabled = true
    /// Le tap tourne-t-il ? Sinon macOS refuse l'Accessibilité, ou le tap n'a pas pu se créer.
    var isListening: Bool { tap.isRunning }

    init() {
        serial = SerialPort(preferredPath: { Preferences.shared.portPath })
        edgeGuard = EdgeGuard(edge: prefs.edge, resistance: prefs.resistance)
        cursor = PhoneCursor(size: prefs.phoneSize, macSide: prefs.edge.opposite, gain: 1, returnResistance: prefs.returnResistance)
        response = Response(gain: prefs.gain, linearity: prefs.linearity)
        // Pas de `self?.handle(…) ?? event` : le chaînage optionnel aplatit le nil qui veut dire « avaler »,
        // et l'événement passait. Un nil de handle doit rester un nil.
        tap = EventTap { [weak self] type, event in
            guard let self else { return event }
            return self.handle(type, event)
        }
        serial.onLine = { [weak self] line in self?.received(line) }
        serial.onStateChange = { [weak self] in
            guard let self else { return }
            // Port fermé, rouvert ou carte redémarrée par le chien de garde : l'état Bluetooth
            // connu ne vaut plus rien, et si la souris est sur l'appareil elle revient sur le Mac.
            self.dongle = nil
            self.intervalMs = nil
            self.disconnectedSince = nil
            if self.side == .phone { self.returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
            self.phonePointerAtMacSide = false
            self.onChange?()
        }
    }

    func start() {
        CursorHider.allowHidingInBackground()
        serial.start()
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
        let newEdge = prefs.edge
        // Changer de côté pendant que la souris est sur l'appareil laisserait le curseur virtuel sur
        // l'ancienne géométrie : on rentre d'abord, et le nouveau côté sert au passage suivant.
        if side == .phone, newEdge != edgeGuard.edge {
            returnToMac(yFraction: cursor.position.y / cursor.size.height, pointerAtMacSide: false)
        }
        edgeGuard = EdgeGuard(edge: newEdge, resistance: prefs.resistance)
        response = Response(gain: prefs.gain, linearity: prefs.linearity)
        hotKey = prefs.hotKey
        // Changer la taille ou le côté en plein vol perdrait la position estimée : on ne remplace le curseur
        // virtuel que sur le Mac.
        if side == .mac {
            cursor = PhoneCursor(size: prefs.phoneSize, macSide: prefs.edge.opposite, gain: 1, returnResistance: prefs.returnResistance)
        }
    }

    /// Redémarre le dongle : quand il se croit encore relié à un iPhone qui l'a oublié, par exemple.
    func resetDongle() {
        if side == .phone { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
        phonePointerAtMacSide = false
        dongle = nil
        intervalMs = nil
        serial.resetBoard()
        onChange?()
    }

    var statusText: String {
        let device = prefs.device.name
        guard serial.isOpen, let path = serial.path else { return NSLocalizedString("Dongle absent", comment: "") }
        let name = (path as NSString).lastPathComponent
        guard let dongle else { return String(format: NSLocalizedString("Dongle sur %1$@, en attente", comment: ""), name) }
        if dongle.paired {
            if let intervalMs {
                return String(format: NSLocalizedString("Dongle sur %1$@, relié à l'%2$@ (%3$d ms)", comment: ""), name, device, intervalMs)
            }
            return String(format: NSLocalizedString("Dongle sur %1$@, relié à l'%2$@", comment: ""), name, device)
        }
        if dongle.connected {
            return String(format: NSLocalizedString("Dongle sur %1$@, %2$@ en cours d'appairage", comment: ""), name, device)
        }
        return String(format: NSLocalizedString("Dongle sur %1$@, %2$@ non relié", comment: ""), name, device)
    }

    var canCross: Bool { serial.isOpen && (dongle?.paired ?? false) }

    func toggle() {
        switch side {
        case .mac:
            guard canCross else { NSSound.beep(); return }
            let location = CGEvent(source: nil)?.location ?? .zero
            let display = Displays.bounds(containing: location) ?? Displays.main
            // Parti par le raccourci : le curseur reste où il était, et il y sera au retour.
            enterPhone(from: display, yFraction: (location.y - display.minY) / display.height, parkAt: location)
        case .phone:
            returnToMac(yFraction: cursor.position.y / cursor.size.height, pointerAtMacSide: false, at: parked)
        }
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
            guard side == .phone else { return event }
            // Le clavier suit la souris : tant qu'elle est sur l'iPhone, les touches y vont.
            if type == .keyDown, code == 33, flags.contains(.maskCommand) {
                log.notice("⌘[ reçu du clavier du Mac, renvoyé à l'iPhone")
            }
            let lineToSend: String?
            switch type {
            case .keyDown: lineToSend = keyboard.press(macKeyCode: code, flags: flags)
            case .keyUp: lineToSend = keyboard.release(macKeyCode: code, flags: flags)
            default: lineToSend = keyboard.flags(flags)
            }
            if let lineToSend { serial.write(lineToSend) }
            return nil
        }
        switch side {
        case .mac: return watchEdge(type, event)
        case .phone: return forward(type, event)
        }
    }

    private func watchEdge(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        guard type == .mouseMoved, canCross else { return event }
        let location = event.location
        guard let display = Displays.bounds(containing: location) else { return event }
        // Un autre écran de ce côté : le curseur y passe, ce n'est pas le bord du Mac.
        let beyond = CGPoint(x: prefs.edge == .right ? display.maxX + 1 : display.minX - 2, y: location.y)
        if Displays.bounds(containing: beyond) != nil { edgeGuard.reset(); return event }
        let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
        if edgeGuard.push(at: location, dx: dx, in: display) {
            enterPhone(from: display, yFraction: (location.y - display.minY) / display.height)
            return nil
        }
        return event
    }

    private func forward(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        // La dissociation souris/curseur ne tient pas pour une app en arrière-plan : on re-parque le curseur
        // à chaque événement, comme Synergy. Les deltas de l'événement, eux, restent ceux de la souris.
        if event.location != parked { CGWarpMouseCursorPosition(parked) }
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let raw = CGVector(dx: Double(event.getIntegerValueField(.mouseEventDeltaX)),
                               dy: Double(event.getIntegerValueField(.mouseEventDeltaY)))
            let shaped = response.apply(dx: raw.dx, dy: raw.dy)
            switch cursor.move(dx: shaped.dx, dy: shaped.dy) {
            case .moved(let ux, let uy):
                if ux != 0 || uy != 0 { serial.write(Wire.move(dx: ux, dy: uy)) }
            case .returnedToMac(let y):
                DispatchQueue.main.async { self.returnToMac(yFraction: y) }
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if prefs.backButtonSendsBack, event.getIntegerValueField(.mouseEventButtonNumber) == 3 {
                // Un appui = un ⌘[, jamais une touche tenue : iOS répéterait le raccourci jusqu'à la racine.
                guard !backChordDown else { return nil }
                backChordDown = true
                log.notice("bouton arrière → ⌘[")
                serial.write(Wire.back)
                let release = DispatchWorkItem { [weak self] in self?.releaseBackChord() }
                backReleaseWork = release
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: release)
                return nil
            }
            if let b = MouseButtons(macButton: event.getIntegerValueField(.mouseEventButtonNumber)) {
                buttons.insert(b)
                serial.write(Wire.buttons(buttons))
            }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if event.getIntegerValueField(.mouseEventButtonNumber) == 3, backChordDown {
                releaseBackChord()
                return nil
            }
            if let b = MouseButtons(macButton: event.getIntegerValueField(.mouseEventButtonNumber)) {
                buttons.remove(b)
                serial.write(Wire.buttons(buttons))
            }
        case .scrollWheel:
            var dz = Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            var dh = Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            if prefs.invertScroll { dz = -dz; dh = -dh }
            if dz != 0 || dh != 0 { serial.write(Wire.scroll(dz: dz, dh: dh)) }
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
        serial.write(Wire.backRelease)
    }

    // MARK: - Passages

    /// Le vrai pointeur iOS est-il collé au bord côté Mac ? Oui juste après un retour par le bord ; non au
    /// premier passage, après ⌃⌥⌘P ou une reconnexion du dongle : on l'y envoie alors d'une grande poussée.
    private var phonePointerAtMacSide = false

    private func enterPhone(from display: CGRect, yFraction: Double, parkAt: CGPoint? = nil) {
        exitDisplay = display
        side = .phone
        buttons = []
        cursor.enter(yFraction: yFraction)
        log.notice("→ iPhone, hauteur \(yFraction, format: .fixed(precision: 2))")
        if !phonePointerAtMacSide {
            serial.write(Wire.move(dx: prefs.edge == .right ? -4000 : 4000, dy: 0))
            phonePointerAtMacSide = true
        }
        // Le curseur du Mac ne bouge plus, les deltas continuent d'arriver.
        CGAssociateMouseAndMouseCursorPosition(0)
        CursorHider.hide()
        let x = prefs.edge == .right ? display.maxX - 1 : display.minX
        parked = parkAt ?? CGPoint(x: x, y: display.minY + yFraction * display.height)
        CGWarpMouseCursorPosition(parked)
        shield.show(around: parked)
    }

    /// `at` : où remettre le curseur du Mac ; sinon au bord, à la hauteur `yFraction`.
    private func returnToMac(yFraction: Double, pointerAtMacSide: Bool = true, at point: CGPoint? = nil) {
        guard side == .phone else { return }
        log.notice("→ Mac, hauteur \(yFraction, format: .fixed(precision: 2)), pointeur iOS au bord : \(pointerAtMacSide)")
        phonePointerAtMacSide = pointerAtMacSide
        serial.write(Wire.release)
        buttons = []
        backChordDown = false
        backReleaseWork?.cancel()
        backReleaseWork = nil
        _ = keyboard.releaseAll()
        side = .mac
        edgeGuard.reset()
        let display = exitDisplay == .zero ? Displays.main : exitDisplay
        let x = prefs.edge == .right ? display.maxX - 2 : display.minX + 1
        let y = display.minY + min(max(yFraction, 0), 1) * (display.height - 1)
        CGWarpMouseCursorPosition(point ?? CGPoint(x: x, y: y))
        CGAssociateMouseAndMouseCursorPosition(1)
        CursorHider.show()
        shield.hide()
    }

    private func received(_ line: String) {
        switch Wire.parse(line) {
        case .status(let paired, let connected):
            dongle = (paired, connected)
            intervalMs = Wire.interval(in: line)
            if connected {
                disconnectedSince = nil
            } else if let since = disconnectedSince {
                // Non relié depuis longtemps : si l'iPad dort ou est éteint, rien à perdre ;
                // si le dongle a raté la reprise de l'annonce Bluetooth après une coupure
                // (l'iPad ne le reverra jamais, il fallait débrancher), le reset la relance.
                // Les liens Bluetooth sont gardés, et un appareil absent se reconnectera.
                if Date().timeIntervalSince(since) >= 120 {
                    log.notice("dongle non relié depuis longtemps : reset, au cas où l'annonce serait coincée")
                    serial.resetBoard()
                    disconnectedSince = Date()
                }
            } else {
                disconnectedSince = Date()
            }
        case .paired(let paired):
            dongle = (paired, paired || (dongle?.connected ?? false))
            if !paired {
                if side == .phone { returnToMac(yFraction: 0.5, pointerAtMacSide: false) }
                phonePointerAtMacSide = false
            }
        case nil:
            return
        }
        onChange?()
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
