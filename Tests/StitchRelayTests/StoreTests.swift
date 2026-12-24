import Foundation
import Testing
import StitchRelay
@testable import LabModel

@MainActor
private func waitForStore(_ check: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while !check() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(check())
}

@MainActor @Test func encryptedLocalStore() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let id = DeviceIdentity()
    let store = try SyncedStore<String>(file: file, identity: id)
    try store.set("private text", forKey: "personal-list")
    let data = try Data(contentsOf: file)
    #expect(data.range(of: Data("personal-list".utf8)) == nil)
    #expect(throws: (any Error).self) { try SyncedStore<String>(file: file, identity: DeviceIdentity()) }
    #expect(throws: StoreError.invalidKey) { try store.set("invalid", forKey: "") }
    #expect(throws: StoreError.valueTooLarge) { try store.set(String(repeating: "x", count: 33000), forKey: "x") }
    #expect(try Data(contentsOf: file) == data)
    let reopened = try SyncedStore<String>(file: file, identity: id)
    #expect(reopened.values == ["personal-list": "private text"])
    try reopened.remove("personal-list")
    #expect(try SyncedStore<String>(file: file, identity: id).values.isEmpty)
}

@MainActor @Test func failedCommitIsInvisible() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: path)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = try SyncedStore<Int>(file: path.appendingPathComponent("invalid"), identity: .init())
    #expect(throws: (any Error).self) { try store.set(1, forKey: "x") }
    #expect(store.values.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func relaunchAndMerge() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let hostID = DeviceIdentity(), guestID = DeviceIdentity()
    let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
    var host = try SyncedStore<String>(file: a, identity: hostID)
    var guest = try SyncedStore<String>(file: b, identity: guestID)
    defer { host.pause(); guest.pause() }
    try host.set("X4", forKey: "game")
    try host.set("bread", forKey: "removed")
    try guest.set("milk", forKey: "guest")
    try host.invite()
    try await waitForStore { host.invitation != nil }
    try guest.join(try #require(host.invitation))
    try await waitForStore { host.state == .synced && guest.state == .synced }
    #expect(host.values == guest.values && host.values.count == 3)
    let original = try #require(host.roomID)
    guest.pause()
    try host.remove("removed")
    try guest.set("edited bread", forKey: "removed")
    try guest.set("X4 O6", forKey: "game")
    try host.set("apples", forKey: "host")
    host.pause()
    host = try SyncedStore(file: a, identity: hostID)
    guest = try SyncedStore(file: b, identity: guestID)
    #expect(host.roomID == original && guest.roomID == original)
    #expect(host.isHost && !guest.isHost)
    host.resume()
    guest.resume()
    try await waitForStore { host.state == .synced && guest.state == .synced }
    #expect(host.values == guest.values)
    #expect(host.values["game"] == "X4 O6")
    #expect(host.values["host"] == "apples")
    #expect(host.values["removed"] == nil)
    // Make a deletion after both peers have observed the last edit.
    try guest.remove("removed")
    try await waitForStore { host.values["removed"] == nil && guest.state == .synced }
    host.pause()
    guest.pause()
    try host.set("A", forKey: "conflict")
    try guest.set("B", forKey: "conflict")
    host.resume()
    guest.resume()
    try await waitForStore { host.state == .synced && guest.state == .synced }
    #expect(host.values == guest.values && host.values["removed"] == nil)
    guest.pause()
    guest = try SyncedStore(file: b, identity: guestID)
    guest.resume()
    try host.set("live", forKey: "later")
    try await waitForStore { guest.values["later"] == "live" && guest.state == .synced }
    try guest.unpair()
    let detached = try SyncedStore<String>(file: b, identity: guestID)
    #expect(detached.roomID == nil && detached.values["later"] == "live")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func interruptedSavedGame() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = root.appendingPathComponent("host"), b = root.appendingPathComponent("guest")
    let key = DeviceIdentity()
    var host = try SyncedStore<SavedItem>(file: a, identity: key)
    let guest = try SyncedStore<SavedItem>(file: b, identity: .init())
    defer { host.pause(); guest.pause() }
    try host.invite()
    try await waitForStore { host.invitation != nil }
    try guest.join(try #require(host.invitation))
    try await waitForStore { host.state == .synced && guest.state == .synced }
    try host.set(.game([4]), forKey: "board")
    try await waitForStore { guest.values["board"] != nil && host.state == .synced }
    // Interrupt TCP before the next move can reach the guest. Replace the host
    // with a new instance while the guest remains open and retries discovery.
    host.simulateInterruption()
    try host.set(.task("saved offline", false), forKey: "list")
    host.pause()
    try guest.set(.game([4, 0]), forKey: "board")
    host = try SyncedStore(file: a, identity: key)
    host.resume()
    try await waitForStore { host.state == .synced && guest.state == .synced && guest.values["list"] != nil }
    guard case .game(let moves) = host.values["board"] else { Issue.record("Lost board"); return }
    #expect(moves == [4, 0])
    let board = try #require(Board.replay(moves))
    #expect(board.turn == 0 && board.cells[4] == "X" && board.cells[0] == "O")
    #expect(Board.replay([1, 1]) == nil)
    #expect(Board.replay([0, 3, 1, 4, 2, 8]) == nil)
}
