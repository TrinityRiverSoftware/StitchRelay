import CryptoKit
import Foundation
import Security

public enum PairingError: Error, Equatable {
    case invalidCode, expired, wrongPeer, consumed, keychain(OSStatus)
}

public struct DeviceIdentity: Sendable {
    fileprivate let key: Curve25519.KeyAgreement.PrivateKey
    public var publicKey: Data { key.publicKey.rawRepresentation }

    public init() { key = .init() }
    private init(bytes: Data) throws { key = try .init(rawRepresentation: bytes) }

    public static func persistent(service: String) throws -> Self {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "StitchRelay.identity.v1"
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data { return try Self(bytes: bytes) }
        guard status == errSecItemNotFound else { throw PairingError.keychain(status) }
        let device = Self()
        var item = query
        item[kSecValueData as String] = device.key.rawRepresentation
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem {
            let retry = SecItemCopyMatching(lookup as CFDictionary, &result)
            guard retry == errSecSuccess, let bytes = result as? Data else { throw PairingError.keychain(retry) }
            return try Self(bytes: bytes)
        }
        guard added == errSecSuccess else { throw PairingError.keychain(added) }
        return device
    }

    public func invite(roomID: UUID) throws -> HostInvitation {
        try HostInvitation(device: self, roomID: roomID)
    }

    public func respond(to link: URL) throws -> (reply: URL, channel: PairedChannel) {
        let offer = try Code.parse(link, kind: "invite")
        guard offer.guest == nil else { throw PairingError.invalidCode }
        let channel = try PairedChannel(device: self, offer: offer, peer: offer.host, hosting: false)
        var reply = offer
        reply.guest = publicKey
        return (try reply.link("reply"), channel)
    }
}

private struct Code: Codable, Sendable {
    let room: UUID
    let nonce: UUID
    let expires: Int
    let host: Data
    var guest: Data?

    func link(_ kind: String) throws -> URL {
        let body = try JSONEncoder().encode(self).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        guard let url = URL(string: "stitchrelay://v1/\(kind)#\(body)") else { throw PairingError.invalidCode }
        return url
    }

    static func parse(_ url: URL, kind: String, now: Date = Date()) throws -> Self {
        let prefix = "stitchrelay://v1/\(kind)#"
        let value = url.absoluteString
        guard value.utf8.count <= 1024, value.hasPrefix(prefix),
              let bytes = Data(base64Encoded: String(value.dropFirst(prefix.count))
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")),
              let code = try? JSONDecoder().decode(Self.self, from: bytes),
              code.host.count == 32 else { throw PairingError.invalidCode }
        let remaining = Double(code.expires) - now.timeIntervalSince1970
        guard remaining > 0, remaining <= 330 else { throw PairingError.expired }
        return code
    }
}

public actor HostInvitation {
    public nonisolated let link: URL
    private let offer: Code
    private let device: DeviceIdentity
    private var consumed = false

    fileprivate init(device: DeviceIdentity, roomID: UUID) throws {
        self.device = device
        offer = Code(room: roomID, nonce: UUID(), expires: Int(Date().timeIntervalSince1970) + 300, host: device.publicKey)
        link = try offer.link("invite")
    }

    public func accept(_ reply: URL) throws -> PairedChannel {
        guard !consumed else { throw PairingError.consumed }
        let code = try Code.parse(reply, kind: "reply")
        guard code.room == offer.room, code.host == offer.host, code.nonce == offer.nonce,
              code.expires == offer.expires, let guest = code.guest else { throw PairingError.wrongPeer }
        let channel = try PairedChannel(device: device, offer: offer, peer: guest, hosting: true)
        consumed = true
        return channel
    }
}

public struct PairedChannel: Sendable {
    public let roomID: UUID
    public let peerKey: Data
    let archive: PairingArchive
    private let sending: SymmetricKey
    private let receiving: SymmetricKey

    fileprivate init(device: DeviceIdentity, offer: Code, peer: Data, hosting: Bool) throws {
        guard peer != device.publicKey else { throw PairingError.wrongPeer }
        archive = PairingArchive(room: offer.room, nonce: offer.nonce, expires: offer.expires,
                                 peer: peer, hosting: hosting)
        roomID = offer.room
        peerKey = peer
        let secret = try device.key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
        let salt = Data((offer.nonce.uuidString + offer.room.uuidString + String(offer.expires)).utf8)
        let participants = offer.host + (hosting ? peer : device.publicKey)
        func derive(_ role: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                sharedInfo: Data("StitchRelay/v1/\(role)".utf8) + participants, outputByteCount: 32)
        }
        sending = derive(hosting ? "host" : "guest")
        receiving = derive(hosting ? "guest" : "host")
    }

    public func seal<T: Encodable>(_ value: T) throws -> Data {
        try ChaChaPoly.seal(JSONEncoder().encode(value), using: sending).combined
    }

    public func open<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        let bytes = try ChaChaPoly.open(.init(combined: data), using: receiving)
        return try JSONDecoder().decode(type, from: bytes)
    }
}

public enum PairingApproval: Sendable {
    case automatic, manual
}

/// Only the opaque room ID is advertised. The QR fragment stays out of Bonjour.
struct ScanOffer {
    static let prefix = "stitchrelay://v2/join#"
    let room: UUID
    let url: URL
    let approval: PairingApproval
    private let device: DeviceIdentity
    private let offer: Code
    private let key: SymmetricKey

    init(device: DeviceIdentity, room: UUID, approval: PairingApproval) throws {
        self.device = device
        self.room = room
        self.approval = approval
        offer = Code(room: room, nonce: UUID(), expires: Int(Date().timeIntervalSince1970) + 300,
                     host: device.publicKey)
        key = SymmetricKey(size: .bits256)
        let token = key.withUnsafeBytes { Data($0).base64EncodedString() }
        let body = try JSONEncoder().encode(offer).base64EncodedString()
        guard let link = URL(string: Self.prefix + body + "." + token) else { throw PairingError.invalidCode }
        url = link
    }

    static func respond(_ url: URL, device: DeviceIdentity) throws -> (PairedChannel, Data) {
        let raw = url.absoluteString
        guard raw.utf8.count <= 1024, raw.hasPrefix(prefix) else { throw PairingError.invalidCode }
        let parts = raw.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let secret = Data(base64Encoded: String(parts[1])), secret.count == 32,
              let link = URL(string: "stitchrelay://v1/invite#" + parts[0]) else { throw PairingError.invalidCode }
        let result = try device.respond(to: link)
        let packet = try ChaChaPoly.seal(device.publicKey, using: SymmetricKey(data: secret))
        return (result.channel, packet.combined)
    }

    func accept(_ packet: Data) throws -> PairedChannel {
        guard Date().timeIntervalSince1970 < Double(offer.expires) else { throw PairingError.expired }
        let peer = try ChaChaPoly.open(.init(combined: packet), using: key)
        return try PairedChannel(device: device, offer: offer, peer: peer, hosting: true)
    }
}

// Persist the original key agreement context, never the invitation token or traffic keys.
struct PairingArchive: Codable {
    let room: UUID
    let nonce: UUID
    let expires: Int
    let peer: Data
    let hosting: Bool

    func restore(using device: DeviceIdentity) throws -> PairedChannel {
        let code = Code(room: room, nonce: nonce, expires: expires, host: hosting ? device.publicKey : peer)
        return try PairedChannel(device: device, offer: code, peer: peer, hosting: hosting)
    }
}

extension DeviceIdentity {
    var storageKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key.rawRepresentation),
                               info: Data("StitchRelay/store/v1".utf8), outputByteCount: 32)
    }
}
