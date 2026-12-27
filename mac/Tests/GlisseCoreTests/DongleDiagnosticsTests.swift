import Testing
@testable import GlisseCore

@Suite("Diagnostic du dongle")
struct DongleDiagnosticsTests {
    @Test func parsesFullStatusLine() {
        let line = "glisse 0.6.2 paired 0 connected 0 interval 15 bonds 1 addr ac:a2:6a:66:f2:ce adv 1 reason 520 restarts 3 up 3600 reset task_wdt drops 4 dropup 42 advfail 2 rssi -61 nfail 3"
        let d = DongleDiagnostics.parse(line)
        #expect(d?.address == "ac:a2:6a:66:f2:ce")
        #expect(d?.resetReason == "task_wdt")
        #expect(d?.drops == 4)
        #expect(d?.disconnectReason == 520)
        #expect(d?.dropUptime == 42)
        #expect(d?.advRestarts == 3)
        #expect(d?.advStartFailures == 2)
        #expect(d?.rssi == -61)
        #expect(d?.notifyFailures == 3)
        #expect(d?.uptime == 3600)
        #expect(d?.isSpontaneousReboot == true)
    }

    @Test func ignoresLinesThatAreNotStatus() {
        #expect(DongleDiagnostics.parse("bonds cleared") == nil)
        #expect(DongleDiagnostics.parse("paired 1") == nil)
    }

    @Test func oldFirmwareLeavesTheNewFieldsUnknown() {
        let line = "glisse 0.5.1 paired 0 connected 0 interval 15 bonds 1 adv 1 reason 0 restarts 0 up 62"
        let d = DongleDiagnostics.parse(line)
        #expect(d?.drops == nil)
        #expect(d?.resetReason == nil)
        #expect(d?.rssi == nil)
        #expect(d?.notifyFailures == nil)
        #expect(d?.isSpontaneousReboot == false)
    }

    @Test func requestedOrPowerOnResetsAreNotSpontaneous() {
        for token in ["sw", "poweron", "ext", "usb", "jtag", "other"] {
            let d = DongleDiagnostics(resetReason: token)
            #expect(d.isSpontaneousReboot == false)
        }
        for token in ["panic", "task_wdt", "int_wdt", "wdt", "brownout", "pwr_glitch", "cpu_lockup"] {
            let d = DongleDiagnostics(resetReason: token)
            #expect(d.isSpontaneousReboot == true)
        }
    }

    @Test func disconnectReasonsAreNamedWhenKnown() {
        #expect(DisconnectReason.name(520) == "supervision-timeout")
        #expect(DisconnectReason.name(518) == "key-missing")
        #expect(DisconnectReason.label(520) == "520(supervision-timeout)")
        #expect(DisconnectReason.name(0) == nil)
        #expect(DisconnectReason.label(0) == "0")
        #expect(DisconnectReason.label(999) == "999(0x3e7)")
    }
}
