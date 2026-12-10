import AppKit
import GlisseCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let controller = Controller()
    private let settingsWindow = SettingsWindow()
    private var grantPanel: DragToGrantPanel?
    /// « Plus tard » a été cliqué : ne pas rouvrir le panneau tant que l'état n'a pas changé.
    private var grantPanelDismissed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.imagePosition = .imageOnly
        controller.onChange = { [weak self] in self?.refresh() }
        controller.start()
        refresh()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }

    /// Le tap ne tourne pas : c'est l'Accessibilité qui manque (ou qui n'a pas été prise en compte).
    private var needsAccessibility: Bool { !EventTap.isTrusted || !controller.isListening }

    private func refresh() {
        // L'Accessibilité manque : le panneau de glisser-déposer s'affiche (sauf « Plus tard »).
        // Elle arrive : il se ferme tout seul.
        if needsAccessibility {
            if !grantPanelDismissed { showGrantPanel() }
        } else {
            grantPanel?.dismissIfVisible()
            grantPanelDismissed = false
        }
        let device = Preferences.shared.device
        // L'iPad a moins de variantes que l'iPhone dans SF Symbols : on essaie plusieurs noms, du plus
        // précis au plus simple, et le premier qui existe sur ce macOS est affiché.
        let symbols: [String]
        let hint: String
        if needsAccessibility {
            symbols = ["hand.raised.slash"]
            hint = NSLocalizedString("Glisse : autorise l'Accessibilité dans Réglages Système", comment: "")
        } else if !controller.serial.isOpen {
            symbols = device == .iPad
                ? ["ipad.gen2.landscape.slash", "ipad.gen1.landscape.slash", "ipad.gen2.slash"]
                : ["iphone.slash"]
            hint = NSLocalizedString("Glisse : dongle absent", comment: "")
        } else if !controller.canCross {
            symbols = device == .iPad
                ? ["ipad.gen2.landscape.badge.exclamationmark", "ipad.landscape.badge.exclamationmark", "ipad.gen2.badge.exclamationmark"]
                : ["iphone.badge.exclamationmark"]
            hint = String(format: NSLocalizedString("Glisse : %1$@ non relié", comment: ""), device.name)
        } else if controller.side == .phone {
            symbols = device == .iPad
                ? ["ipad.and.arrow.forward"]
                : ["iphone.gen3.radiowaves.left.and.right", "iphone.radiowaves.left.and.right"]
            hint = String(format: NSLocalizedString("Glisse : la souris est sur l'%1$@", comment: ""), device.name)
        } else {
            symbols = [device == .iPad ? "ipad.gen2.landscape" : "iphone"]
            hint = NSLocalizedString("Glisse : prêt, pousse le curseur au bord", comment: "")
        }
        statusItem.button?.image = menuBarImage(symbols, hint: hint, device: device)
        statusItem.button?.toolTip = hint
        statusItem.menu = buildMenu()
    }

    /// Le premier symbole que ce macOS connaît ; le contour de l'appareil en dernier recours.
    /// L'iPad est toujours couché, y compris les variantes qui n'existent qu'en portrait.
    private func menuBarImage(_ symbols: [String], hint: String, device: Device) -> NSImage? {
        for name in symbols + [device == .iPad ? "ipad.gen2.landscape" : "iphone"] {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: hint) {
                let shown = device == .iPad ? landscape(image) : image
                shown.isTemplate = true
                return shown
            }
        }
        return nil
    }

    /// Couche un symbole iPad resté en portrait, sans le redimensionner ni perdre sa finesse.
    private func landscape(_ image: NSImage) -> NSImage {
        guard image.size.height > image.size.width else { return image }
        let size = NSSize(width: image.size.height, height: image.size.width)
        let rotated = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current else { return false }
            context.cgContext.translateBy(x: rect.midX, y: rect.midY)
            context.cgContext.rotate(by: -.pi / 2)
            image.draw(in: NSRect(x: -image.size.width / 2, y: -image.size.height / 2,
                                  width: image.size.width, height: image.size.height))
            return true
        }
        rotated.isTemplate = true
        return rotated
    }

    private func buildMenu() -> NSMenu {
        let device = Preferences.shared.device.name
        let menu = NSMenu()
        let stateText = controller.side == .phone
            ? String(format: NSLocalizedString("La souris est sur l'%1$@", comment: ""), device)
            : NSLocalizedString("La souris est sur le Mac", comment: "")
        let state = NSMenuItem(title: stateText, action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        let dongle = NSMenuItem(title: controller.statusText, action: nil, keyEquivalent: "")
        dongle.isEnabled = false
        menu.addItem(dongle)
        if needsAccessibility {
            let warn = NSMenuItem(title: NSLocalizedString("Sans Accessibilité, Glisse voit la souris mais ne peut pas la retenir", comment: ""), action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
            let perm = NSMenuItem(title: NSLocalizedString("Autoriser Glisse dans Accessibilité…", comment: ""), action: #selector(openAccessibility), keyEquivalent: "")
            perm.target = self
            menu.addItem(perm)
        }
        menu.addItem(.separator())

        let toggleTitle = controller.side == .phone
            ? NSLocalizedString("Revenir au Mac", comment: "")
            : String(format: NSLocalizedString("Passer sur l'%1$@", comment: ""), device)
        let toggle = NSMenuItem(title: toggleTitle, action: #selector(toggleSide),
                                keyEquivalent: KeyLabel.menuEquivalent(for: controller.hotKey.keyCode))
        toggle.keyEquivalentModifierMask = KeyLabel.menuModifiers(controller.hotKey.flags)
        toggle.target = self
        toggle.isEnabled = controller.canCross || controller.side == .phone
        menu.addItem(toggle)

        let edgeTitle = NSLocalizedString("Sortie du curseur", comment: "")
        let edgeItem = NSMenuItem(title: edgeTitle, action: nil, keyEquivalent: "")
        let edgeMenu = NSMenu(title: edgeTitle)
        for edge in [Edge.left, Edge.right] {
            let title = edge == .left
                ? NSLocalizedString("Bord gauche", comment: "")
                : NSLocalizedString("Bord droit", comment: "")
            let item = NSMenuItem(title: title, action: #selector(chooseEdge(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = edge.rawValue
            item.state = Preferences.shared.edge == edge ? .on : .off
            edgeMenu.addItem(item)
        }
        edgeItem.submenu = edgeMenu
        menu.addItem(edgeItem)
        menu.addItem(.separator())

        let settings = NSMenuItem(title: NSLocalizedString("Réglages…", comment: ""), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let login = NSMenuItem(title: NSLocalizedString("Ouvrir à l'ouverture de session", comment: ""), action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        let reset = NSMenuItem(title: NSLocalizedString("Redémarrer le dongle", comment: ""), action: #selector(resetDongle), keyEquivalent: "")
        reset.target = self
        reset.isEnabled = controller.serial.isOpen
        menu.addItem(reset)
        let forget = NSMenuItem(title: NSLocalizedString("Oublier l'appairage du dongle…", comment: ""), action: #selector(forgetPairing), keyEquivalent: "")
        forget.target = self
        forget.isEnabled = controller.serial.isOpen
        menu.addItem(forget)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: NSLocalizedString("Quitter Glisse", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }

    @objc private func toggleSide() { controller.toggle() }

    /// Changer le bord de sortie depuis la barre des menus, sans ouvrir les Réglages.
    @objc private func chooseEdge(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let edge = Edge(rawValue: raw) else { return }
        Preferences.shared.edge = edge
        controller.applyPreferences()
        refresh()
    }

    @objc private func openSettings() {
        settingsWindow.show(SettingsActions(
            status: { [weak self] in self?.controller.statusText ?? "" },
            apply: { [weak self] in self?.controller.applyPreferences(); self?.refresh() },
            forgetPairing: { [weak self] in self?.forgetPairing() },
            resetDongle: { [weak self] in self?.controller.resetDongle() },
            setHotKeyEnabled: { [weak self] on in self?.controller.hotKeyEnabled = on }))
    }

    /// Irréversible côté dongle : l'appareil devra oublier « Glisse » et se réappairer. On demande d'abord.
    @objc private func forgetPairing() {
        let device = Preferences.shared.device.name
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Oublier l'appairage du dongle ?", comment: "")
        alert.informativeText = String(format: NSLocalizedString("Le dongle efface ses liens Bluetooth. Il faudra ensuite oublier « Glisse » dans les réglages Bluetooth de l'%1$@ et le réappairer depuis AssistiveTouch.", comment: ""), device)
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Oublier", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Annuler", comment: ""))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        controller.serial.write(Wire.forgetPairing)
    }

    @objc private func resetDongle() { controller.resetDongle() }

    /// macOS 13 et suivants gèrent l'ouverture au lancement via ServiceManagement : pas de plist à écrire.
    /// Si l'utilisateur doit encore approuver l'élément, on ouvre directement Réglages › Général › Ouverture.
    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled, .requiresApproval:
                try service.unregister()
            default:
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Impossible de modifier l'ouverture au démarrage", comment: "")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        refresh()
    }

    @objc private func openAccessibility() {
        // Le panneau de glisser-déposer par-dessus le panneau Accessibilité ouvert : on dépose
        // l'icône sur la liste, puis on coche. Glisse ne passe jamais au premier plan.
        grantPanelDismissed = false
        showGrantPanel()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showGrantPanel() {
        if grantPanel == nil {
            let panel = DragToGrantPanel()
            panel.onDismiss = { [weak self] in self?.grantPanelDismissed = true }
            grantPanel = panel
        }
        grantPanel?.show()
    }
}
