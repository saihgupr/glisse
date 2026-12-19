import Foundation
import Darwin
import AppKit
import IOKit
import IOKit.serial
import GlisseCore

/// Le port série USB du dongle : ouverture, lignes reçues, écriture, reconnexion quand il est débranché.
final class SerialPort {
    var onLine: ((String) -> Void)?
    var onStateChange: (() -> Void)?

    private(set) var path: String?
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var retry: Timer?
    private var watchdog = DongleWatchdog()
    private var wakeObservers: [NSObjectProtocol] = []
    private let preferredPath: () -> String
    private let preferredSerial: () -> String

    var isOpen: Bool { fd >= 0 }

    /// Les chemins déjà tenus par une instance : deux dongles, deux ports, et aucun ne doit voler
    /// celui de l'autre en se rabattant sur les candidats.
    private static let claimedLock = NSLock()
    private static var claimedPaths: Set<String> = []

    private static func claimIfFree(_ path: String) -> Bool {
        claimedLock.lock()
        defer { claimedLock.unlock() }
        guard !claimedPaths.contains(path) else { return false }
        claimedPaths.insert(path)
        return true
    }

    private static func unclaim(_ path: String) {
        claimedLock.lock()
        defer { claimedLock.unlock() }
        claimedPaths.remove(path)
    }

    private static func isClaimed(_ path: String) -> Bool {
        claimedLock.lock()
        defer { claimedLock.unlock() }
        return claimedPaths.contains(path)
    }

    init(preferredPath: @escaping () -> String,
         preferredSerial: @escaping () -> String = { "" },
         label: String = "io.snouzy.glisse.serial") {
        self.preferredPath = preferredPath
        self.preferredSerial = preferredSerial
        writer = DispatchQueue(label: label, qos: .userInteractive)
    }

    /// Cherche le dongle toutes les deux secondes tant qu'il n'est pas ouvert. Ouvert mais muet :
    /// le chien de garde rouvre le port, puis redémarre la carte, au lieu d'interroger un dongle
    /// mort jusqu'à ce qu'on le débranche à la main.
    func start() {
        tryOpen()
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.isOpen else { self.tryOpen(); return }
            switch self.watchdog.action(at: Date()) {
            case .none:
                self.write(Wire.status)
            case .reopenPort:
                log.notice("dongle muet : réouverture du port série")
                self.close()
                self.tryOpen()
            case .resetBoard:
                log.notice("dongle toujours muet : reset de la carte")
                self.resetBoard()
            }
        }
        // Après un sommeil du Mac, le descripteur série survit souvent mais le dongle ne répond
        // plus (DTR tombé, USB en suspend) : on ferme avant de dormir et on rouvre au réveil.
        let center = NSWorkspace.shared.notificationCenter
        wakeObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.isOpen { log.notice("mise en veille du Mac : fermeture du port série") }
            self.close()
        })
        wakeObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            log.notice("réveil du Mac : réouverture du port série")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.close()
                self.tryOpen()
            }
        })
    }

    func stop() {
        retry?.invalidate()
        for observer in wakeObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        wakeObservers = []
        close()
    }

    /// Les ports USB série plausibles, le dongle d'abord.
    static func candidates() -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        let usb = all.filter { $0.hasPrefix("cu.") }
            .filter { name in
                ["usbserial", "SLAB_USBtoUART", "usbmodem", "wchusbserial"].contains { name.localizedCaseInsensitiveContains($0) }
            }
            .map { "/dev/" + $0 }
        return usb.sorted()
    }

    /// Lit le numéro de série USB matériel du périphérique associé à un chemin `/dev/cu.*`.
    static func usbSerialNumber(forCalloutPath path: String) -> String? {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) as NSMutableDictionary? else {
            return nil
        }
        matching[kIOCalloutDeviceKey] = path
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        while entry != 0 {
            if let prop = IORegistryEntryCreateCFProperty(
                entry, "USB Serial Number" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String, !prop.isEmpty {
                IOObjectRelease(entry)
                return prop
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard kr == KERN_SUCCESS else { break }
            entry = parent
        }
        return nil
    }

    private func tryOpen() {
        guard !isOpen else { return }
        // Si un numéro de série USB est configuré, on retrouve ce dongle même si macOS
        // renumérote `/dev/cu.usbmodem*`, sans jamais voler le port de l'autre côté.
        let paths = Self.candidates()
        let serial = preferredSerial()
        if !serial.isEmpty {
            guard let matched = paths.first(where: { Self.usbSerialNumber(forCalloutPath: $0) == serial }),
                  !Self.isClaimed(matched) else { return }
            guard Self.claimIfFree(matched) else { return }
            if !open(path: matched) { Self.unclaim(matched) }
            return
        }

        // Sinon, repli sur le chemin préféré puis les ports libres.
        let preferred = preferredPath()
        var ordered = paths
        if !preferred.isEmpty, paths.contains(preferred), Self.isClaimed(preferred) { return }
        if !preferred.isEmpty { ordered = [preferred] + paths.filter { $0 != preferred } }
        for p in ordered {
            guard Self.claimIfFree(p) else { continue }
            if open(path: p) { return }
            Self.unclaim(p)
        }
    }

    private func open(path: String) -> Bool {
        let handle = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard handle >= 0 else { return false }
        var tty = termios()
        guard tcgetattr(handle, &tty) == 0 else { Darwin.close(handle); return false }
        cfmakeraw(&tty)
        cfsetspeed(&tty, speed_t(B115200))
        tty.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tty.c_cflag &= ~tcflag_t(CRTSCTS)
        guard tcsetattr(handle, TCSANOW, &tty) == 0 else { Darwin.close(handle); return false }
        // Le port USB natif d'un ESP32-S3/C3 n'émet rien tant que l'hôte ne tient pas DTR : sans ça le
        // dongle répondait au moniteur série mais restait muet pour l'app, qui le croyait non relié
        // (surtout après un redémarrage du Mac, où le port est réouvert de zéro).
        Self.holdDTR(handle)
        // Les cartes ESP32 redémarrent quand DTR bascule à l'ouverture : laisser le temps au dongle.
        fd = handle
        self.path = path
        buffer.removeAll()
        watchdog.noteOpened(at: Date())
        log.notice("dongle ouvert sur \(path, privacy: .public)")
        let src = DispatchSource.makeReadSource(fileDescriptor: handle, queue: .main)
        src.setEventHandler { [weak self] in self?.readAvailable() }
        // La fermeture se fait dans close(), de façon synchrone : un handler de cancel exécuté
        // plus tard fermerait au hasard le descripteur déjà réutilisé par une réouverture.
        src.setCancelHandler { }
        src.resume()
        source = src
        onStateChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.write(Wire.status) }
        return true
    }

    /// DTR haut, RTS bas : l'état « ligne ouverte » qu'attend le port USB natif d'un ESP32-S3/C3.
    private static func holdDTR(_ handle: Int32) {
        var dtr = TIOCM_DTR
        _ = ioctl(handle, TIOCMBIS, &dtr)
        var rts = TIOCM_RTS
        _ = ioctl(handle, TIOCMBIC, &rts)
    }

    /// Redémarre la carte sans fermer le port : la séquence d'esptool sur les lignes de contrôle (DTR relâché,
    /// RTS tenu 100 ms) tire la broche EN de l'ESP32. Le dongle revient en annonce, liens Bluetooth gardés.
    func resetBoard() {
        guard fd >= 0 else { return }
        var dtr = TIOCM_DTR, rts = TIOCM_RTS
        _ = ioctl(fd, TIOCMBIC, &dtr)
        _ = ioctl(fd, TIOCMBIS, &rts)
        usleep(100_000)
        _ = ioctl(fd, TIOCMBIC, &rts)
        // La séquence a baissé DTR : on le remonte, sinon le dongle se tait sur le série.
        Self.holdDTR(fd)
        buffer.removeAll()
        watchdog.noteReset(at: Date())
        log.notice("reset de la carte demandé")
        onStateChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.write(Wire.status) }
    }

    func close() {
        guard fd >= 0 else { return }
        let handle = fd
        let oldPath = path
        fd = -1
        path = nil
        source?.cancel()
        source = nil
        Darwin.close(handle)
        if let oldPath {
            Self.unclaim(oldPath)
            log.notice("port série fermé (\(oldPath, privacy: .public))")
        }
        onStateChange?()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 512)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n <= 0 {
            if n == 0 || (errno != EAGAIN && errno != EINTR) { close() }
            return
        }
        watchdog.noteRx(at: Date())
        buffer.append(contentsOf: chunk[0..<n])
        // Ligne jamais terminée = bruit : ne pas laisser le tampon grossir sans fin.
        if buffer.count > 4096, !buffer.contains(0x0A) { buffer.removeAll() }
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
                onLine?(line)
            }
        }
    }

    private let writer: DispatchQueue

    /// Écrit en dehors du fil appelant : le tap d'événements doit répondre vite, sinon macOS le désactive.
    func write(_ text: String) {
        let handle = fd
        guard handle >= 0 else { return }
        let bytes = Array(text.utf8)
        writer.async { [weak self] in
            guard let self, self.fd == handle else { return }
            var offset = 0
            while offset < bytes.count {
                // Port rouvert entre-temps : ne pas écrire par le nouveau descripteur celui-ci.
                guard self.fd == handle else { return }
                let n = bytes[offset...].withUnsafeBufferPointer { Darwin.write(handle, $0.baseAddress, $0.count) }
                if n < 0 {
                    if errno == EAGAIN { usleep(500); continue }
                    DispatchQueue.main.async { self.close() }
                    return
                }
                offset += n
            }
        }
    }
}
