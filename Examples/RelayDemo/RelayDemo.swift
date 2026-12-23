import SwiftUI
import StitchRelay

@main
struct RelayDemo: App {
    var body: some Scene { WindowGroup { TabView { PairView().tabItem { Label("Pair", systemImage: "qrcode") }; MatchView().tabItem { Label("Local", systemImage: "die.face.5") } } } }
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

import VisionKit
import CoreImage.CIFilterBuiltins
import AVFoundation

private struct PairView: View {
    @State private var invite: HostInvitation?
    @State private var code: URL?
    @State private var channel: PairedChannel?
    @State private var input = ""
    @State private var scanning = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let code {
                        Text(invite == nil ? "Show this reply to the host." : "Have the guest scan this code within five minutes.")
                        if let image = qr(code) {
                            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                .padding(20).background(.white).frame(maxWidth: 350)
                        }
                        ShareLink(item: code.absoluteString)
                    }
                    if let channel {
                        Text(invite == nil ? "Waiting for the host to scan your reply." : "Reply accepted")
                        Text(channel.roomID.uuidString).font(.caption.monospaced())
                        Text("Keys only. Game moves stay on this device.").foregroundStyle(.secondary)
                    } else {
                        if invite == nil {
                            Button("Create invitation") {
                                process { 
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
                    Button("Reset") { code = nil; invite = nil; channel = nil; error = nil; input = "" }
                }.padding()
            }
            .navigationTitle("Pair players")
            .sheet(isPresented: $scanning) {
                Scanner { result in
                    scanning = false
                    if let result { receive(result) } else { error = "Scan failed. Paste the link instead." }
                }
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
                    channel = accepted
                    code = nil
                } catch { self.error = String(describing: error) }
            }
        } else {
            process {
                let result = try identity().respond(to: url)
                code = result.reply
                channel = result.channel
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
