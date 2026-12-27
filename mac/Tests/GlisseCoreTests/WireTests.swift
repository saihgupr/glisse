import Testing
@testable import GlisseCore

@Suite("Protocole série")
struct WireTests {
    @Test func moveLine() {
        #expect(Wire.move(dx: 12, dy: -3) == "M 12 -3\n")
    }

    @Test func scrollLine() {
        #expect(Wire.scroll(dz: -1, dh: 2) == "S -1 2\n")
    }

    @Test func buttonsLine() {
        #expect(Wire.buttons(.left) == "B 1\n")
        #expect(Wire.buttons([.left, .right]) == "B 3\n")
        #expect(Wire.buttons([.back, .forward]) == "B 24\n")
        #expect(Wire.buttons([]) == "B 0\n")
    }

    @Test func releaseAndStatus() {
        #expect(Wire.release == "R\n")
        #expect(Wire.status == "?\n")
        #expect(Wire.restartAdvertising == "A\n")
    }

    @Test func keyboardLineIsPaddedToSixKeys() {
        #expect(Wire.keyboard(modifiers: 0, keys: []) == "K 0 0 0 0 0 0 0\n")
        #expect(Wire.keyboard(modifiers: 0x08, keys: [0x2F]) == "K 8 47 0 0 0 0 0\n")
        #expect(Wire.keyboard(modifiers: 0x0B, keys: [0x04, 0x05]) == "K 11 4 5 0 0 0 0\n")
    }

    @Test func backChordIsCommandLeftBracket() {
        #expect(Wire.back == "K 8 47 0 0 0 0 0\n")
        #expect(Wire.backRelease == "K 0 0 0 0 0 0 0\n")
    }

    @Test func macButtonNumbersMapToMask() {
        // CGEvent numérote : 0 gauche, 1 droit, 2 milieu, 3 arrière, 4 avant.
        #expect(MouseButtons(macButton: 0) == .left)
        #expect(MouseButtons(macButton: 1) == .right)
        #expect(MouseButtons(macButton: 2) == .middle)
        #expect(MouseButtons(macButton: 3) == .back)
        #expect(MouseButtons(macButton: 4) == .forward)
        #expect(MouseButtons(macButton: 9) == nil)
    }

    @Test func parsesStatusReply() {
        let legacy = "glisse 0.1 paired 1 connected 1"
        #expect(Wire.parse(legacy) == .status(paired: true, connected: true))
        #expect(Wire.isAdvertising(in: legacy) == nil)
        #expect(Wire.disconnectReason(in: legacy) == nil)

        let v4 = "glisse 0.4.0 paired 0 connected 0 interval 15 bonds 1 addr ac:a2:6a:66:f2:ce adv 1 reason 531"
        #expect(Wire.parse(v4) == .status(paired: false, connected: false))
        #expect(Wire.version(in: v4) == "0.4.0")
        #expect(Wire.interval(in: v4) == 15)
        #expect(Wire.bonds(in: v4) == 1)
        #expect(Wire.isAdvertising(in: v4) == true)
        #expect(Wire.disconnectReason(in: v4) == 531)
        #expect(Wire.advRestarts(in: v4) == nil)
        #expect(Wire.uptime(in: v4) == nil)

        let v5 = "glisse 0.5.0 paired 1 connected 1 interval 11 bonds 1 addr ac:a2:6a:66:f2:ce adv 0 reason 520 restarts 3 up 3600"
        #expect(Wire.parse(v5) == .status(paired: true, connected: true))
        #expect(Wire.version(in: v5) == "0.5.0")
        #expect(Wire.interval(in: v5) == 11)
        #expect(Wire.bonds(in: v5) == 1)
        #expect(Wire.isAdvertising(in: v5) == false)
        #expect(Wire.disconnectReason(in: v5) == 520)
        #expect(Wire.advRestarts(in: v5) == 3)
        #expect(Wire.uptime(in: v5) == 3600)

        #expect(Wire.isAdvertising(in: "glisse 0.4.0 paired 0 connected 0 adv 0 reason 0") == false)
        #expect(Wire.parse("paired 0") == .paired(false))
        #expect(Wire.parse("bonds cleared") == nil)
    }

    @Test func parsesDiagnosticFields() {
        let v6 = "glisse 0.6.2 paired 0 connected 0 interval 15 bonds 1 addr ac:a2:6a:66:f2:ce adv 1 reason 520 restarts 3 up 3600 reset task_wdt drops 4 dropup 42 advfail 2 rssi -58 nfail 7"
        #expect(Wire.address(in: v6) == "ac:a2:6a:66:f2:ce")
        #expect(Wire.resetReason(in: v6) == "task_wdt")
        #expect(Wire.drops(in: v6) == 4)
        #expect(Wire.dropUptime(in: v6) == 42)
        #expect(Wire.advStartFailures(in: v6) == 2)
        #expect(Wire.rssi(in: v6) == -58)
        #expect(Wire.notifyFailures(in: v6) == 7)
        // L'ancienne ligne n'a pas ces champs : rien plutôt qu'une valeur inventée.
        let v5 = "glisse 0.5.0 paired 1 connected 1 interval 11 bonds 1 adv 0 reason 0 restarts 1 up 10"
        #expect(Wire.resetReason(in: v5) == nil)
        #expect(Wire.drops(in: v5) == nil)
        #expect(Wire.dropUptime(in: v5) == nil)
        #expect(Wire.advStartFailures(in: v5) == nil)
        #expect(Wire.rssi(in: v5) == nil)
        #expect(Wire.notifyFailures(in: v5) == nil)
    }
}
