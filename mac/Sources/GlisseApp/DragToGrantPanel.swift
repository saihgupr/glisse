import AppKit

/// Le panneau qui demande l'autorisation Accessibilité, en glisser-déposer.
///
/// macOS ajoute une app à la liste d'Accessibilité quand on dépose son bundle dessus : l'icône
/// est donc une source de glisser-déposer. Le panneau est non activant et flotte par-dessus
/// Réglages Système, pour que la liste reste utilisable pendant le glissement ; rien ici
/// n'active Glisse, Réglages Système reste au premier plan.
final class DragToGrantPanel: NSWindowController {
    /// Appelé quand l'utilisateur ferme le panneau (« Plus tard ») : l'app ne le rouvre pas
    /// tout seul tant que l'autorisation n'a pas changé d'état.
    var onDismiss: (() -> Void)?

    private static let contentWidth: CGFloat = 360
    private static let textWidth: CGFloat = 300
    private static let iconSize: CGFloat = 128
    private static let topInset: CGFloat = 28
    private static let bottomInset: CGFloat = 22
    private static let cornerRadius: CGFloat = 18
    private static let screenMargin: CGFloat = 24

    private let iconView = DragIconView()

    // MARK: - Cycle de vie

    init() {
        let panel = NSPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: DragToGrantPanel.contentWidth,
                height: DragToGrantPanel.iconSize
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        super.init(window: panel)

        let card = makeCard()
        panel.contentView = card.view
        panel.setContentSize(NSSize(
            width: DragToGrantPanel.contentWidth,
            height: card.height
        ))
    }

    required init?(coder: NSCoder) {
        fatalError("DragToGrantPanel ne supporte pas NSCoding")
    }

    // MARK: - Affichage

    func show() {
        guard let panel = window, !panel.isVisible else { return }
        panel.setFrameOrigin(DragToGrantPanel.origin(for: panel.frame.size))
        panel.orderFrontRegardless()
        log.notice("panneau d'autorisation Accessibilité affiché")
    }

    /// Appelé quand l'autorisation arrive, pour ne pas laisser le panneau sans rien à demander.
    func dismissIfVisible() {
        guard window?.isVisible == true else { return }
        close()
    }

    // MARK: - Contenu

    private func makeCard() -> (view: NSView, height: CGFloat) {
        let card = GrantCardView()
        card.material = .popover
        card.blendingMode = .behindWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerCurve = .continuous
        card.layer?.cornerRadius = DragToGrantPanel.cornerRadius
        card.layer?.masksToBounds = true

        configureIcon()

        let headlineText = NSLocalizedString("Fais glisser Glisse dans la liste", comment: "")
        let headline = NSTextField(labelWithString: headlineText)
        headline.translatesAutoresizingMaskIntoConstraints = false
        headline.font = .systemFont(ofSize: 16, weight: .semibold)
        headline.textColor = .labelColor
        headline.alignment = .center
        headline.lineBreakMode = .byWordWrapping
        headline.maximumNumberOfLines = 2
        headline.preferredMaxLayoutWidth = DragToGrantPanel.textWidth
        headline.widthAnchor.constraint(equalToConstant: DragToGrantPanel.textWidth).isActive = true
        headline.setAccessibilityLabel(headlineText)

        let body = NSTextField(wrappingLabelWithString: NSLocalizedString("Dépose l'icône sur la liste Accessibilité dans Réglages Système, puis active Glisse.", comment: ""))
        body.translatesAutoresizingMaskIntoConstraints = false
        body.font = .systemFont(ofSize: 13)
        body.textColor = .secondaryLabelColor
        body.alignment = .center
        body.preferredMaxLayoutWidth = DragToGrantPanel.textWidth
        body.widthAnchor.constraint(equalToConstant: DragToGrantPanel.textWidth).isActive = true

        let openButton = FirstMouseButton(
            title: NSLocalizedString("Ouvrir les réglages Accessibilité", comment: ""),
            target: self,
            action: #selector(openAccessibilitySettings)
        )
        openButton.bezelStyle = .rounded
        openButton.controlSize = .large
        openButton.setAccessibilityHelp(NSLocalizedString("Ouvre le panneau Accessibilité dans Réglages Système", comment: ""))

        let dismissButton = FirstMouseButton(
            title: NSLocalizedString("Plus tard", comment: ""),
            target: self,
            action: #selector(dismiss)
        )
        dismissButton.isBordered = false
        dismissButton.keyEquivalent = "\u{1b}"
        dismissButton.attributedTitle = NSAttributedString(
            string: NSLocalizedString("Plus tard", comment: ""),
            attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        dismissButton.setAccessibilityHelp(NSLocalizedString("Ferme sans rien changer aux réglages", comment: ""))

        let stack = NSStackView(views: [iconView, headline, body, openButton, dismissButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(22, after: iconView)
        stack.setCustomSpacing(6, after: headline)
        stack.setCustomSpacing(20, after: body)
        stack.setCustomSpacing(8, after: openButton)
        stack.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: card.topAnchor,
                constant: DragToGrantPanel.topInset
            ),
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
        ])

        let height = stack.fittingSize.height
            + DragToGrantPanel.topInset
            + DragToGrantPanel.bottomInset
        return (card, height.rounded(.up))
    }

    private func configureIcon() {
        iconView.image = NSApp.applicationIconImage
            ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        iconView.toolTip = NSLocalizedString("Fais glisser dans la liste Accessibilité", comment: "")
        iconView.setAccessibilityRole(.image)
        iconView.setAccessibilityLabel(NSLocalizedString("Icône de Glisse", comment: ""))
        iconView.setAccessibilityHelp(NSLocalizedString("Fais glisser l'icône sur la liste Accessibilité pour ajouter Glisse", comment: ""))
        iconView.wantsLayer = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.layer?.shadowColor = NSColor.black.cgColor
        iconView.layer?.shadowOpacity = 0.18
        iconView.layer?.shadowRadius = 12
        iconView.layer?.shadowOffset = CGSize(width: 0, height: -4)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: DragToGrantPanel.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: DragToGrantPanel.iconSize),
        ])
    }

    // MARK: - Actions

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func dismiss() {
        close()
        onDismiss?()
    }

    // MARK: - Placement

    /// En haut à droite de l'écran où est la souris, pour ne pas couvrir la liste au milieu
    /// de Réglages Système.
    private static func origin(for size: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return .zero
        }

        let margin = DragToGrantPanel.screenMargin
        let x = max(visible.minX + margin, visible.maxX - size.width - margin)
        let y = max(visible.minY + margin, visible.maxY - size.height - margin)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }
}

// MARK: - Vues

/// Un bouton qui prend le premier clic quand l'app est en arrière-plan : le panneau n'active
/// jamais l'app, sinon le clic d'activation avalerait le premier appui.
private final class FirstMouseButton: NSButton {

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// La carte aussi prend le premier clic, pour déplacer la fenêtre dès le départ quand on la
/// saisit hors d'un contrôle.
private final class GrantCardView: NSVisualEffectView {

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// L'icône de l'app comme source de glisser-déposer de fichier : le bundle en cours d'exécution
/// est la charge utile, l'icône est l'image du glissement — ce qu'attend une liste de réglages.
private final class DragIconView: NSImageView, NSDraggingSource {

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let image = dragImage() else { return }

        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)

        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    private func dragImage() -> NSImage? {
        guard let image else { return nil }
        let copy = (image.copy() as? NSImage) ?? image
        copy.size = bounds.size
        return copy
    }
}
