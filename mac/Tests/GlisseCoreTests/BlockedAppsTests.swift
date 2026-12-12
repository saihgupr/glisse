import Testing
@testable import GlisseCore

@Suite("Apps bloquées")
struct BlockedAppsTests {
    @Test func containsOnlyListedApps() {
        let blocked = BlockedApps(["com.example.game"])
        #expect(blocked.contains("com.example.game"))
        #expect(!blocked.contains("com.example.editor"))
        #expect(!blocked.contains(nil))
    }

    @Test func duplicatesAndEmptyIDsAreDropped() {
        let blocked = BlockedApps(["com.example.game", "com.example.game", ""])
        #expect(blocked.bundleIDs == ["com.example.game"])
    }

    @Test func addRefusesDuplicatesAndEmptyIDs() {
        var blocked = BlockedApps()
        let first = blocked.add("com.example.game")
        let duplicate = blocked.add("com.example.game")
        let empty = blocked.add("")
        #expect(first)
        #expect(!duplicate)
        #expect(!empty)
        #expect(blocked.bundleIDs == ["com.example.game"])
    }

    @Test func removeKeepsTheOthers() {
        var blocked = BlockedApps(["com.example.game", "com.example.player"])
        blocked.remove("com.example.game")
        #expect(blocked.bundleIDs == ["com.example.player"])
        blocked.remove("com.example.unknown")
        #expect(blocked.bundleIDs == ["com.example.player"])
    }
}
