import Combine
import Foundation
import StitchRelay

enum Action: Codable, Sendable {
    case move(Int), clear, count(Int), chat(String), roll(Int), ready, toggle(Int)

    var label: String {
        switch self {
        case .move(let i): "Played square \(i + 1)"
        case .clear: "Reset board"
        case .count(let n): "Counter \(n > 0 ? "+1" : "−1")"
        case .chat: "Sent chat"
        case .roll(let n): "Rolled \(n)"
        case .ready: "Changed readiness"
        case .toggle: "Updated checklist"
        }
    }
}

struct Board {
    var cells = Array(repeating: "", count: 9)
    var turn = 0
    var result: String?
    static let lines = [[0,1,2],[3,4,5],[6,7,8],[0,3,6],[1,4,7],[2,5,8],[0,4,8],[2,4,6]]

    mutating func play(_ i: Int, by player: Int) {
        guard result == nil, turn == player, cells.indices.contains(i), cells[i].isEmpty else { return }
        let mark = player == 0 ? "X" : "O"
        cells[i] = mark
        if Self.lines.contains(where: { line in line.allSatisfy { cells[$0] == mark } }) {
            result = "\(mark) wins"
        } else if !cells.contains("") {
            result = "Draw"
        }
        turn = 1 - turn
    }
}

struct Event: Identifiable {
    let id = UUID()
    let time = Date()
    let text: String
}

@MainActor final class Lab: ObservableObject {
    @Published var board = Board()
    @Published var count = 0
    @Published var chat = [String]()
    @Published var rolls = [0, 0]
    @Published var ready = [false, false]
    @Published var checked = Set<Int>()
    @Published var events = [Event]()
    @Published var delay = 0.0
    @Published var dropNext = false
    @Published var seat = 0
    @Published var busy = false
    @Published var online = false
    @Published var sent = 0
    @Published var received = 0
    @Published var dropped = 0
    @Published var elapsed = 0
    @Published var room: UUID?
    let names = ["Host", "Guest"]
    private var sessions = [Session]()
    private var keys = [PairedChannel]()
    private var readers = [Task<Void, Never>]()
    private var start = ContinuousClock.now

    func log(_ text: String) {
        events.insert(Event(text: text), at: 0)
        if events.count > 100 { events.removeLast() }
    }

    func connect() async {
        guard !busy, !online else { return }
        busy = true
        defer { busy = false }
        do {
            let relay = LocalRelay()
            let host = try await relay.create()
            let guest = try await relay.join(host.room.id)
            let offer = try DeviceIdentity().invite(roomID: host.room.id)
            let reply = try DeviceIdentity().respond(to: offer.link)
            keys = [try await offer.accept(reply.reply), reply.channel]
            sessions = [host, guest]
            room = host.room.id
            ready = [false, false]
            for (index, session) in sessions.enumerated() {
                readers.append(Task { [weak self] in
                    for await message in session.messages {
                        guard let self, self.room == message.roomID else { return }
                        self.receive(message, at: index)
                    }
                })
            }
            online = true
            log("Local room opened · two temporary identities")
        } catch { log("Connection failed · \(error)") }
    }

    func close() async {
        guard !busy, online else { return }
        busy = true
        room = nil
        online = false
        readers.forEach { $0.cancel() }
        readers.removeAll()
        await sessions.first?.leave()
        sessions.removeAll()
        keys.removeAll()
        log("Local room closed")
        busy = false
    }

    func send(_ action: Action, from player: Int) async {
        guard online, !busy, sessions.indices.contains(player) else { return }
        busy = true
        start = .now
        do {
            let data = try keys[player].seal(action)
            let drop = dropNext
            dropNext = false
            try await Task.sleep(for: .milliseconds(delay))
            if drop {
                dropped += 1
                log("Simulated drop · \(action.label)")
                busy = false
                return
            }
            sent += 1
            try await sessions[player].send(data)
        } catch {
            log("Send failed · \(error)")
            busy = false
        }
    }

    // The shared display advances only when the opposite seat decrypts a move.
    private func receive(_ message: Message, at index: Int) {
        defer { busy = false }
        let player = 1 - index
        guard message.sender == sessions[player].playerID else { return }
        do {
            let action = try keys[index].open(message.decode(Data.self), as: Action.self)
            let duration = start.duration(to: .now).components
            elapsed = Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
            received += 1
            log("\(names[player]) → \(names[index]) · \(action.label) · \(elapsed) ms")
            switch action {
            case .move(let i): board.play(i, by: player)
            case .clear: board = Board()
            case .count(let n): count += n
            case .chat(let text): chat = Array((["\(names[player]) · \(text)"] + chat).prefix(50))
            case .roll(let n): rolls[player] = n
            case .ready: ready[player].toggle()
            case .toggle(let i): checked.formSymmetricDifference([i])
            }
        } catch { log("Receive failed · \(error)") }
    }
}

enum MatchMove: Codable, Sendable {
    case play(Int)
    case rematch
}

@MainActor final class NearbyMatch: ObservableObject {
    @Published var board = Board()
    @Published var status = ""
    @Published var recovering = false
    @Published var connected = false
    @Published var published = false
    @Published var ended = false
    private(set) var seat = 0
    private var link: NearbyLink<MatchMove>?
    private var reader: Task<Void, Never>?

    @Published var approvalCode: String?
    @Published var guestCode: String?
    @Published var invitation: URL?
    @Published var activeRoom: UUID?
    private(set) var retryChannel: PairedChannel?

    func create(_ identity: DeviceIdentity, approval: PairingApproval) throws {
        let host = try NearbyLink<MatchMove>.host(identity: identity, approval: approval)
        run(host, host: true, listen: true)
    }

    func join(_ url: URL, identity: DeviceIdentity) throws {
        let guest = try NearbyLink<MatchMove>.join(url, identity: identity)
        run(guest, host: false, listen: false)
        guestCode = guest.verificationCode
    }

    func decide(_ allow: Bool) {
        approvalCode = nil
        do { try link?.decide(allow: allow) } catch { link?.close() }
    }

    func start(_ channel: PairedChannel, host: Bool) {
        run(NearbyLink<MatchMove>(channel: channel), host: host, listen: !host)
        retryChannel = channel
    }

    private func run(_ transport: NearbyLink<MatchMove>, host: Bool, listen: Bool) {
        reset()
        seat = host ? 0 : 1
        status = host ? "Connecting to guest…" : "Waiting for the host to scan…"
        activeRoom = transport.roomID
        transport.onApprovalRequested = { [weak self] code in
            self?.invitation = nil
            self?.approvalCode = code
        }
        link = transport
        transport.onRecoveryChange = { [weak self] interrupted in
            self?.recovering = interrupted
            self?.status = interrupted ? "Reconnecting · board saved" : (host ? "Connected · You play X" : "Connected · You play O")
        }
        transport.onProgress = { [weak self] message in
            guard self?.recovering == false else { return }
            self?.status = message
        }
        reader = Task { [weak self] in
            for await event in transport.events {
                guard let self, self.link === transport else { return }
                switch event {
                case .listening:
                    self.published = true
                    self.invitation = transport.invitation
                    self.status = host ? "Ready for a guest to scan" : "Room published. Waiting for the host to connect…"
                case .connected:
                    self.invitation = nil
                    self.retryChannel = transport.pairedChannel
                    self.connected = true
                    self.status = host ? "Connected · You play X" : "Connected · You play O"
                case .received(let move):
                    if !self.apply(move, by: 1 - self.seat) { transport.close() }
                case .closed(let reason):
                    self.invitation = nil
                    self.approvalCode = nil
                    self.status = reason
                    self.recovering = false
                    self.connected = false
                    self.ended = true
                }
            }
        }
        do {
            if listen { try transport.listen() } else { try transport.connect() }
        } catch {
            link = nil
            transport.close()
            status = error.localizedDescription
            ended = true
        }
    }

    func simulateInterruption() { link?.simulateInterruption() }

    func send(_ move: MatchMove) {
        guard connected, !recovering, let link else { return }
        let previous = board
        guard apply(move, by: seat) else { return }
        do { try link.send(move) } catch {
            board = previous
            link.close()
        }
    }

    private func apply(_ move: MatchMove, by player: Int) -> Bool {
        switch move {
        case .play(let index):
            let previous = board.cells
            board.play(index, by: player)
            return board.cells != previous
        case .rematch:
            guard player == 0, board.result != nil else { return false }
            board = Board()
            return true
        }
    }

    func reset() {
        recovering = false
        activeRoom = nil
        retryChannel = nil
        approvalCode = nil
        guestCode = nil
        invitation = nil
        reader?.cancel()
        reader = nil
        link?.close()
        link = nil
        board = Board()
        connected = false
        ended = false
        published = false
        status = ""
    }
}

enum SavedItem: Codable, Sendable {
    case task(String, Bool)
    case game([Int])
}

extension Board {
    static func replay(_ moves: [Int]) -> Board? {
        guard moves.count <= 9 else { return nil }
        var board = Board()
        for index in moves {
            let before = board.turn
            board.play(index, by: before)
            guard board.turn != before else { return nil }
        }
        return board
    }
}
