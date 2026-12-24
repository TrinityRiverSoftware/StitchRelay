import SwiftUI
import StitchRelay

@main
struct RelayDemo: App {
    @StateObject private var lab = Lab()

    var body: some Scene {
        WindowGroup {
            TabView {
                Dashboard().tabItem { Label("Local", systemImage: "person.2") }
                Demos().tabItem { Label("Demos", systemImage: "gamecontroller") }
                PairView().tabItem { Label("Pair", systemImage: "qrcode") }
                LobbyView().tabItem { Label("Lobby", systemImage: "person.3") }
                SyncView().tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
            }
            .environmentObject(lab)
            .task { await lab.connect() }
        }
    }
}

private struct Dashboard: View {
    @State private var showMonitor = false
    @EnvironmentObject var lab: Lab
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(lab.online ? "Local room open" : "Room closed",
                          systemImage: lab.online ? "lock.fill" : "lock.open")
                        .font(.headline).foregroundStyle(lab.online ? Color.teal : .secondary)
                    if let room = lab.room {
                        Text(room.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Button(lab.online ? "Disconnect both seats" : "Open a new room") {
                        Task {
                            if lab.online { await lab.close() } else { await lab.connect() }
                        }
                    }.disabled(lab.busy)
                } footer: {
                    Text("Both players run on this device. Each room uses fresh encryption keys. Demo progress stays on screen when you reconnect.")
                }
                if lab.online {
                    Section("Player lobby") {
                        ForEach(0..<2) { i in
                            Button {
                                Task { await lab.send(.ready, from: i) }
                            } label: {
                                LabeledContent(lab.names[i], value: lab.ready[i] ? "Ready ✓" : "Tap to ready")
                            }.disabled(lab.busy)
                        }
                        if lab.ready.allSatisfy({ $0 }) { Text("Both ready. Open Demos to play.") }
                    }
                }
                Stats()
                Section("Try it") {
                    Text("Play both sides of a game in Demos. In Monitor, drop the next move and watch the board stay put.")
                    Text("Open Pair on two devices on the same Wi-Fi to play a separate match.")
                }
            }.navigationTitle("StitchRelay Lab")
            .toolbar {
                Button("Monitor") { showMonitor = true }
            }
            .sheet(isPresented: $showMonitor) { Monitor() }
        }
    }
}

private struct Stats: View {
    @EnvironmentObject var lab: Lab
    var body: some View {
        Section("Local delivery") {
            LabeledContent("Send attempts", value: String(lab.sent))
            LabeledContent("Received", value: String(lab.received))
            LabeledContent("Simulated drops before send", value: String(lab.dropped))
            LabeledContent("Last delivery", value: lab.received == 0 ? "—" : "\(lab.elapsed) ms")
        }
    }
}

private struct Monitor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var lab: Lab
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Added delay", value: "\(Int(lab.delay)) ms")
                    Slider(value: $lab.delay, in: 0...2000, step: 100).accessibilityLabel("Added delay")
                    Toggle("Drop next action", isOn: $lab.dropNext)
                } footer: {
                    Text("These controls simulate delivery conditions on this device. Last delivery includes added delay.")
                }
                Stats()
                Section("Recent events") {
                    Button("Clear log") { lab.events.removeAll() }
                    ForEach(lab.events) { event in
                        VStack(alignment: .leading) {
                            Text(event.time, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(event.text)
                        }
                    }
                }
            }.navigationTitle("Monitor")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct Demos: View {
    @EnvironmentObject var lab: Lab
    @State private var draft = ""
    @State private var selected = 0
    let demos = ["Tic-tac-toe", "Dice", "Counter", "Chat", "Checklist"]
    let supplies = ["Water", "Apples", "Bread"]

    var body: some View {
        NavigationStack {
            List {
                Picker("Demo", selection: $selected) {
                    ForEach(demos.indices, id: \.self) { Text(demos[$0]).tag($0) }
                }
                if !lab.online { Text("Open a local room in the Local tab to play.") }
                if lab.busy { ProgressView("In progress") }
                Section {
                    if selected != 0 {
                        Picker("Send as", selection: $lab.seat) {
                            Text("Host").tag(0)
                            Text("Guest").tag(1)
                        }.pickerStyle(.segmented)
                    }
                    controls
                }.disabled(!lab.online || lab.busy)
                if let latest = lab.events.first {
                    Section("Last event") { Text(latest.text).font(.callout) }
                }
            }.navigationTitle("Demos")
        }
    }

    @ViewBuilder var controls: some View {
        switch selected {
        case 0:
            Text(lab.board.result ?? (lab.board.turn == 0 ? "Host’s turn · X" : "Guest’s turn · O")).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                ForEach(0..<9) { i in
                    let mark = lab.board.cells[i]
                    Button { send(.move(i), from: lab.board.turn) } label: {
                        Text(mark).font(.largeTitle.bold())
                            .foregroundStyle(mark == "X" ? Color.indigo : .teal)
                            .frame(maxWidth: .infinity).frame(height: 72)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain)
                        .disabled(!mark.isEmpty || lab.board.result != nil)
                        .accessibilityLabel("Square \(i + 1), \(mark.isEmpty ? "empty" : mark)")
                }
            }
            Button("Reset board") { send(.clear) }
        case 1:
            ForEach(0..<2) { i in
                LabeledContent(lab.names[i], value: lab.rolls[i] == 0 ? "—" : String(lab.rolls[i]))
            }
            Button("Roll a die") { send(.roll(Int.random(in: 1...6))) }
        case 2:
            Text(String(lab.count)).font(.largeTitle.monospacedDigit())
            HStack {
                Button("Subtract") { send(.count(-1)) }
                Spacer()
                Button("Add") { send(.count(1)) }
            }.buttonStyle(.bordered)
        case 3:
            TextField("Message", text: $draft)
            Button("Send") {
                send(.chat(String(draft.prefix(500))))
                draft = ""
            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ForEach(lab.chat.indices, id: \.self) { Text(lab.chat[$0]) }
        default:
            ForEach(supplies.indices, id: \.self) { i in
                Button { send(.toggle(i)) } label: {
                    Label(supplies[i], systemImage: lab.checked.contains(i) ? "checkmark.circle.fill" : "circle")
                }
            }
        }
    }

    func send(_ action: Action, from player: Int? = nil) {
        let sender = player ?? lab.seat
        Task { await lab.send(action, from: sender) }
    }
}

import VisionKit
import CoreImage.CIFilterBuiltins
import AVFoundation

private struct PairView: View {
    @StateObject private var match = NearbyMatch()
    @State private var invite: HostInvitation?
    @State private var code: URL?
    enum Mode: String, CaseIterable {
        case automatic = "Automatic · one scan"
        case manual = "Host approval · one scan"
        case mutual = "Mutual verification · two scans"
    }
    @State private var mode = Mode.automatic
    @State private var input = ""
    @State private var scanning = false
    @State private var scannedLink: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if match.activeRoom != nil {
                        Text(match.status).font(.headline)
                        if !match.connected {
                            Text("Allow Local Network on both devices and keep Pair open on the same Wi-Fi. Guest Wi-Fi may isolate players.")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("Open app settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                    }
                    if let code = match.invitation ?? code, !match.connected, !match.ended, invite != nil || match.published {
                        Text(invite == nil && match.invitation == nil ? "Show this reply to the host." : "Have the guest scan within five minutes. Keep this invitation private.")
                        if let image = qr(code) {
                            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                .padding(20).background(.white).frame(maxWidth: 350)
                        }
                        ShareLink(item: code.absoluteString)
                    }
                    if let room = match.activeRoom {
                        if match.connected {
                            nearbyBoard.disabled(match.recovering)
                            if match.recovering {
                                ProgressView("Reconnecting for up to 60 seconds…")
                            } else {
                                Button("Simulate interruption") { match.simulateInterruption() }
                            }
                        } else if match.ended {
                            if let channel = match.retryChannel {
                                Text("Retry on the guest first, then the host. This starts a new game.")
                                Button("Retry connection") {
                                    match.start(channel, host: match.seat == 0)
                                }.buttonStyle(.borderedProminent)
                            } else {
                                Text("Reset and create a fresh invitation.")
                            }
                        } else if let code = match.approvalCode {
                            Text("Check that the guest sees this code")
                            Text(code).font(.title.monospaced().bold())
                            HStack {
                                Button("Decline", role: .destructive) { match.decide(false) }
                                Button("Allow player") { match.decide(true) }.buttonStyle(.borderedProminent)
                            }
                        } else {
                            if let code = match.guestCode {
                                Text("Your verification code").font(.caption)
                                Text(code).font(.title.monospaced().bold())
                            }
                            ProgressView()
                            if let channel = match.retryChannel {
                                Button("Restart connection") { match.start(channel, host: match.seat == 0) }
                            }
                        }
                        Text(room.uuidString).font(.caption.monospaced())
                    } else {
                        if invite == nil {
                            Text("Connect both devices to the same Wi-Fi and allow local network access.").foregroundStyle(.secondary)
                            Picker("Host mode", selection: $mode) {
                                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            Button("Create invitation") {
                                process {
                                    guard mode == .mutual else {
                                        try match.create(identity(), approval: mode == .manual ? .manual : .automatic)
                                        return
                                    }
                                    let offer = try identity().invite(roomID: UUID())
                                    invite = offer
                                    code = offer.link
                                }
                            }.buttonStyle(.borderedProminent)
                        }
                        Button(invite == nil ? "Scan invitation" : "Scan guest reply") {
                            Task {
                                if DataScannerViewController.isSupported,
                                   await AVCaptureDevice.requestAccess(for: .video),
                                   DataScannerViewController.isAvailable {
                                    scanning = true
                                } else { error = "Camera unavailable. Paste the code below." }
                            }
                        }
                        TextField("Paste pairing link", text: $input)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        Button("Use link") { receive(input) }.disabled(input.isEmpty)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                    Button(match.connected ? "Leave match" : "Reset") { match.reset(); code = nil; invite = nil; error = nil; input = "" }
                }.padding()
            }
            .navigationTitle("Pair players")
            .sheet(isPresented: $scanning, onDismiss: {
                if let scannedLink {
                    self.scannedLink = nil
                    receive(scannedLink)
                }
            }) {
                Scanner { result in
                    scannedLink = result
                    if result == nil { error = "Scan failed. Paste the link instead." }
                    scanning = false
                }
            }
        }
    }

    @ViewBuilder private var nearbyBoard: some View {
        let mine = match.board.turn == match.seat
        Text(match.board.result ?? (mine ? "Your turn" : "Waiting for opponent"))
            .font(.title2.bold())
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
            ForEach(0..<9) { i in
                let mark = match.board.cells[i]
                Button { match.send(.play(i)) } label: {
                    Text(mark).font(.largeTitle.bold())
                        .foregroundStyle(mark == "X" ? Color.indigo : .teal)
                        .frame(maxWidth: .infinity).frame(height: 80)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                    .disabled(!mine || !mark.isEmpty || match.board.result != nil)
                    .accessibilityLabel("Square \(i + 1), \(mark.isEmpty ? "empty" : mark)")
            }
        }.frame(maxWidth: 400)
        if match.board.result != nil {
            if match.seat == 0 {
                Button("Play again") { match.send(.rematch) }.buttonStyle(.borderedProminent)
            } else {
                Text("The host can start a rematch.")
            }
        }
    }

    func identity() throws -> DeviceIdentity { try .persistent(service: "dev.stitchrelay.demo") }

    func process(_ operation: () throws -> Void) {
        do { error = nil; try operation() } catch { self.error = String(describing: error) }
    }

    func receive(_ text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            error = "Invalid pairing link"
            return
        }
        input = ""
        error = nil
        if let invite {
            Task {
                do {
                    let accepted = try await invite.accept(url)
                    guard self.invite === invite else { return }
                    match.start(accepted, host: true)
                    code = nil
                } catch { self.error = String(describing: error) }
            }
        } else {
            process {
                if url.host == "v2" {
                    try match.join(url, identity: identity())
                    return
                }
                let result = try identity().respond(to: url)
                code = result.reply
                match.start(result.channel, host: false)
            }
        }
    }

}

private func qr(_ url: URL) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(url.absoluteString.utf8)
    guard let image = filter.outputImage,
          let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
    return UIImage(cgImage: cg)
}

private struct Scanner: UIViewControllerRepresentable {
    let receive: (String?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() } catch { receive(nil) }
        }
        return scanner
    }
    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var receive: ((String?) -> Void)?
        init(_ receive: @escaping (String?) -> Void) { self.receive = receive }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in items {
                if let value = item.payloadStringValue {
                    scanner.stopScanning()
                    receive?(value)
                    receive = nil
                    return
                }
            }
        }
    }
}

private struct LobbyView: View {
    @StateObject private var lobby = NearbyRoom<Int>()
    @State private var name = ""
    @State private var capacity = 4
    @State private var manual = false
    @State private var scanning = false
    @State private var input = ""
    @State private var scanned: String?
    @State private var failure: String?
    @State private var rolls: [UUID: Int] = [:]
    @State private var currentRound: UUID?
    @State private var submitted: UUID?

    var body: some View {
        NavigationStack {
            List {
                if !lobby.status.isEmpty { Text(lobby.status).font(.headline) }
                if let failure { Text(failure).foregroundStyle(.red) }
                if let room = lobby.room {
                    roster(room)
                    if !lobby.reconnecting.isEmpty {
                        ProgressView("Reconnecting · seats held for up to 60 seconds")
                    }
                    if lobby.round != nil { game }
                    else { controls(room) }
                    if !lobby.isHost, let id = lobby.playerID, !lobby.reconnecting.contains(id) {
                        Button("Simulate interruption") { perform { try lobby.simulateInterruption(for: id) } }
                    }
                } else if lobby.joining {
                    Section("Joining") {
                        ProgressView()
                        if let code = lobby.verificationCode {
                            Text("Verification code · \(code)").monospaced()
                        }
                    }
                } else { setup }
                if lobby.room != nil || lobby.joining {
                    Button(lobby.isHost ? "Close room for everyone" : "Leave room", role: .destructive) {
                        lobby.leave()
                        failure = nil
                    }
                }
            }
            .navigationTitle("Lobby")
            .onAppear {
                let room = lobby
                let scores = $rolls
                let active = $currentRound
                room.onMessage = { [weak room] sender, roll in
                    guard let round = room?.round, (1...6).contains(roll) else { return }
                    if active.wrappedValue != round {
                        scores.wrappedValue = [:]
                        active.wrappedValue = round
                    }
                    if scores.wrappedValue[sender] == nil { scores.wrappedValue[sender] = roll }
                }
            }
            .sheet(isPresented: $scanning, onDismiss: {
                if let scanned { join(scanned); self.scanned = nil }
            }) {
                Scanner { value in
                    scanned = value
                    scanning = false
                    if value == nil { failure = "Scan failed. Paste the invitation instead." }
                }
            }
        }
    }

    private var setup: some View {
        Group {
            Section("Your player name") {
                TextField("1–24 characters", text: $name)
            }
            Section("Host a dice game") {
                Stepper("Seats including you · \(capacity)", value: $capacity, in: 2...8)
                Button("Create room") {
                    perform { try lobby.host(identity: identity(), name: name, capacity: capacity) }
                }.disabled(name.isEmpty)
            }
            Section("Join a room on the same Wi-Fi") {
                Button("Scan lobby invitation") {
                    Task {
                        if DataScannerViewController.isSupported,
                           await AVCaptureDevice.requestAccess(for: .video),
                           DataScannerViewController.isAvailable {
                            scanning = true
                        } else { failure = "Camera unavailable. Paste an invitation." }
                    }
                }.disabled(name.isEmpty)
                TextField("Paste lobby link", text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Join with link") { join(input) }.disabled(input.isEmpty || name.isEmpty)
            }
        }
    }

    private func roster(_ room: Room) -> some View {
        Section("Players · \(lobby.players.count) of \(room.capacity)") {
            ForEach(lobby.players) { player in
                HStack {
                    VStack(alignment: .leading) {
                        Text(player.name + (player.id == lobby.playerID ? " (you)" : ""))
                        Text(player.id == room.host ? "Host" : "Guest").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if lobby.reconnecting.contains(player.id) {
                        Text("Reconnecting").foregroundStyle(.orange)
                    } else if let round = lobby.round {
                        Text(round == currentRound ? rolls[player.id].map(String.init) ?? "Waiting" : "Waiting")
                    } else {
                        Text(player.ready ? "Ready" : "Waiting").foregroundStyle(player.ready ? Color.teal : .secondary)
                    }
                }
                .swipeActions {
                    if lobby.isHost && player.id != room.host {
                        Button("Remove", role: .destructive) { perform { try lobby.remove(player.id) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private func controls(_ room: Room) -> some View {
        if lobby.isHost && lobby.players.count < room.capacity {
            Section("Invite one player at a time") {
                if let code = lobby.approvalCode {
                    Text("Compare with the guest · \(code)").monospaced()
                    Button("Accept player") { perform { try lobby.decide(allow: true) } }
                    Button("Decline", role: .destructive) { perform { try lobby.decide(allow: false) } }
                } else if lobby.inviting {
                    if let url = lobby.invitation, let image = qr(url) {
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                            .padding(20).background(.white).frame(maxWidth: 350)
                        ShareLink(item: url.absoluteString)
                    } else { ProgressView() }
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

    private var game: some View {
        Section("High roll wins") {
            if currentRound == lobby.round, rolls.count == lobby.players.count, let highest = rolls.values.max() {
                let winners = lobby.players.filter { rolls[$0.id] == highest }.map(\.name)
                Text((winners.count == 1 ? "Winner · " : "Tie · ") + winners.joined(separator: ", ")).font(.headline)
            } else {
                Button("Roll once") {
                    perform {
                        try lobby.send(Int.random(in: 1...6))
                        submitted = lobby.round
                    }
                }.disabled(submitted == lobby.round)
            }
            if lobby.isHost { Button("Return everyone to lobby") { perform { try lobby.endRound() } } }
        }
    }

    private func identity() throws -> DeviceIdentity {
        try .persistent(service: "dev.stitchrelay.demo")
    }

    private func join(_ text: String) {
        perform {
            guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw PairingError.invalidCode
            }
            try lobby.join(url, identity: identity(), name: name)
            input = ""
        }
    }

    private func perform(_ operation: () throws -> Void) {
        failure = nil
        do { try operation() } catch { failure = String(describing: error) }
    }
}

private struct SyncView: View {
    @State private var store: SyncedStore<SavedItem>?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let store {
                    SavedSession(store: store)
                } else if let failure {
                    VStack {
                        Text("Couldn’t open saved session").font(.headline)
                        Text(failure)
                        Button("Try again") { load() }
                    }.padding()
                } else { ProgressView() }
            }
            .navigationTitle("Sync")
            .task { if store == nil { load() } }
        }
    }

    private func load() {
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let identity = try DeviceIdentity.persistent(service: "dev.stitchrelay.demo")
            let saved = try SyncedStore<SavedItem>(file: directory.appendingPathComponent("lab-v1.store"),
                                                   identity: identity)
            store = saved
            saved.resume()
        } catch { failure = error.localizedDescription }
    }
}

private struct SavedSession: View {
    @ObservedObject var store: SyncedStore<SavedItem>
    @State private var text = ""
    @State private var link = ""
    @State private var scan = false
    @State private var scanned: String?
    @State private var failure: String?
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                Label(store.detail.isEmpty ? (store.roomID == nil ? "Saved on this device" : "Sync paused") : store.detail,
                      systemImage: store.state == .synced ? "checkmark.circle.fill" : "internaldrive")
                if let failure { Text(failure).foregroundStyle(.red) }
                if store.roomID != nil {
                    if store.state == .paused || store.state == .failed {
                        Button("Resume sync") { store.resume() }
                    } else {
                        Button("Pause sync") { store.pause() }
                        if store.state == .synced {
                            Button("Simulate interruption") { store.simulateInterruption() }
                        }
                    }
                    Button("Unpair", role: .destructive) { confirm = true }
                } else { pairing }
            } footer: {
                Text("Sync shares all saved items with one trusted device. Both devices need to open Sync on the same network to exchange changes.")
            }
            if store.roomID != nil { savedGame }
            Section("Shared checklist") {
                HStack {
                    TextField("Add an item", text: $text)
                    Button("Add") {
                        perform {
                            try store.set(.task(String(text.prefix(120)), false), forKey: UUID().uuidString)
                            text = ""
                        }
                    }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ForEach(store.values.keys.sorted(), id: \.self) { key in
                    if case .task(let title, let done) = store.values[key] {
                        Button {
                            perform { try store.set(.task(title, !done), forKey: key) }
                        } label: {
                            Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
                                .strikethrough(done)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { perform { try store.remove(key) } }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Stop sharing? Both devices keep their saved data.", isPresented: $confirm, titleVisibility: .visible) {
            Button("Unpair this device", role: .destructive) { perform { try store.unpair() } }
        }
        .sheet(isPresented: $scan, onDismiss: {
            if let scanned { join(scanned); self.scanned = nil }
        }) {
            Scanner { result in
                scanned = result
                scan = false
                if result == nil { failure = "Scan failed. Paste the link instead." }
            }
        }
    }

    @ViewBuilder private var pairing: some View {
        if let url = store.invitation, let image = qr(url) {
            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                .padding(20).background(.white).frame(maxWidth: 350)
            ShareLink(item: url.absoluteString)
            Button("Cancel invitation") { store.pause() }
        } else if store.state == .connecting {
            Button("Cancel") { store.pause() }
        } else {
            Button("Create sync invitation") { perform { try store.invite() } }
            Button("Scan sync invitation") {
                Task {
                    if DataScannerViewController.isSupported,
                       await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                        scan = true
                    } else { failure = "Camera unavailable. Paste the link instead." }
                }
            }
            TextField("Paste sync link", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Join with link") { join(link) }.disabled(link.isEmpty)
        }
    }

    private var moves: [Int] {
        if case .game(let history) = store.values["board"] { return history }
        return []
    }

    private var savedGame: some View {
        Section("Saved game · You play \(store.isHost ? "X" : "O")") {
            if store.state != .synced {
                Text("Moves resume when both devices are up to date. Checklist edits still save offline.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let board = Board.replay(moves) {
                let mine = board.turn == (store.isHost ? 0 : 1)
                Text(board.result ?? (mine ? "Your turn" : "Waiting for opponent"))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                    ForEach(0..<9) { i in
                        Button {
                            perform { try store.set(.game(moves + [i]), forKey: "board") }
                        } label: {
                            Text(board.cells[i]).font(.largeTitle.bold())
                                .frame(maxWidth: .infinity).frame(height: 64)
                                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                            .disabled(!mine || board.result != nil || !board.cells[i].isEmpty || store.state != .synced)
                            .accessibilityLabel("Square \(i + 1) \(board.cells[i])")
                    }
                }
                if store.isHost && board.result != nil {
                    Button("New game") { perform { try store.set(.game([]), forKey: "board") } }
                        .disabled(store.state != .synced)
                }
            } else { Text("Invalid game history") }
        }
    }

    private func join(_ raw: String) {
        perform {
            guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw PairingError.invalidCode
            }
            try store.join(url)
            link = ""
        }
    }

    private func perform(_ operation: () throws -> Void) {
        failure = nil
        do { try operation() } catch { failure = String(describing: error) }
    }
}
