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
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var retry: Timer?
    private var watchdog = DongleWatchdog()
    private var wakeObservers: [NSObjectProtocol] = []
    private let preferredPath: () -> String
    private let preferredSerial: () -> String
    private let ioLock = NSLock()
    private var lockedFd: Int32 = -1
    private var portGeneration: UInt64 = 0
    /// 6 ms (~166 Hz) : plus rapide que l'intervalle BLE de 15 ms, tout en regroupant les souris à 500–1000 Hz.
    private var writeQueue = SerialWriteQueue(minMotionIntervalNs: 6_000_000)
    private var pumpActive = false
    private var timerPending = false
    private var timerGeneration: UInt64 = 0

    var isOpen: Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        return lockedFd >= 0
    }

    private func currentHandle() -> (fd: Int32, generation: UInt64) {
        ioLock.lock()
        defer { ioLock.unlock() }
        return (lockedFd, portGeneration)
    }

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
        ioLock.lock()
        lockedFd = handle
        portGeneration &+= 1
        writeQueue.reset()
        pumpActive = false
        timerPending = false
        timerGeneration &+= 1
        ioLock.unlock()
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
        let (handle, gen) = currentHandle()
        guard handle >= 0 else { return }
        var dtr = TIOCM_DTR, rts = TIOCM_RTS
        _ = ioctl(handle, TIOCMBIC, &dtr)
        _ = ioctl(handle, TIOCMBIS, &rts)
        usleep(100_000)
        _ = ioctl(handle, TIOCMBIC, &rts)
        // La séquence a baissé DTR : on le remonte, sinon le dongle se tait sur le série.
        Self.holdDTR(handle)
        ioLock.lock()
        if portGeneration == gen && lockedFd == handle {
            writeQueue.reset()
            portGeneration &+= 1
            pumpActive = false
            timerPending = false
            timerGeneration &+= 1
        }
        ioLock.unlock()
        buffer.removeAll()
        watchdog.noteReset(at: Date())
        log.notice("reset de la carte demandé")
        onStateChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.write(Wire.status) }
    }

    func close() {
        closeLocked(matching: nil)
    }

    private func closeIfGeneration(_ expectedGen: UInt64) {
        closeLocked(matching: expectedGen)
    }

    private func closeLocked(matching expectedGen: UInt64?) {
        ioLock.lock()
        if lockedFd < 0 || (expectedGen != nil && portGeneration != expectedGen) {
            ioLock.unlock()
            return
        }
        let handle = lockedFd
        lockedFd = -1
        portGeneration &+= 1
        writeQueue.reset()
        pumpActive = false
        timerPending = false
        timerGeneration &+= 1
        ioLock.unlock()

        let oldPath = path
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
        let (handle, gen) = currentHandle()
        guard handle >= 0 else { return }
        var chunk = [UInt8](repeating: 0, count: 512)
        let n = Darwin.read(handle, &chunk, chunk.count)
        if n <= 0 {
            if n == 0 || (errno != EAGAIN && errno != EINTR) { closeIfGeneration(gen) }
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

    /// Accumule un déplacement relatif et l'envoie sans délai au démarrage, puis par rafales espacées de 6 ms.
    func sendMove(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        enqueueMotion { $0.enqueueMove(dx: dx, dy: dy) }
    }

    /// Accumule un défilement molette sur le même rythme que les déplacements souris.
    func sendScroll(dz: Int, dh: Int) {
        guard dz != 0 || dh != 0 else { return }
        enqueueMotion { $0.enqueueScroll(dz: dz, dh: dh) }
    }

    private func enqueueMotion(_ update: (inout SerialWriteQueue) -> Void) {
        var dispatchGen: UInt64?
        ioLock.lock()
        if lockedFd >= 0 {
            update(&writeQueue)
            if !pumpActive && !timerPending {
                pumpActive = true
                dispatchGen = portGeneration
            }
        }
        ioLock.unlock()
        if let gen = dispatchGen {
            writer.async { [weak self] in self?.pumpWrites(generation: gen) }
        }
    }

    /// Écrit en dehors du fil appelant : le tap d'événements doit répondre vite, sinon macOS le désactive.
    /// Replie tout mouvement en attente devant cette commande dans une file FIFO unique pour garantir
    /// l'ordre exact des clics, touches et relâchements.
    func write(_ text: String) {
        var dispatchGen: UInt64?
        ioLock.lock()
        if lockedFd >= 0 {
            writeQueue.enqueueCommand(text, nowNs: DispatchTime.now().uptimeNanoseconds)
            timerPending = false
            timerGeneration &+= 1
            if !pumpActive {
                pumpActive = true
                dispatchGen = portGeneration
            }
        }
        ioLock.unlock()
        if let gen = dispatchGen {
            writer.async { [weak self] in self?.pumpWrites(generation: gen) }
        }
    }

    private func pumpWrites(generation: UInt64) {
        while true {
            let step: SerialWriteStep
            let handle: Int32
            var armTimerDelayNs: UInt64?
            var armTimerGen: UInt64 = 0

            ioLock.lock()
            guard lockedFd >= 0, portGeneration == generation else {
                // Ne jamais toucher à `pumpActive` si la génération a changé : il appartient à la nouvelle session.
                ioLock.unlock()
                return
            }
            handle = lockedFd
            step = writeQueue.nextStep(nowNs: DispatchTime.now().uptimeNanoseconds)
            switch step {
            case .write:
                ioLock.unlock()
            case .wait(let delayNs):
                pumpActive = false
                timerPending = true
                timerGeneration &+= 1
                armTimerGen = timerGeneration
                armTimerDelayNs = delayNs
                ioLock.unlock()
            case .idle:
                pumpActive = false
                ioLock.unlock()
                return
            }

            if let delayNs = armTimerDelayNs {
                writer.asyncAfter(deadline: .now() + .nanoseconds(Int(delayNs))) { [weak self] in
                    self?.timerFired(generation: generation, timerGen: armTimerGen)
                }
                return
            }

            if case .write(let text) = step {
                if !writeSynchronously(Array(text.utf8), to: handle, generation: generation) {
                    ioLock.lock()
                    if portGeneration == generation { pumpActive = false }
                    ioLock.unlock()
                    return
                }
            }
        }
    }

    private func timerFired(generation: UInt64, timerGen: UInt64) {
        ioLock.lock()
        guard lockedFd >= 0, portGeneration == generation, timerGeneration == timerGen, !pumpActive else {
            ioLock.unlock()
            return
        }
        timerPending = false
        pumpActive = true
        ioLock.unlock()
        pumpWrites(generation: generation)
    }

    private func writeSynchronously(_ bytes: [UInt8], to handle: Int32, generation: UInt64) -> Bool {
        var offset = 0
        var eagainRetries = 0
        while offset < bytes.count {
            // Vérifie avant chaque appel que le descripteur appartient encore à cette génération.
            ioLock.lock()
            let valid = (lockedFd == handle && portGeneration == generation)
            ioLock.unlock()
            guard valid else { return false }

            let n = bytes[offset...].withUnsafeBufferPointer { Darwin.write(handle, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EAGAIN {
                    eagainRetries += 1
                    // 1000 × 500 µs ≈ 500 ms : au-delà, le lien USB est vraiment coincé ; on ferme pour
                    // relancer proprement plutôt que de laisser tomber silencieusement un clic ou `R`.
                    if eagainRetries > 1000 {
                        DispatchQueue.main.async { self.closeIfGeneration(generation) }
                        return false
                    }
                    usleep(500)
                    continue
                }
                DispatchQueue.main.async { self.closeIfGeneration(generation) }
                return false
            }
            eagainRetries = 0
            offset += n
        }
        return true
    }
}
