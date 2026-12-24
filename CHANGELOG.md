# Changelog

## 0.9.0

- Keep an interrupted player's identity reserved while their seat reconnects.
- Check peer session purpose during setup when both devices advertise it. Legacy peers can omit this field. Use matching package versions for consistent behavior.
- Check invitation length and public key sizes, validate incoming rosters and mark network diagnostics private.
- Add regression tests for expired links, concurrent replies, mismatched connections and duplicate seats during recovery.
- Add reference documentation, DocC guides, GitHub Actions checks and contributor and security guidance.

No public API or stored snapshot migration is required for this release.

## 0.8.0

Added the optional StitchRelayUI product and integrated its QR, pairing, status and lobby controls into the Lab.

## 0.7.0

Added encrypted two-device replicas, saved game restoration and offline checklist edits.

## 0.6.0

Added automatic connection recovery, ordered replay and interruption diagnostics.

## 0.5.0

Added single-scan invitations, optional host approval, multiplayer rooms and the Lobby demo.

## 0.4.0

Added Bonjour discovery, encrypted TCP messaging and a two-device game.

## 0.3.0

Added StitchRelay Lab with local simulations and delivery diagnostics.

## 0.2.0

Added Keychain identity storage, mutual QR pairing and encrypted payloads.

## 0.1.0

Introduced local sessions, typed messages, tests and an iOS example under the MIT license.
