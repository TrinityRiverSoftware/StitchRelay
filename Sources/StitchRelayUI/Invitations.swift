import SwiftUI
import CoreImage.CIFilterBuiltins

/// Routes codes to the intended screen. The core API still validates the invitation.
public enum InvitationKind: Sendable, CaseIterable {
    case pairing, reply, room, sync

    public func parse(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 1024, let separator = text.firstIndex(of: "#") else { return nil }
        let route = text[..<separator]
        let body = text[text.index(after: separator)...]
        guard !body.isEmpty, body.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || [43, 45, 46, 47, 61, 95].contains($0)
        }) else { return nil }
        switch (self, route) {
        case (.pairing, "stitchrelay://v1/invite"), (.pairing, "stitchrelay://v2/join"),
             (.reply, "stitchrelay://v1/reply"), (.room, "stitchrelay://v2/room"),
             (.sync, "stitchrelay://v2/sync"):
            return URL(string: text)
        default: return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .pairing: "Scan invitation"
        case .reply: "Scan guest reply"
        case .room: "Scan lobby invitation"
        case .sync: "Scan sync invitation"
        }
    }
}

/// Displays a high-contrast QR code without exposing the invitation text to VoiceOver.
public struct RelayQRCode: View {
    private let url: URL
    private static let context = CIContext(options: [.useSoftwareRenderer: true])

    public init(_ url: URL) { self.url = url }

    static func render(_ url: URL) -> CGImage? {
        let data = Data(url.absoluteString.utf8)
        guard data.count <= 1024 else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)) else { return nil }
        return context.createCGImage(image, from: image.extent)
    }

    public var body: some View {
        if let image = Self.render(url) {
            Image(decorative: image, scale: 1)
                .interpolation(.none).resizable().scaledToFit()
                .padding(20).background(.white)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Private invitation QR code")
        } else {
            Label("Unable to display this code", systemImage: "exclamationmark.triangle")
        }
    }
}

/// A private invitation with optional system sharing. Pass only a published link.
public struct RelayInvitationView: View {
    private let url: URL
    private let allowsSharing: Bool

    public init(_ url: URL, allowsSharing: Bool = true) {
        self.url = url
        self.allowsSharing = allowsSharing
    }

    public var body: some View {
        VStack(spacing: 12) {
            RelayQRCode(url).frame(maxWidth: 350)
            if allowsSharing {
                ShareLink(item: url.absoluteString) { Label("Share private link", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
            }
        }.frame(maxWidth: .infinity)
    }
}

/// Combines paste entry and an optional iOS camera sheet. Calls onJoin after dismissal.
public struct RelayJoinView: View {
    private let kind: InvitationKind
    private let cameraEnabled: Bool
    private let onJoin: (URL) -> Void
    @State private var text = ""
    @State private var invalid = false
    @State private var scanning = false
    @State private var scanned: String?

    public init(_ kind: InvitationKind = .pairing, cameraEnabled: Bool = true,
                onJoin: @escaping (URL) -> Void) {
        self.kind = kind
        self.cameraEnabled = cameraEnabled
        self.onJoin = onJoin
    }

    public var body: some View {
        VStack(spacing: 12) {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            if cameraEnabled {
                Button { scanning = true } label: {
                    Label(kind.title, systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderless)
                .sheet(isPresented: $scanning, onDismiss: {
                    if let value = scanned { scanned = nil; submit(value) }
                }) {
                    RelayScannerView { result in
                        scanned = result
                        scanning = false
                    }
                }
            }
            #endif
            TextField("Paste private link", text: $text)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled().textFieldStyle(.roundedBorder)
                .onSubmit { submit(text) }
            Button("Use link") { submit(text) }
                .buttonStyle(.borderless)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if invalid {
                Label("This code doesn’t match the invitation expected here.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red)
            }
        }
        .id(kind)
    }

    private func submit(_ raw: String) {
        guard let url = kind.parse(raw) else { invalid = true; return }
        invalid = false
        text = ""
        onJoin(url)
    }
}
