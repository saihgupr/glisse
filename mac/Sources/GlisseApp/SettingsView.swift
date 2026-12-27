import AppKit
import SwiftUI
import UniformTypeIdentifiers
import GlisseCore

/// L'état local de la fenêtre de réglages : le raccourci en place et les apps bloquées.
/// Un holder plutôt que deux `@State` : les Command Line Tools seuls n'ont pas le plugin
/// SwiftUI qui les compile, et la fenêtre doit se construire sans Xcode complet.
private final class SettingsModel: ObservableObject {
    @Published var hotKey = Preferences.shared.hotKey
    @Published var blockedIDs = Preferences.shared.blockedApps.bundleIDs
}

/// La fenêtre des réglages. Les valeurs vivent dans UserDefaults (mêmes clés que `Preferences`) ; chaque
/// changement est appliqué tout de suite au contrôleur. Un dongle par côté du Mac : deux sections, chacune
/// avec son port série, l'appareil posé de ce côté et la taille de son écran.
struct SettingsView: View {
    @AppStorage("gain") private var gain: Double = 2.0
    @AppStorage("linearity") private var linearity: Double = 0.75
    @AppStorage("resistance") private var resistance: Double = 80
    @AppStorage("returnResistance") private var returnResistance: Double = 300
    @AppStorage("language") private var language: String = Language.system.rawValue
    @AppStorage("invertScroll") private var invertScroll: Bool = false
    @AppStorage("backButtonSendsBack") private var backButtonSendsBack: Bool = true

    let actions: SettingsActions
    @StateObject private var recorder = HotKeyRecorder()
    @StateObject private var model = SettingsModel()

    var body: some View {
        Form {
            DongleSection(slot: .left, actions: actions)
            DongleSection(slot: .right, actions: actions)

            Section("Raccourci") {
                HStack {
                    Text("Passer sur l'appareil et revenir")
                    Spacer()
                    Button {
                        if recorder.isRecording { recorder.stop() } else {
                            recorder.start { newKey in
                                Preferences.shared.hotKey = newKey
                                model.hotKey = newKey
                                actions.apply()
                            }
                        }
                    } label: {
                        Text(hotKeyLabel)
                            .monospaced()
                            .frame(minWidth: 180)
                    }
                    .help("Clique, puis appuie sur la combinaison voulue. Il faut ⌃, ⌥ ou ⌘, ou une touche F. Échap annule.")
                    Button("Par défaut") {
                        recorder.stop()
                        Preferences.shared.hotKey = .default
                        model.hotKey = .default
                        actions.apply()
                    }
                    .disabled(model.hotKey == .default)
                }
            }

            // Le bord est fixé par le côté : le dongle de gauche prend le bord gauche, celui de droite le droit.
            // Seule la poussée nécessaire avant de passer reste réglable.
            Section("Position") {
                // 0...600 : 300 pt, l'ancien maximum, est maintenant au milieu du curseur.
                slider("Résistance au bord", value: $resistance, in: 0...600, step: 10,
                       format: "\(Int(resistance)) pt",
                       help: "Combien pousser contre le bord de l'écran, dans le tiers central seulement, avant de passer sur l'appareil.")
            }

            Section("Apps bloquées") {
                Text("Le curseur ne passe pas à l'appareil depuis ces apps, par exemple un jeu. Le raccourci de passage, lui, passe quand même.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.blockedIDs.isEmpty {
                    Text("Aucune app bloquée.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.blockedIDs, id: \.self) { bundleID in
                        HStack {
                            if let icon = appIcon(for: bundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 20, height: 20)
                            }
                            Text(appName(for: bundleID))
                            Text(bundleID)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button { removeBlocked(bundleID) } label: {
                                Image(systemName: "trash")
                            }
                            .help("Retirer cette app de la liste")
                        }
                    }
                }
                Button("Ajouter une app…") { addBlockedApp() }
            }

            Section("Souris sur l'appareil") {
                slider("Vitesse", value: $gain, in: 0.25...5, step: 0.25,
                       format: "× \(gain.formatted())",
                       help: "Unités envoyées à l'appareil par point de déplacement sur le Mac.")
                slider("Linéarité", value: $linearity, in: 0.4...1, step: 0.05,
                       format: linearity >= 0.999 ? NSLocalizedString("proportionnel", comment: "") : linearity.formatted(.number.precision(.fractionLength(2))),
                       help: "À 1, le mouvement est proportionnel. En dessous, les petits gestes sont amplifiés et les grands retenus, pour compenser l'accélération d'iOS.")
                Toggle("Inverser la molette", isOn: $invertScroll)
                Toggle("Bouton arrière → ⌘[", isOn: $backButtonSendsBack)
                    .help("Le bouton arrière de la souris envoie ⌘[ à l'appareil au lieu d'un clic : retour en arrière dans les apps qui gèrent ce raccourci.")
            }

            Section("Retour au Mac") {
                slider("Résistance au retour", value: $returnResistance, in: 0...1500, step: 50,
                       format: "\(Int(returnResistance)) u",
                       help: "Combien pousser contre le bord côté Mac, sur l'appareil, avant de revenir. Absorbe l'écart entre le curseur estimé et le vrai.")
            }

            Section {
                Text(String(format: NSLocalizedString("%1$@ bascule la souris à la main. Sur l'appareil, réglez la vitesse du pointeur au minimum dans Accessibilité › Toucher › AssistiveTouch.", comment: ""), KeyLabel.display(model.hotKey)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Langue") {
                Picker("Langue", selection: $language) {
                    Text("Système").tag(Language.system.rawValue)
                    Text("Français").tag(Language.fr.rawValue)
                    Text("English").tag(Language.en.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("Le changement s'applique au prochain lancement.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Relancer Glisse") { Language.relaunch() }
                    .help("Quitte Glisse et le rouvre tout de suite pour appliquer la langue.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { recorder.onRecordingChange = { actions.setHotKeyEnabled(!$0) } }
        .onDisappear { recorder.stop() }
        .onChange(of: gain) { actions.apply() }
        .onChange(of: linearity) { actions.apply() }
        .onChange(of: resistance) { actions.apply() }
        .onChange(of: returnResistance) { actions.apply() }
        .onChange(of: language) { (Language(rawValue: language) ?? .system).apply() }
        .onChange(of: invertScroll) { actions.apply() }
    }

    /// Ce qu'affiche le bouton du raccourci : la combinaison en place, ou la touche en cours d'enregistrement.
    private var hotKeyLabel: LocalizedStringKey {
        if recorder.isRecording {
            if recorder.pendingModifiers.isEmpty { return "Appuie sur la combinaison…" }
            return LocalizedStringKey(HotKey(keyCode: 0, flags: recorder.pendingModifiers).modifierSymbols + "…")
        }
        return LocalizedStringKey(KeyLabel.display(model.hotKey))
    }

    // MARK: - Apps bloquées

    /// Le nom d'une app bloquée à partir de son identifiant, ou l'identifiant lui-même si
    /// l'app n'est plus là (désinstallée, déplacée) : la ligne reste lisible et retirable.
    private func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bundle = Bundle(url: url) else { return bundleID }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = bundle.object(forInfoDictionaryKey: key) as? String, !name.isEmpty { return name }
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private func appIcon(for bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// Choisir une app dans le Finder : son identifiant est ce que le contrôleur comparera
    /// à l'app au premier plan. Glisse elle-même est refusée : se bloquer n'aurait aucun sens.
    private func addBlockedApp() {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("Choisir une app à bloquer", comment: "")
        panel.prompt = NSLocalizedString("Bloquer", comment: "")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else { return }
        var blocked = Preferences.shared.blockedApps
        guard blocked.add(bundleID) else { return }
        Preferences.shared.blockedApps = blocked
        model.blockedIDs = blocked.bundleIDs
        actions.apply()
    }

    private func removeBlocked(_ bundleID: String) {
        var blocked = Preferences.shared.blockedApps
        blocked.remove(bundleID)
        Preferences.shared.blockedApps = blocked
        model.blockedIDs = blocked.bundleIDs
        actions.apply()
    }
}

/// Un dongle, un côté du Mac : son état, son port, son appareil, la taille de son écran, et les deux
/// commandes qui parlent directement à la carte. Chaque réglage est renvoyé au contrôleur tout de suite.
private struct DongleSection: View {
    let slot: GlisseCore.Edge
    let actions: SettingsActions

    @AppStorage private var portPath: String
    @AppStorage private var device: String
    @AppStorage private var width: Double
    @AppStorage private var height: Double
    @AppStorage private var reconnectCommand: String

    init(slot: GlisseCore.Edge, actions: SettingsActions) {
        self.slot = slot
        self.actions = actions
        // Les clés suivent le côté : leftPortPath, rightPortPath, et pareil pour l'appareil et les tailles.
        // Les valeurs de départ viennent de `Preferences`, pour que la fenêtre montre exactement ce que le
        // contrôleur utilise quand une clé manque encore.
        let key = slot.rawValue
        let size = Preferences.shared.phoneSize(for: slot)
        _portPath = AppStorage(wrappedValue: "", "\(key)PortPath")
        _device = AppStorage(wrappedValue: Preferences.shared.device(for: slot).rawValue, "\(key)Device")
        _width = AppStorage(wrappedValue: Double(size.width), "\(key)PhoneWidth")
        _height = AppStorage(wrappedValue: Double(size.height), "\(key)PhoneHeight")
        _reconnectCommand = AppStorage(wrappedValue: "", "\(key)ReconnectCommand")
    }

    var body: some View {
        Section(title) {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent("État", value: actions.status(slot))
                    if let detail = actions.diagnostic(slot) {
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            TextField("Port série", text: $portPath, prompt: Text("détecté tout seul"))
                .help("Laisser vide pour prendre le premier port USB série trouvé.")
                .onChange(of: portPath) { actions.apply() }
            Picker("Appareil", selection: $device) {
                Text("iPhone").tag(Device.iPhone.rawValue)
                Text("iPad").tag(Device.iPad.rawValue)
            }
            .pickerStyle(.segmented)
            .onChange(of: device) { applyDevicePreset() }
            slider("Largeur de l'écran", value: $width, in: 400...4000, step: 100,
                   format: "\(Int(width)) u",
                   help: "Ce que le curseur parcourt d'un bord à l'autre, en unités de souris. Trop petit : on revient au Mac trop tôt.")
                .onChange(of: width) { actions.apply() }
            slider("Hauteur de l'écran", value: $height, in: 800...8000, step: 100,
                   format: "\(Int(height)) u",
                   help: "Même unité, pour la hauteur.")
                .onChange(of: height) { actions.apply() }
            HStack {
                TextField("Commande de reconnexion", text: $reconnectCommand, prompt: Text("facultative"))
                    .help("Commande shell lancée quand l'appareil ne se reconnecte pas, par exemple pour lui demander de se connecter en Bluetooth. Vide : rien.")
                Button("Reconnecter") { actions.reconnectNow(slot) }
                    .help("Relance l'annonce du dongle et exécute la commande de reconnexion, sans redémarrer la carte.")
            }
            HStack {
                Button("Redémarrer le dongle") { actions.resetDongle(slot) }
                    .help("Si l'appareil ne trouve plus « Glisse » : le dongle redémarre et repart en annonce, sans perdre l'appairage.")
                Button("Oublier l'appairage…") { actions.forgetPairing(slot) }
                    .help("Efface les liens Bluetooth du dongle. Demande confirmation.")
            }
        }
    }

    private var title: LocalizedStringKey {
        slot == .left ? "Appareil de gauche" : "Appareil de droite"
    }

    /// Changer d'appareil remet la taille d'écran du modèle, puis l'applique tout de suite.
    private func applyDevicePreset() {
        guard let preset = Device(rawValue: device) else { return }
        width = Double(preset.screenSize.width)
        height = Double(preset.screenSize.height)
        actions.apply()
    }
}

/// Un curseur avec sa valeur affichée à droite et son aide.
private func slider(_ title: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, format: String, help: LocalizedStringKey) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        HStack {
            Text(title)
            Spacer()
            Text(format).monospacedDigit().foregroundStyle(.secondary)
        }
        Slider(value: value, in: range, step: step)
    }
    .help(help)
}

/// Ce que la fenêtre peut demander à l'app.
struct SettingsActions {
    let status: (GlisseCore.Edge) -> String
    let diagnostic: (GlisseCore.Edge) -> String?
    let apply: () -> Void
    let reconnectNow: (GlisseCore.Edge) -> Void
    let forgetPairing: (GlisseCore.Edge) -> Void
    let resetDongle: (GlisseCore.Edge) -> Void
    let setHotKeyEnabled: (Bool) -> Void
}

/// La fenêtre, une seule, rouverte au même endroit.
final class SettingsWindow {
    private var window: NSWindow?

    func show(_ actions: SettingsActions) {
        if window == nil {
            let view = SettingsView(actions: actions)
            // Sans taille explicite, un Form groupé dans un NSHostingController donne une fenêtre de 1 × 32.
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 880),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: view)
            w.title = NSLocalizedString("Réglages de Glisse", comment: "")
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("GlisseSettings")
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
