# Handle interruptions and saved state

Choose between a temporary connection, a host-led game and a durable two-device replica.

## Keep an active game running

Retain the original link and its single events reader while reconnecting. A socket failure or heartbeat timeout starts up to 60 seconds of recovery when both peers support it. Watch `isRecovering` and `onRecoveryChange` to pause input. The 64-message queue includes unacknowledged sends. Handle `queueFull` by slowing down or rejecting input.

A transport receipt says the remote stream accepted a message. Save application state separately when processing must survive a crash. After a closed event, create a new link. Call `close()` on deliberate exit.

## Run a multiplayer room

The host issues one invitation per guest. Room messages pass through the host, which can read them and assigns the sender ID. Names are display labels. Validate moves and permissions using player IDs. Every player, including the sender, receives each broadcast.

Start a round only when `canStart` is true. Interrupted seats remain reserved during recovery. Losing a seat ends the current round. Calling `leave()` on the host closes the room. There is no host migration.

## Save a small collection

Create a ``SyncedStore`` with an app-private file URL and a stable ``DeviceIdentity/persistent(service:)``. Use the same Codable value schema on both sides. One device calls `invite()` and the other calls `join(_:)`. This merges all records on both devices. Use one file per collection and one live owner per file.

Call `resume()` on launch. Offline changes remain local until both peers are active on a reachable network. Each key resolves independently by logical revision. Equal revisions prefer a deletion, then the greater writer UUID. Tombstones persist. The entire snapshot is rewritten for each change.

Pausing keeps the pairing. Unpairing removes it locally and retains data. Losing the original identity makes the encrypted file unreadable. A new pairing shares the retained collection, so inspect or separate data before changing partners.
