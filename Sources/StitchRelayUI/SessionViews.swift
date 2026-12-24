import SwiftUI
import StitchRelay

/// A compact, labeled connection indicator that inherits the app's typography and tint.
public struct RelayStatusView: View {
    public enum Phase: Sendable {
        case idle, connecting, connected, reconnecting, failed

        var symbol: String {
            switch self {
            case .idle: "circle"
            case .connecting: "antenna.radiowaves.left.and.right"
            case .connected: "checkmark.circle.fill"
            case .reconnecting: "arrow.triangle.2.circlepath"
            case .failed: "exclamationmark.triangle.fill"
            }
        }
    }
    private let phase: Phase
    private let message: String

    public init(_ phase: Phase, message: String) {
        self.phase = phase
        self.message = message
    }

    public var body: some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: phase.symbol)
                .foregroundStyle(phase == .failed ? Color.red : phase == .reconnecting ? .orange : .accentColor)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Reflects live progress and errors from a persistent replica.
public struct RelaySyncStatusView<Value: Codable & Sendable>: View {
    @ObservedObject private var store: SyncedStore<Value>

    public init(_ store: SyncedStore<Value>) { self.store = store }

    public var body: some View {
        let phase: RelayStatusView.Phase = switch store.state {
        case .local, .paused: .idle
        case .connecting, .inviting, .syncing: .connecting
        case .retrying: .reconnecting
        case .synced: .connected
        case .failed: .failed
        }
        RelayStatusView(phase, message: store.detail.isEmpty
            ? (store.roomID == nil ? "Saved on this device" : "Sync paused") : store.detail)
    }
}

/// Shows a code to compare and asks the host to accept or decline the pending guest.
public struct RelayApprovalView: View {
    private let code: String
    private let decide: (Bool) -> Void

    public init(code: String, decide: @escaping (Bool) -> Void) {
        self.code = code
        self.decide = decide
    }

    public var body: some View {
        VStack(spacing: 12) {
            Text("Check that the guest sees this code").multilineTextAlignment(.center)
            RelayVerificationCode(code)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { actions }.fixedSize()
                VStack { actions }
            }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var actions: some View {
        Button("Decline", role: .destructive) { decide(false) }.buttonStyle(.bordered)
        Button("Allow player") { decide(true) }.buttonStyle(.borderedProminent)
    }
}

public struct RelayVerificationCode: View {
    private let code: String

    public init(_ code: String) { self.code = code }

    public var body: some View {
        Text(code).font(.title.monospaced().bold())
            .accessibilityLabel("Verification code")
            .accessibilityValue(Text(code.map(String.init).joined(separator: " ")))
    }
}

/// Player identity, role and reconnecting status. Supply a score during play.
public struct RelayPlayerRow: View {
    private let player: RoomPlayer
    private let isHost: Bool
    private let isLocal: Bool
    private let reconnecting: Bool
    private let detail: String?

    public init(_ player: RoomPlayer, in room: Room, localID: UUID?,
                reconnecting: Bool = false, detail: String? = nil) {
        self.player = player
        self.isHost = player.id == room.host
        self.isLocal = player.id == localID
        self.reconnecting = reconnecting
        self.detail = detail
    }

    public var body: some View {
        LabeledContent {
            if reconnecting {
                Text("Reconnecting").foregroundStyle(.orange)
            } else if let detail {
                Text(detail)
            } else {
                Text(player.ready ? "Ready" : "Waiting").foregroundStyle(player.ready ? Color.teal : .secondary)
            }
        } label: {
            VStack(alignment: .leading) {
                Text(player.name + (isLocal ? " (you)" : ""))
                Text(isHost ? "Host" : "Guest").font(.caption).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }
}

/// Place inside a List or Form after joining a room and before starting a round.
/// The application owns the room and presents errors through onError.
public struct RelayLobbyControls<Value: Codable & Sendable>: View {
    @ObservedObject private var lobby: NearbyRoom<Value>
    @State private var manual = false
    private let onError: (Error) -> Void

    public init(_ lobby: NearbyRoom<Value>, onError: @escaping (Error) -> Void) {
        self.lobby = lobby
        self.onError = onError
    }

    public var body: some View {
        if let room = lobby.room, lobby.round == nil {
            if lobby.isHost && lobby.players.count < room.capacity {
                Section("Invite one player at a time") {
                    if let code = lobby.approvalCode {
                        RelayApprovalView(code: code) { allowed in
                            perform { try lobby.decide(allow: allowed) }
                        }
                    } else if lobby.inviting {
                        if let url = lobby.invitation { RelayInvitationView(url) }
                        else { ProgressView() }
                        Button("Cancel invitation") { lobby.cancelInvitation() }
                    } else {
                        Toggle("Approve guest before joining", isOn: $manual)
                        Button("Invite next player") {
                            perform { try lobby.invite(approval: manual ? .manual : .automatic) }
                        }
                    }
                }
            }
            Section {
                let ready = lobby.players.first(where: { $0.id == lobby.playerID })?.ready == true
                Button(ready ? "Mark not ready" : "Ready up") { perform { try lobby.setReady(!ready) } }
                if lobby.isHost {
                    Button("Start round") { perform { try lobby.startRound() } }.disabled(!lobby.canStart)
                }
            } footer: {
                Text("At least two players must join and everyone must be ready. Finish or cancel any open invitation first.")
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { onError(error) }
    }
}
