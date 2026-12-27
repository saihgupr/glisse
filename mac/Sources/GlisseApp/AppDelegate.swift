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

    /// Les deux côtés, dans l'ordre d'affichage.
    private let slots = Edge.allCases

    /// La ligne d'état d'un dongle : « appareil : état ».
    private func slotLine(_ slot: Edge) -> String {
        String(format: NSLocalizedString("%1$@ : %2$@", comment: ""),
               Preferences.shared.device(for: slot).name, controller.statusText(for: slot))
    }

    private func other(_ slot: Edge) -> Edge { slot == .left ? .right : .left }

    private func refresh() {
        // L'Accessibilité manque : le panneau de glisser-déposer s'affiche (sauf « Plus tard »).
        // Elle arrive : il se ferme tout seul.
        if needsAccessibility {
            if !grantPanelDismissed { showGrantPanel() }
        } else {
            grantPanel?.dismissIfVisible()
            grantPanelDismissed = false
        }
        let active = controller.activeSlot
        // L'icône montre l'appareil du côté où est la souris ; sur le Mac, celui du dernier côté utilisé.
        let shownSlot = active ?? controller.lastActiveSlot
        // Chaque dongle a sa ligne : elle sert d'infobulle et de description pour VoiceOver.
        let slotStatus = slots.map(slotLine).joined(separator: "\n")
        let openSlots = slots.filter { controller.serial(for: $0).isOpen }

        // L'iPad a moins de variantes que l'iPhone dans SF Symbols : on essaie plusieurs noms, du plus
        // précis au plus simple, et le premier qui existe sur ce macOS est affiché.
        let symbols: [String]
        let hint: String
        let device: Device
        if needsAccessibility {
            device = Preferences.shared.device(for: shownSlot)
            symbols = ["hand.raised.slash"]
            hint = NSLocalizedString("Glisse : autorise l'Accessibilité dans Réglages Système", comment: "")
        } else if openSlots.isEmpty {
            device = Preferences.shared.device(for: shownSlot)
            symbols = device == .iPad
                ? ["ipad.gen2.landscape.slash", "ipad.gen1.landscape.slash", "ipad.gen2.slash"]
                : ["iphone.slash"]
            // Les deux lignes disent lequel des deux dongles manque.
            hint = slotStatus
        } else if !openSlots.contains(where: { controller.canCross($0) }) {
            device = Preferences.shared.device(for: openSlots[0])
            symbols = device == .iPad
                ? ["ipad.gen2.landscape.badge.exclamationmark", "ipad.landscape.badge.exclamationmark", "ipad.gen2.badge.exclamationmark"]
                : ["iphone.badge.exclamationmark"]
            hint = String(format: NSLocalizedString("Glisse : %1$@ non relié", comment: ""), device.name)
        } else if let active {
            device = Preferences.shared.device(for: active)
            symbols = device == .iPad
                ? ["ipad.and.arrow.forward"]
                : ["iphone.gen3.radiowaves.left.and.right", "iphone.radiowaves.left.and.right"]
            hint = String(format: NSLocalizedString("Glisse : la souris est sur l'%1$@", comment: ""), device.name)
        } else {
            device = Preferences.shared.device(for: shownSlot)
            symbols = [device == .iPad ? "ipad.gen2.landscape" : "iphone"]
            hint = NSLocalizedString("Glisse : prêt, pousse le curseur au bord", comment: "")
        }
        statusItem.button?.image = menuBarImage(symbols, hint: hint, device: device)
        // Sans l'Accessibilité, l'infobulle dit quoi faire ; sinon, une ligne d'état par dongle.
        statusItem.button?.toolTip = needsAccessibility ? hint : slotStatus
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
        let menu = NSMenu()
        let active = controller.activeSlot
        let stateText = active.map { String(format: NSLocalizedString("La souris est sur l'%1$@", comment: ""), Preferences.shared.device(for: $0).name) }
            ?? NSLocalizedString("La souris est sur le Mac", comment: "")
        let state = NSMenuItem(title: stateText, action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        // Un état par dongle, en lecture seule.
        for slot in slots {
            let item = NSMenuItem(title: slotLine(slot), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if needsAccessibility {
            let warn = NSMenuItem(title: NSLocalizedString("Sans Accessibilité, Glisse voit la souris mais ne peut pas la retenir", comment: ""), action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
            let perm = NSMenuItem(title: NSLocalizedString("Autoriser Glisse dans Accessibilité…", comment: ""), action: #selector(openAccessibility), keyEquivalent: "")
            perm.target = self
            menu.addItem(perm)
        }
        menu.addItem(.separator())

        // On revient au Mac si la souris y est déjà ; sinon on va vers le côté qu'on peut rejoindre.
        let target = active ?? (controller.canCross(controller.lastActiveSlot) ? controller.lastActiveSlot : other(controller.lastActiveSlot))
        let toggleTitle = active != nil
            ? NSLocalizedString("Revenir au Mac", comment: "")
            : String(format: NSLocalizedString("Passer sur l'%1$@", comment: ""), Preferences.shared.device(for: target).name)
        let hotKey = Preferences.shared.hotKey
        let toggle = NSMenuItem(title: toggleTitle, action: #selector(toggleSide),
                                keyEquivalent: KeyLabel.menuEquivalent(for: hotKey.keyCode))
        toggle.keyEquivalentModifierMask = KeyLabel.menuModifiers(hotKey.flags)
        toggle.target = self
        toggle.isEnabled = active != nil || slots.contains { controller.canCross($0) }
        menu.addItem(toggle)
        menu.addItem(.separator())

        let settings = NSMenuItem(title: NSLocalizedString("Réglages…", comment: ""), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let login = NSMenuItem(title: NSLocalizedString("Ouvrir à l'ouverture de session", comment: ""), action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        // Chaque dongle a son sous-menu : on ne redémarre ou n'oublie que celui qu'on vise.
        for slot in slots {
            let title = slot == .left
                ? NSLocalizedString("Dongle de gauche", comment: "")
                : NSLocalizedString("Dongle de droite", comment: "")
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            let open = controller.serial(for: slot).isOpen
            let reconnect = NSMenuItem(title: NSLocalizedString("Reconnecter l'appareil", comment: ""), action: #selector(reconnectNow(_:)), keyEquivalent: "")
            reconnect.target = self
            reconnect.representedObject = slot.rawValue
            reconnect.isEnabled = open
            submenu.addItem(reconnect)
            let reset = NSMenuItem(title: NSLocalizedString("Redémarrer le dongle", comment: ""), action: #selector(resetDongle(_:)), keyEquivalent: "")
            reset.target = self
            reset.representedObject = slot.rawValue
            reset.isEnabled = open
            submenu.addItem(reset)
            let forget = NSMenuItem(title: NSLocalizedString("Oublier l'appairage du dongle…", comment: ""), action: #selector(forgetPairing(_:)), keyEquivalent: "")
            forget.target = self
            forget.representedObject = slot.rawValue
            forget.isEnabled = open
            submenu.addItem(forget)
            parent.submenu = submenu
            menu.addItem(parent)
        }
        menu.addItem(.separator())

        let quit = NSMenuItem(title: NSLocalizedString("Quitter Glisse", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }

    @objc private func toggleSide() { controller.toggle() }

    @objc private func openSettings() {
        settingsWindow.show(SettingsActions(
            status: { [weak self] slot in self?.controller.statusText(for: slot) ?? "" },
            diagnostic: { [weak self] slot in self?.controller.diagnosticText(for: slot) },
            apply: { [weak self] in self?.controller.applyPreferences(); self?.refresh() },
            reconnectNow: { [weak self] slot in self?.controller.reconnectNow(for: slot) },
            forgetPairing: { [weak self] slot in self?.confirmForgetPairing(for: slot) },
            resetDongle: { [weak self] slot in self?.controller.resetDongle(for: slot) },
            setHotKeyEnabled: { [weak self] on in self?.controller.hotKeyEnabled = on }))
    }

    /// Le côté visé par un élément de menu, rangé dans `representedObject` à la construction.
    private func edge(from sender: NSMenuItem) -> Edge? {
        guard let raw = sender.representedObject as? String else { return nil }
        return Edge(rawValue: raw)
    }

    @objc private func reconnectNow(_ sender: NSMenuItem) {
        guard let slot = edge(from: sender) else { return }
        controller.reconnectNow(for: slot)
    }

    @objc private func resetDongle(_ sender: NSMenuItem) {
        guard let slot = edge(from: sender) else { return }
        controller.resetDongle(for: slot)
    }

    @objc private func forgetPairing(_ sender: NSMenuItem) {
        guard let slot = edge(from: sender) else { return }
        confirmForgetPairing(for: slot)
    }

    /// Irréversible côté dongle : l'appareil devra oublier « Glisse » et se réappairer. On demande d'abord.
    /// La confirmation vit ici pour les deux chemins, le menu et les Réglages.
    private func confirmForgetPairing(for slot: Edge) {
        let device = Preferences.shared.device(for: slot).name
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Oublier l'appairage du dongle ?", comment: "")
        alert.informativeText = String(format: NSLocalizedString("Le dongle efface ses liens Bluetooth. Il faudra ensuite oublier « Glisse » dans les réglages Bluetooth de l'%1$@ et le réappairer depuis AssistiveTouch.", comment: ""), device)
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Oublier", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Annuler", comment: ""))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        controller.forgetPairing(for: slot)
    }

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
