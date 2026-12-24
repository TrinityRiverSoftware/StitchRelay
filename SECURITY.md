# Security and privacy

StitchRelay is pre-1.0 software for low-rate collaboration and games between trusted participants. The 0.9 review was an internal code review with regression tests. No independent audit has been performed. Avoid sensitive or safety-critical data.

## Reporting a concern

Use **Security → Report a vulnerability** on the GitHub repository if the private reporting option is available. Otherwise request a private contact from the maintainer without including technical details publicly. Include the package version, platform, expected behavior and impact in the private report. Use synthetic test data. Never send a live QR code, invitation, Keychain material or saved replica.

## Trust boundaries

- **Invitations.** Treat a QR code or link as a private credential. Automatic entry accepts the first eligible holder who can reach the host. Use manual verification for games when possible. Compare the code on a trusted screen before accepting. Codes and direct pairing links contain or derive from persistent public identities. A screenshot or clipboard history may retain them.
- **Local network.** Bonjour advertises a service identifier. Nearby observers can see network metadata. A client can occupy a listener during setup and interrupt a connection. There is no availability guarantee or internet fallback.
- **Paired connections.** CryptoKit provides key agreement and authenticated encryption. Persistent device keys do not provide forward secrecy. Raw PairedChannel does not track replay. NearbyLink confirms the connection and checks sequence numbers. Protocol and application compatibility remain the caller’s responsibility.
- **Rooms.** The host can read and modify forwarded game traffic. A display name is not an authenticated identity. Validate game moves and enforce authorization in the app. The Lab dice example relies on client-generated rolls.
- **Sync.** Both peers can read, overwrite and delete shared values. Only pair trusted devices. The local snapshot is encrypted using a key derived from the app identity. Losing the identity makes that file unreadable. Unpairing keeps the data on both devices. A future partner receives retained records. Separate collections by file and do not use this small-data store for unbounded inputs.
- **Logging.** Keep debug exports private. Avoid logging messages, scanned URLs, personal names, file paths and reusable device identifiers. The demo scanner passes decoded text to the app for processing.

## Release review

The 0.9 checks cover invitation expiry and single-use admission, connection purpose matching between current peers, duplicate identities during seat recovery, ordered recovery, failed file writes and reopening with a different identity. They do not establish resistance to every network failure, malicious client or compromised device. Recheck permissions, identity storage and the behavior of real devices for each application.
