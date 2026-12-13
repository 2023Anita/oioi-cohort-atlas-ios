# P2 — department space, encrypted sync, second centre (b6, hardened in b7)

No server, no iCloud / CloudKit (App Review 5.1.3(ii)), no paid service. Everything below runs on the members'
devices; packages move nearby (Multipeer Connectivity) or by AirDrop / Files.

## Department space (科室空间)
- One space = one hospital + department sharing one project. Created on the project's 协作 page; the creating
  device is the **owner**. Roles: owner (invites, changes roles, removes members, rotates the key), **editor**
  (录入: adds PDFs, extracts, reviews, edits values), **viewer** (只读: sees everything; its changes are never sent).
- Each device has an identity in the Keychain (this device only): Ed25519 signing key + X25519 key-agreement key.
- **Invite code** (`OIOICA1.` + base64url JSON; QR = `oioicohortatlas://join?c=…`, opens the app from the iOS Camera):
  owner-signed space genesis (space id, project, hospital, department, owner key), owner-signed invite token (role,
  expiry, device limit) and the current space key. The code is the secret: show the QR in person or AirDrop it.
- Joining creates the shared project locally (empty placeholder) and a self-signed roster entry backed by the invite;
  every device accepts it only if the owner's signature, role, expiry and device limit check out. Owner edits
  (role change, removal) are owner-signed roster revisions and always win over self-joins.
- **Removal rotates the key**: new space key (epoch N+1) wrapped for each remaining member's X25519 key, carried in
  the clear header of later packages; the removed device cannot unwrap it and its later packages are refused.

## Change packages (`.cohortsync`)
- Binary: magic ‖ header JSON ‖ Ed25519 signature (author device, over SHA-256(header ‖ ciphertext)) ‖ ciphertext.
  Ciphertext = ChaCha20-Poly1305 of the payload JSON, key = HKDF-SHA256(space key, package id), header bound as AAD.
- Payload: roster entries, changed rows, source PDFs (deduplicated by SHA-256), the sender's sequence number.
- Rows synced: project, project settings, reviewers, patients (incl. the per-patient date shift, so all members shift
  new imports the same way), admissions, ward stays, documents (metadata; `storedPath` stays local), specimens,
  field definitions + revisions, derivation rules, non-derived field values, lab results, clinical events,
  observations, audit entries. Derived values are recomputed on each device; sync-import audit entries and
  evaluation runs stay local.
- **Change tracking by content hash** (`syncState`): before a package is built or applied every shared row is hashed;
  a moved hash = local change (version + 1, author = this device, next sequence number). Rows with device-specific
  ids (field definitions, rules, values) use natural keys (`key`, `target|instance`, `patient|field|instance|slot`).
- **Incremental**: to a nearby device — everything that device has not acknowledged, except what came from it; to a
  file — this device's own changes since the last export (+ its own PDFs); a **full package** carries everything
  (new members). Re-importing a package, or the same rows from another package, changes nothing (idempotent).
- **Merge** per row with its hash history: duplicate / fast-forward / stale / insert, otherwise **conflict**: the local
  version stays and the conflict is listed (mine vs theirs per column) for a person to keep one; the resolution is
  a new version descending from both, so all devices converge.
- **Same PDF added by two members**: kept as one document (the first copy); the duplicate document and its facts are
  not imported (no double-counted results); the file is stored once (content-addressed).
- Every import / export / invite / join / removal / resolution is in the sync log; imports also in the project audit log.
- Attribution: documents show "来自 <member>" (first author of the row).

## Nearby auto-sync (Multipeer Connectivity)
- While the app is in the foreground, each space with auto-sync on is advertised under service
  `_oioi-cohortsync._tcp/_udp` with a discovery tag = HMAC(space key, space id) (reveals neither id nor key). Peers
  with a common tag connect (one side invites); the Multipeer session is encrypted (`.required`).
- Handshake (`NearbyExchange`): hello (space, device, nonce, roster entry) → proof = HMAC(space key, transcript) +
  Ed25519 signature by a roster member → verify (key known, active member, not removed) → one incremental sealed
  package each way → acknowledgement (the sender then advances that peer's sequence) → per-member "last synced".
  Re-run every 2 minutes while both stay in range; stalled exchanges are dropped after 5 minutes.
- Messages carry sequence numbers (large packages travel as Multipeer resources) and are reordered on arrival.

## Second centre (多中心)
- Export (`CenterExchange`): zip of `analysis.csv` (centre code, centre-prefixed research ID, every active non-text
  variable, instances as `key__iN`, missing codes −91…−94; dates as stored = shifted) + `manifest.json` (Field IDs,
  labels, type, unit, codes, definition fingerprint, SHA-256 of the CSV). No free text, PDFs, facts or date shifts.
- Import: checksum, identifier scan (ID-card / mobile numbers refused), match by Field ID + key → report (missing /
  extra, Field ID ↔ key disagreements, type, unit, codes, changed definitions, out-of-range values, unknown codes).
  Re-import of a centre replaces its table. Merged CSV = local table + each centre on the local columns.
- b7 (P3): per-centre **mapping** (remote variable → local key, remote code → local code, unit factor per variable;
  suggestions only for identical names and types, factors never guessed, a person accepts them), applied to the
  match report and the merged CSV; **多中心汇总** = rows and completeness per centre, columns where one centre is
  clearly less complete than the pool, CSV export.

## Transport protocol (future intranet server)
`SyncPackageTransport` (store-and-forward: `deliver(package, spaceId, recipient)` / `fetch(spaceId, after: cursor)`)
and `SyncPeerChannel` (live, ordered `send` / `receive`). Files and Multipeer implement them today. A hospital
intranet relay would need only:
1. `POST /spaces/{spaceId}/packages` — body = sealed package bytes (opaque), optional `recipient` device id;
   returns a monotonically increasing cursor. `GET /spaces/{spaceId}/packages?after=<cursor>` — packages after it.
2. Authentication without accounts: the device signs `(spaceId | timestamp | body hash)` with its Ed25519 key; the
   relay keeps the space's public roster (the owner uploads signed roster entries) to reject non-members, or simply
   accepts any signed package and lets devices verify (they already do).
3. Retention (e.g. 90 days), size limits (PDFs), TLS inside the intranet, no plaintext ever (it cannot decrypt).
4. Optional: push to devices on the same LAN (WebSocket) to implement `SyncPeerChannel`.
No change to the package format, merge or crypto is needed.

## b7 changes (multi-device hardening)
- **Device binding:** each space records this device's id (`syncSpace.myDeviceId`); spaces joined before b7 are
  bound on first launch.
- **Read-only lock:** viewers and removed devices get `ProjectAccess.readOnly` — editing controls are disabled, pages
  show a lock banner, and the store refuses writes (`RepositoryError.readOnly`). Their packages still carry no data.
- **Field ID blocks:** the owner keeps Field IDs below 600000 and signs a block per member into the roster
  (F600000 + n × 1000 … + 999). A member adds variables only inside its block (none yet → "sync with the owner
  once"; full → "ask the owner"). Two devices can no longer give one Field ID to two different variables.
- **Research ID ranges:** patients created on a member get `<centre>-M<n>-0001…` (owner: `<centre>-0001…`);
  duplicate study codes already present are listed on the 协作 page.
- **Same PDF on two devices:** the canonical document is the one with the smaller id on every device (b6 kept the
  first one seen, which could differ between devices).
- **Nearby:** a refused package is answered with a reject message (no silent stall); discovery tags are computed per
  key epoch, so devices on the old and the new key still find each other during a rotation.
- **Key records** list removed devices; a device that missed the removal still refuses them.
- **Conflicts** whose two sides became equal through later packages close themselves.
- **Late joiners:** with an invite made before a rotation, the owner re-wraps the current key for them.
- **Saved cohort queries** (`cohortQuery`) are synced like other project rows; centre mappings stay local with each
  centre import.
- Verified by MultiDeviceSimulationTests (3–5 simulated devices, files + loopback nearby channel) on Linux; a CI job
  (`ios-nearby`, informational) runs the in-app nearby self-test between two simulators.

## Known limits
- (b7: viewer editing is now locked; Field IDs and study codes come from per-member ranges.)
- A file package relays only the sender's own changes; with three or more members exchanging only files, send a
  full package now and then (nearby sync relays everything).
- Packages are built in memory (large PDF sets → large packages); no compression.
- Invite codes are bearer secrets until they expire; the device limit is enforced by every receiving device.
- Export compliance: the app now contains end-to-end encryption (CryptoKit). `ITSAppUsesNonExemptEncryption` stays
  false for internal TestFlight; review the export-compliance answer before any App Store submission.
