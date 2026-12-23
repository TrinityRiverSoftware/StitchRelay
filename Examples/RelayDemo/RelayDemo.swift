import SwiftUI
import StitchRelay

@main
struct RelayDemo: App {
    var body: some Scene { WindowGroup { MatchView() } }
}

private struct Move: Codable, Sendable { let roll: Int }

private struct MatchView: View {
    @State private var host: Session?
    @State private var guest: Session?
    @State private var history: [String] = []
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Local match · one device") {
                    player("Host", host)
                    player("Guest", guest)
                }
                Section("Received moves") {
                    if history.isEmpty { Text("Roll from either seat to begin.").foregroundStyle(.secondary) }
                    ForEach(history.indices, id: \.self) { Text(history[$0]) }
                    if let failure { Text(failure).foregroundStyle(.red) }
                }
            }
            .navigationTitle("StitchRelay")
            .task {
                let relay = LocalRelay()
                do {
                    let first = try await relay.create()
                    let second = try await relay.join(first.room.id)
                    host = first
                    guest = second
                } catch { failure = error.localizedDescription }
            }
        }
    }

    private func player(_ name: String, _ seat: Session?) -> some View {
        Button {
            Task {
                do { try await seat?.send(Move(roll: Int.random(in: 1...6))) }
                catch { failure = error.localizedDescription }
            }
        } label: {
            Label("Roll as \(name)", systemImage: "die.face.5")
        }
        .disabled(seat == nil)
        .task(id: seat?.playerID) {
            guard let seat else { return }
            for await message in seat.messages {
                do {
                    let move = try message.decode(Move.self)
                    history.insert("\(name) received a \(move.roll)", at: 0)
                } catch { failure = error.localizedDescription }
            }
        }
    }
}
