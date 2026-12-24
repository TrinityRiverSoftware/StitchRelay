import SwiftUI
import StitchRelay

@main
struct RelayDemo: App {
    @StateObject private var lab = Lab()

    var body: some Scene {
        WindowGroup {
            TabView {
                Dashboard().tabItem { Label("Room", systemImage: "person.2") }
                Demos().tabItem { Label("Demos", systemImage: "gamecontroller") }
                PairView().tabItem { Label("Pair", systemImage: "qrcode") }
                Monitor().tabItem { Label("Monitor", systemImage: "waveform.path.ecg") }
            }
            .environmentObject(lab)
            .task { await lab.connect() }
        }
    }
}

private struct Dashboard: View {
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
                if !lab.online { Text("Open a local room in the Room tab to play.") }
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
                            nearbyBoard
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

    func qr(_ url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let image = filter.outputImage,
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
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
