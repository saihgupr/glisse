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
        #expect(Wire.interval(in: v4) == 15)
        #expect(Wire.isAdvertising(in: v4) == true)
        #expect(Wire.disconnectReason(in: v4) == 531)

        #expect(Wire.isAdvertising(in: "glisse 0.4.0 paired 0 connected 0 adv 0 reason 0") == false)
        #expect(Wire.parse("paired 0") == .paired(false))
        #expect(Wire.parse("bonds cleared") == nil)
    }
}
