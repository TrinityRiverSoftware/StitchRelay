import Foundation
import Vision
import Testing
import StitchRelay
@testable import StitchRelayUI

@Test @MainActor func invitationRouting() throws {
    let device = DeviceIdentity()
    let invite = try device.invite(roomID: UUID())
    let reply = try DeviceIdentity().respond(to: invite.link)
    let link = try NearbyLink<Int>.host(identity: device)
    defer { link.close() }
    let oneScan = try #require(link.invitation)
    let room = oneScan.absoluteString.replacingOccurrences(of: "/join#", with: "/room#")
    let sync = oneScan.absoluteString.replacingOccurrences(of: "/join#", with: "/sync#")
    let cases: [(InvitationKind, String)] = [
        (.pairing, oneScan.absoluteString), (.pairing, invite.link.absoluteString),
        (.reply, reply.reply.absoluteString), (.room, room), (.sync, sync)
    ]
    for (expected, raw) in cases {
        for kind in InvitationKind.allCases {
            let parsed = kind.parse(" \n" + raw + "\n")
            #expect(parsed?.absoluteString == (kind == expected ? raw : nil))
        }
        let url = try #require(expected.parse(raw))
        let image = try #require(RelayQRCode.render(url))
        #expect(image.width == image.height && image.width > 100)
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let matches = request.results?.filter { $0.payloadStringValue == raw }
        #expect(matches?.count == 1)
    }
}

@Test func rejectsUnrelatedInput() {
    for bad in ["", "https://example.org", "stitchrelay://v2/join#", "stitchrelay://v2/join#a b",
                "stitchrelay://v2/join#one#two", "stitchrelay://v2/join#" + String(repeating: "a", count: 1024)] {
        #expect(InvitationKind.pairing.parse(bad) == nil)
    }
}
