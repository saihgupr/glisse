import AppKit
import SwiftUI
import GlisseCore

/// Rend les captures du README hors écran, sans rien afficher : `GlisseApp --screenshots docs/images`.
enum Screenshots {
    static func run(into directory: String) throws {
        let dir = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Chaque section montre son propre appareil et son propre dongle, avec l'état qu'aurait
        // le contrôleur si le dongle était relié ; `screenshots.sh` impose des réglages propres
        // pour que l'image ne dépende pas des préférences de la personne qui la régénère.
        let actions = SettingsActions(
            status: { slot in
                String(format: NSLocalizedString("Dongle sur %1$@, relié à l'%2$@ (%3$d ms)", comment: ""),
                       slot == .left ? "usbserial-0001" : "usbserial-0002",
                       Preferences.shared.device(for: slot).name, 15)
            },
            diagnostic: { _ in nil },
            apply: {}, reconnectNow: { _ in }, forgetPairing: { _ in }, resetDongle: { _ in },
            setHotKeyEnabled: { _ in })
        for (name, appearance) in [("settings-light", NSAppearance.Name.aqua), ("settings-dark", .darkAqua)] {
            let view = SettingsView(actions: actions)
            // Assez haut pour les deux sections de dongle et tout le reste, sans rien couper.
            try render(view, size: NSSize(width: 520, height: 1700), appearance: appearance,
                       to: dir.appendingPathComponent("\(name).png"))
        }
        print("==> Captures dans \(directory)")
    }

    private static func render<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: appearance)
        // Une fenêtre jamais affichée donne au rendu un contexte complet (couleurs du thème, flous).
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = host.appearance
        host.layoutSubtreeIfNeeded()
        let scale: CGFloat = 2
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        rep.pixelsWide = Int(size.width * scale)
        rep.pixelsHigh = Int(size.height * scale)
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
