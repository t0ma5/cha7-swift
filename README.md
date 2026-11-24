# macos/ — the native client

`Cha7Core`: the crypto and the wire protocol of cha7 in Swift, with no UI, no
storage and no networking, and no third-party dependency. It is the first stage
of a full native macOS app (SwiftUI + Swift, not a web view), and it exists
before any interface code for one reason: a native client that disagrees with
the web client by one byte does not fail, it silently fails to decrypt. So the
bytes are proven first, against vectors the web client itself writes.

## Layout

| Path | What |
|---|---|
| `Package.swift` | Swift 6 tools, macOS 14, one library target, one test target, zero dependencies. |
| `Sources/Cha7Core/Bytes.swift` | `Data` hex, base64url (canonical: refuses non-shortest encodings) and `Canonical.bytes(context:fields:)`, the encoding every signature in cha7 is over. |
| `Sources/Cha7Core/AEAD.swift` | XChaCha20-Poly1305 (CryptoKit only has the 12-byte-nonce ChaChaPoly, so HChaCha20 is here), plus `Kdf`: SHA-256/512, HMAC, HKDF-SHA256. |
| `Sources/Cha7Core/Ed25519.swift` | Deterministic Ed25519 signing: scalars mod the group order, Edwards extended coordinates, RFC 8032 §5.1.5. |
| `Sources/Cha7Core/Field25519.swift` | 255-bit field in four 64-bit limbs, for the Edwards→Montgomery conversion CryptoKit does not do; `Montgomery` for X25519 publics, shared secrets and the seed conversion. |
| `Sources/Cha7Core/Keys.swift` | `Identity` (one 32-byte seed: signs with Ed25519, encrypts with the converted X25519 key), `Chain` and `RotatingKeys` (the daily chain, its records, and whether an epoch may still be sealed to). |
| `Sources/Cha7Core/Envelope.swift` | One message: signing bytes, associated data, the two DHs and the HKDF that make its key, `open`, and `seal`. |
| `Sources/Cha7Core/Blob.swift` | Media: blob key, nonce prefix, the per-chunk nonce and the get/put/share signing bytes. |
| `Sources/Cha7Core/Signing.swift` | The rest of the signed things: auth, rkey get, group state, membership join/admin, link. |
| `Sources/Cha7Core/Names.swift` | `cleanName` and `cleanFileName`, and the link code. |
| `Tests/Cha7CoreTests/Vectors.swift` | The reader for `Vectors/vectors.json` (`$CHA7_VECTORS` overrides the path). |
| `Tests/Cha7CoreTests/VectorsTests.swift` | The byte-exactness of the crypto against the web client. |
| `Tests/Cha7CoreTests/ProtocolVectorsTests.swift` | The byte-exactness of the strings and field lists. |
| `Vectors/vectors.json` | The golden vectors, generated. Regenerate, never hand-edit. |

## Running the checks

```bash
npm run vectors        # in the repository root: writes macos/Vectors/vectors.json
cd macos && swift test # 33 tests, every one of them driven by that file
```

`npm run vectors` is part of the contract on the TypeScript side: it runs 54
self-checks (the web client against itself) before it writes the file — 414 rows
in 39 sections — and a stale `vectors.json` is visible in `swift test` output
rather than being silently wrong, because the file carries the commit and the
protocol version it came from. (On the commit that regenerates it, the recorded
commit is the one before: the file is written before the commit exists.) Run
both after touching anything in `shared/src/` or `web/src/lib/` that touches
bytes.

## Stages

| Stage | What | Status |
|---|---|---|
| 0 | `Cha7Core`: crypto + protocol primitives, golden vectors, `swift test` | done |
| 1 | payload codec (the 28 payload types), envelope JSON, `config`, `Chain.fresh` | next |
| 2 | transport: the 15 HTTP endpoints and 11 WebSocket frames, GRDB storage, media as files on disk | |
| 3 | UI: `NavigationSplitView`, `LazyVStack`, light theme | |
| 4 | notifications and badge (no push: App Nap off), Keychain, backup file (that is where `scrypt` is used) | |
| 5 | P2P chat and voice calls, WebRTC through SPM | |

### Who consumes which vector section

`Stage 0` (tested today): `b64url`, `b64url_canonical`, `canonical`, `sha256`,
`sha512`, `hmac_sha256`, `hkdf_sha256`, `ed25519`, `ed25519_verify`,
`x25519_pub`, `ed_to_montgomery`, `to_montgomery_secret`, `x25519_shared`,
`xchacha20poly1305`, `xchacha20poly1305_reject`, `aead_reference`, `constants`,
`epochs`, `chain`, `rkey_record`, `rkey_record_rejects`, `rkey_get_bytes`,
`envelope`, `sealed`, `env_key_ok`, `blob`, `groups`, `names`, `file_names`,
`membership`, `auth_bytes`, `link`.

`Stage 1`: `payloads`, `payload_rejects` (no payload codec yet),
`envelope_rejects` (needs the JSON parser and the version gate), `config`,
`chain_fresh`, `unknown_payload`.

`Stage 4`: `scrypt` (three rows; the backup file is the only thing that wants
it, and a Swift scrypt is a day of work, not an hour).

Nothing consumes `constants` twice: it is the same `shared/src/protocol.ts`
limits, checked once so a limit that drifts fails something.

## Sharp edges found while building this

- **CryptoKit's Ed25519 sign is randomized on this OS.** Three calls with one
  key and one message give three signatures, all valid. The web client
  (@noble/curves) is deterministic per RFC 8032, and cha7 puts the signature on
  the wire, so signing is ours (`Ed25519.swift`) and only verification uses
  CryptoKit. Cost, release build on an Apple silicon laptop: **1.9 ms to sign**,
  **0.05 ms to verify** (CryptoKit's). Outgoing messages are the expensive
  direction: an afternoon of typing is nothing, a 10 000-message backup import
  is 19 seconds of signing and belongs off the main thread, while checking those
  same 10 000 signatures is half a second.
- **Two digits that were wrong and one property that caught them.** `p` is
  2^255 − 19, so limb 0 of `Field25519.p` ends in `ffed`, and the group order's
  limb 3 is `1 << 60`. A mistyped digit there leaves `3 * 3 = 9` perfect and
  every inverse wrong, so both have a test on the property (an element times its
  inverse is 1; the base point times the order is the identity) rather than on
  the digits.
- **`Field25519` is not constant-time and does not try to be.** It only ever
  sees public keys; the secret goes straight into CryptoKit's X25519 ladder.
- **The signature covers the ciphertext.** `Envelope.seal` sets `ct` before it
  signs. The vector generator once signed a header whose `ct` was still
  `undefined`, and the TypeScript `canonical()` happily hashed the string
  "undefined": the signature verified for nobody. `sealed.sig_check` and the
  Swift `testSealingIsByteForByte` are what keeps that from coming back.
- **noble is stricter than CryptoKit in both directions.** Some non-canonical
  public keys noble accepts and CryptoKit refuses, and some that both refuse are
  a `null` in the vectors rather than an error, so rejections are recorded
  (`x25519_shared`, `ed25519_verify`) instead of being skipped.
- **Signing costs 256 doublings.** `EdwardsPoint.multiplied(byScalar:)` is the
  plain double-and-add: no window, no precomputed table, because a table is
  another thing to get wrong and 1.8 ms is not a problem worth a bug.

## Not here yet

Networking, storage, payloads, JSON, UI. Nothing in this package reads or writes
a file, and `Envelope.open` returns bytes, not a decoded payload: that is
Stage 1's job. `Package.swift` has no dependencies on purpose — XChaCha20-Poly1305,
the Edwards→Montgomery conversion and (later) scrypt are the only three things
CryptoKit does not give us, and two of the three are in here.
