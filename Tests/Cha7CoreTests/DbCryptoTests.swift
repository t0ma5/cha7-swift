// The app lock, the crypto: the derivation the web client derives, the
// wrapping of the database key, and the sealing of a row.
//
// What is pinned here is what a wrong answer would make expensive: a PIN that
// opens nothing, a sealed row that opens with the wrong key, and a database
// that keeps its contents in the clear after the lock was turned on.
//
// The vectors are the RFC's own: HKDF-SHA256 and scrypt computed outside the
// app (with Python's hashlib and hmac), so they are a check on the derivation
// and not a check of the app against itself. The web client's
// `scripts/lock-test.ts` is not in this checkout, so there is nothing to
// import from it.

import XCTest
@testable import Cha7Core

final class DbCryptoTests: XCTestCase {
    /// A PIN and the salt it is stretched with: the vectors below are these
    /// two, and the results, computed outside the app.
    private let pin = "123456"
    private var salt: Data { Data((1...16).map { UInt8($0) }) }
    /// The inbox's half: 32 bytes only it holds.
    private var serverSecret: Data { Data((65...96).map { UInt8($0) }) }

    // ---------- the derivation ----------

    /// The slow hash of a PIN, and everything that comes from it: the proof
    /// the inbox shows, the key the database key is wrapped under with the
    /// inbox's half, and the hash that recognises the panic PIN without the
    /// network.
    func testThePinDerivesWhatTheWebClientDerives() throws {
        let stretched = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: salt))
        XCTAssertEqual(stretched.count, 32)
        XCTAssertEqual(Base64URL.encode(stretched), "oLQGCwlTzJiub1QvfmWKL4GQoPJo4tnGDXCvy4a6Aqg")

        XCTAssertEqual(DbCrypto.pinProof(stretched), "sUWahepSaSOv2PP-OL6nHsoKT2fzm_3sUaxhe7VtV6c")
        XCTAssertEqual(DbCrypto.panicLocalHash(stretched).base64URL,
                       "CPfk3X5Kh0hv09B2cAs3LmqirVNKN9LPDl917Q7ASXM")

        let wrapKey = try XCTUnwrap(DbCrypto.pinWrapKey(stretched, serverSecret: serverSecret))
        XCTAssertEqual(wrapKey.base64URL, "b8bwYQtITS8Cn0VSWeYEYdeOTyFYQ5bpgre_0Hx5yWw")

        // The inbox's half must be the inbox's half.
        XCTAssertNil(DbCrypto.pinWrapKey(stretched, serverSecret: Data(repeating: 1, count: 31)))
    }

    /// The passkey's answer is stretched the same way, with another label: a
    /// key that opens the PIN's wrapping must not open the passkey's.
    func testThePasskeyDerivesItsOwnKey() throws {
        let prf = Data((1...32).map { UInt8($0) })
        let bio = try XCTUnwrap(DbCrypto.bioWrapKey(prf: prf))
        XCTAssertEqual(bio.base64URL, "SiSoRoWJmYKWGtWUK9IUlJJ7qalAzqraDkI2JJ98nwo")
        XCTAssertNil(DbCrypto.bioWrapKey(prf: Data(repeating: 0, count: 31)))
    }

    /// The same PIN, the same salt, the same bytes: the derivation is a
    /// function and not a lottery.
    func testTheSamePinStretchesToTheSameBytes() throws {
        let a = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: salt))
        let b = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: salt))
        XCTAssertEqual(a, b)
        let other = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: Data(repeating: 9, count: 16)))
        XCTAssertNotEqual(a, other)
    }

    // ---------- the database key ----------

    /// A fresh database key is 32 random bytes, and two of them are not the
    /// same.
    func testTheDatabaseKeyIsFreshEveryTime() {
        let a = DbCrypto.newDbKey()
        let b = DbCrypto.newDbKey()
        XCTAssertEqual(a.count, 32)
        XCTAssertNotEqual(a, b)
    }

    /// The database key, wrapped under the PIN's key and opened again.
    func testTheDatabaseKeyIsWrappedAndUnwrapped() throws {
        let dk = DbCrypto.newDbKey()
        let stretched = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: salt))
        let wrapKey = try XCTUnwrap(DbCrypto.pinWrapKey(stretched, serverSecret: serverSecret))
        let wrapped = try XCTUnwrap(DbCrypto.wrapDbKey(wrapKey: wrapKey, how: .pin, lockId: "lock1", dk: dk))
        XCTAssertNotEqual(wrapped, dk)
        XCTAssertEqual(DbCrypto.unwrapDbKey(wrapKey: wrapKey, how: .pin, lockId: "lock1", wrapped: wrapped), dk)
    }

    /// The wrong key opens nothing, and neither does the right key under
    /// another lock: the wrapping names the lock it is for.
    func testTheWrongKeyOrTheWrongLockOpensNothing() throws {
        let dk = DbCrypto.newDbKey()
        let stretched = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: salt))
        let wrapKey = try XCTUnwrap(DbCrypto.pinWrapKey(stretched, serverSecret: serverSecret))
        let wrapped = try XCTUnwrap(DbCrypto.wrapDbKey(wrapKey: wrapKey, how: .pin, lockId: "lock1", dk: dk))

        let other = DbCrypto.newDbKey()
        XCTAssertNil(DbCrypto.unwrapDbKey(wrapKey: other, how: .pin, lockId: "lock1", wrapped: wrapped))
        XCTAssertNil(DbCrypto.unwrapDbKey(wrapKey: wrapKey, how: .pin, lockId: "lock2", wrapped: wrapped))
        XCTAssertNil(DbCrypto.unwrapDbKey(wrapKey: wrapKey, how: .bio, lockId: "lock1", wrapped: wrapped))

        // And what is wrapped under the PIN's key does not open under the
        // passkey's.
        let bio = try XCTUnwrap(DbCrypto.bioWrapKey(prf: Data((1...32).map { UInt8($0) })))
        XCTAssertNil(DbCrypto.unwrapDbKey(wrapKey: bio, how: .bio, lockId: "lock1", wrapped: wrapped))
    }

    /// What is wrapped is the database key and nothing else: a blob of another
    /// length is not one.
    func testSomethingThatIsNotTheDatabaseKeyDoesNotOpen() throws {
        let stretched = try XCTUnwrap(DbCrypto.pinStretch(pin: pin, salt: salt))
        let wrapKey = try XCTUnwrap(DbCrypto.pinWrapKey(stretched, serverSecret: serverSecret))
        let wrapped = try XCTUnwrap(DbCrypto.wrapDbKey(wrapKey: wrapKey, how: .pin, lockId: "lock1",
                                                      dk: Data(repeating: 3, count: 16)))
        XCTAssertNil(DbCrypto.unwrapDbKey(wrapKey: wrapKey, how: .pin, lockId: "lock1", wrapped: wrapped))
    }

    // ---------- the sealing ----------

    /// The associated data names the store and the row's key there, so a
    /// sealed row cannot be moved to another place.
    func testTheAssociatedDataNamesTheStoreAndTheRow() {
        XCTAssertEqual(String(decoding: DbCrypto.rowAD(store: .messages, key: "peerA|m1"), as: UTF8.self),
                       "cha7-db|messages|8|peerA|m1")
        XCTAssertEqual(String(decoding: DbCrypto.rowAD(store: .kv, key: "identity"), as: UTF8.self),
                       "cha7-db|kv|8|identity")
        XCTAssertEqual(String(decoding: DbCrypto.rowAD(store: .contacts, key: "peerA"), as: UTF8.self),
                       "cha7-db|contacts|5|peerA")
        XCTAssertEqual(String(decoding: DbCrypto.rowAD(store: .media, key: "blob1"), as: UTF8.self),
                       "cha7-db|media|5|blob1")
    }

    /// Sealed and opened again, with the right key and the right place.
    func testWhatIsSealedComesBack() throws {
        let dk = DbCrypto.newDbKey()
        let ad = DbCrypto.rowAD(store: .kv, key: "identity")
        let sealed = try XCTUnwrap(DbCrypto.seal(key: dk, ad: ad, plaintext: Data("hola".utf8)))
        XCTAssertNotEqual(sealed, Data("hola".utf8))
        XCTAssertEqual(DbCrypto.open(key: dk, ad: ad, sealed: sealed), Data("hola".utf8))
    }

    /// The wrong key opens nothing, and neither does the right key in the
    /// wrong place.
    func testTheWrongKeyOrTheWrongPlaceOpensNothing() throws {
        let dk = DbCrypto.newDbKey()
        let ad = DbCrypto.rowAD(store: .kv, key: "identity")
        let sealed = try XCTUnwrap(DbCrypto.seal(key: dk, ad: ad, plaintext: Data("hola".utf8)))
        XCTAssertNil(DbCrypto.open(key: DbCrypto.newDbKey(), ad: ad, sealed: sealed))
        XCTAssertNil(DbCrypto.open(key: dk, ad: DbCrypto.rowAD(store: .kv, key: "other"), sealed: sealed))
        // And too little to be a sealed thing at all.
        XCTAssertNil(DbCrypto.open(key: dk, ad: ad, sealed: Data([1, 2, 3])))
    }

    // ---------- a sealed row ----------

    /// A message is sealed with its plain fields left in the clear: what the
    /// database orders and pages by stays where a query can see it.
    func testASealedMessageStillShowsWhatTheDatabaseNeeds() throws {
        let dk = DbCrypto.newDbKey()
        let message = JSONValue.object([
            ("peer", .string("peerA")), ("id", .string("m1")), ("ts", .number(10)),
            ("out", .bool(false)), ("status", .string("received")),
            ("text", .string("hola")), ("kind", .string("text")),
        ])
        let sealed = try XCTUnwrap(DbCrypto.sealMessage(dk: dk, message: message))

        XCTAssertEqual(sealed["peer"]?.stringValue, "peerA")
        XCTAssertEqual(sealed["id"]?.stringValue, "m1")
        XCTAssertEqual(sealed["ts"]?.numberValue, 10)
        XCTAssertEqual(sealed["out"]?.boolValue, false)
        XCTAssertEqual(sealed["status"]?.stringValue, "received")
        // The text is not in the sealed row: it is in the blob.
        XCTAssertNil(sealed["text"])
        XCTAssertNotNil(sealed["x"])

        let opened = try XCTUnwrap(DbCrypto.openMessage(dk: dk, sealed: sealed))
        XCTAssertEqual(opened["text"]?.stringValue, "hola")
        XCTAssertEqual(opened["kind"]?.stringValue, "text")
        XCTAssertEqual(opened["peer"]?.stringValue, "peerA")
        XCTAssertEqual(opened["id"]?.stringValue, "m1")
        XCTAssertEqual(opened["ts"]?.numberValue, 10)
        XCTAssertEqual(opened["out"]?.boolValue, false)
        XCTAssertEqual(opened["status"]?.stringValue, "received")
    }

    /// A sealed message does not open with the wrong key.
    func testASealedMessageDoesNotOpenWithTheWrongKey() throws {
        let dk = DbCrypto.newDbKey()
        let message = JSONValue.object([
            ("peer", .string("peerA")), ("id", .string("m1")), ("ts", .number(10)),
            ("out", .bool(false)), ("status", .string("received")), ("text", .string("hola")),
        ])
        let sealed = try XCTUnwrap(DbCrypto.sealMessage(dk: dk, message: message))
        XCTAssertNil(DbCrypto.openMessage(dk: DbCrypto.newDbKey(), sealed: sealed))
    }

    /// A chat is sealed with its key in the clear: the key is what the row is
    /// found by.
    func testASealedContactKeepsItsKeyAndLosesItsName() throws {
        let dk = DbCrypto.newDbKey()
        let contact = JSONValue.object([
            ("pub", .string("peerA")), ("name", .string("Ann")), ("alias", .string("A")),
            ("unread", .number(2)),
        ])
        let sealed = try XCTUnwrap(DbCrypto.sealContact(dk: dk, contact: contact))
        XCTAssertEqual(sealed["pub"]?.stringValue, "peerA")
        XCTAssertNil(sealed["name"])

        let opened = try XCTUnwrap(DbCrypto.openContact(dk: dk, sealed: sealed))
        XCTAssertEqual(opened["name"]?.stringValue, "Ann")
        XCTAssertEqual(opened["alias"]?.stringValue, "A")
        XCTAssertEqual(opened["unread"]?.numberValue, 2)
        XCTAssertEqual(opened["pub"]?.stringValue, "peerA")
    }

    /// A value of the kv store, sealed: the identity, the chain, the peers'
    /// keys. The bytes inside it come back as they were.
    func testAValueWithBytesInItComesBack() throws {
        let dk = DbCrypto.newDbKey()
        let seed = Data(repeating: 9, count: 32)
        let value = JSONValue.object([
            ("seed", DbCrypto.bytesMarker(seed)),
            ("n", .number(3)),
            ("name", .string("me")),
        ])
        let sealed = try XCTUnwrap(DbCrypto.sealValue(dk: dk, key: "identity", value: value))
        let opened = try XCTUnwrap(DbCrypto.openValue(dk: dk, key: "identity", sealed: sealed))

        XCTAssertEqual(opened["n"]?.numberValue, 3)
        XCTAssertEqual(opened["name"]?.stringValue, "me")
        XCTAssertEqual(DbCrypto.bytes(from: opened["seed"] ?? .null), seed)
        // The bytes are not in the sealed value in the clear.
        XCTAssertNotNil(sealed["$x"])
    }

    /// A value does not open with the wrong key, and not under another key.
    func testAValueDoesNotOpenWithTheWrongKey() throws {
        let dk = DbCrypto.newDbKey()
        let sealed = try XCTUnwrap(DbCrypto.sealValue(dk: dk, key: "identity",
                                                      value: .object([("a", .number(1))])))
        XCTAssertNil(DbCrypto.openValue(dk: DbCrypto.newDbKey(), key: "identity", sealed: sealed))
        XCTAssertNil(DbCrypto.openValue(dk: dk, key: "other", sealed: sealed))
    }

    /// A file: its type and its bytes, sealed together.
    func testAFileIsSealedWithItsType() throws {
        let dk = DbCrypto.newDbKey()
        let bytes = Data((0...255).map { UInt8($0) })
        let sealed = try XCTUnwrap(DbCrypto.sealMedia(dk: dk, id: "blob1", type: "image/jpeg", bytes: bytes))
        let opened = try XCTUnwrap(DbCrypto.openMedia(dk: dk, id: "blob1", sealed: sealed))
        XCTAssertEqual(opened.type, "image/jpeg")
        XCTAssertEqual(opened.bytes, bytes)
        // And it does not open in another place.
        XCTAssertNil(DbCrypto.openMedia(dk: dk, id: "blob2", sealed: sealed))
    }
}

// MARK: - The store with the lock on

/// The store with the lock turned on: what is written is sealed, what is read
/// is opened, and the file holds no plaintext.
final class DbLockStoreTests: XCTestCase {
    private func store() throws -> Store { try Store(path: ":memory:") }

    private func seed(_ store: Store) throws {
        try store.save(Message(peer: "peerA", id: "m1", out: false, ts: 10, status: .received,
                               kind: .text, text: "hola"))
        try store.save(Contact(pub: "peerA", name: "Ann", status: .accepted, added: 1,
                               lastTs: 10, lastText: "hola"))
    }

    /// The rows are sealed and come back the same: the text of a message and
    /// the name of a chat are not in the file while the lock is on, and the
    /// app reads them as they were.
    func testTheRowsAreSealedAndReadTheSame() throws {
        let store = try store()
        try seed(store)
        store.setDbKey(DbCrypto.newDbKey())
        try store.recryptAll(to: .sealed)

        // The file holds no plaintext.
        XCTAssertEqual(try store.db.scalar("SELECT text FROM messages_raw WHERE peer = 'peerA' AND id = 'm1'")?.textValue, "")
        XCTAssertEqual(try store.db.scalar("SELECT name FROM contacts_raw WHERE pub = 'peerA'")?.textValue, "")

        // And the app reads the rows as they were.
        XCTAssertEqual(try store.message(peer: "peerA", id: "m1")?.text, "hola")
        XCTAssertEqual(try store.contact(pub: "peerA")?.name, "Ann")
        XCTAssertEqual(try store.chatList().first?.lastText, "hola")
    }

    /// And back to the clear, with the same rows.
    func testTheRowsComeBackToTheClear() throws {
        let store = try store()
        try seed(store)
        store.setDbKey(DbCrypto.newDbKey())
        try store.recryptAll(to: .sealed)
        try store.recryptAll(to: .plain)

        XCTAssertEqual(try store.db.scalar("SELECT text FROM messages_raw WHERE peer = 'peerA' AND id = 'm1'")?.textValue, "hola")
        XCTAssertEqual(try store.db.scalar("SELECT name FROM contacts_raw WHERE pub = 'peerA'")?.textValue, "Ann")
        XCTAssertEqual(try store.message(peer: "peerA", id: "m1")?.text, "hola")
        XCTAssertEqual(try store.contact(pub: "peerA")?.name, "Ann")
    }

    /// The values of the kv store are sealed too: the identity and the chain
    /// are the crown jewels of this database.
    func testTheValuesAreSealedAndComeBack() async throws {
        let store = try store()
        await store.set("identity", .object([("seed", .string("abc"))]))
        store.setDbKey(DbCrypto.newDbKey())
        try store.recryptAll(to: .sealed)

        let row = try store.db.rows("SELECT v, sealed FROM kv WHERE k = 'identity'")
        XCTAssertEqual(row.first?.first?.textValue, "", "the value is not in the file in the clear")
        XCTAssertNotNil(row.first?.last?.blobValue, "it is in the blob")
        let opened = await store.get("identity")?["seed"]?.stringValue
        XCTAssertEqual(opened, "abc")

        try store.recryptAll(to: .plain)
        XCTAssertEqual(try store.db.scalar("SELECT v FROM kv WHERE k = 'identity'")?.textValue,
                       "{\"seed\":\"abc\"}")
        let openedAgain = await store.get("identity")?["seed"]?.stringValue
        XCTAssertEqual(openedAgain, "abc")
    }

    /// The lock's own record stays in the clear: the app has to read it
    /// while the lock is on.
    func testTheLocksOwnRecordStaysInTheClear() async throws {
        let store = try store()
        await store.set("lock", .object([("id", .string("lock1"))]))
        store.setDbKey(DbCrypto.newDbKey())
        try store.recryptAll(to: .sealed)

        XCTAssertEqual(try store.db.scalar("SELECT v FROM kv WHERE k = 'lock'")?.textValue, "{\"id\":\"lock1\"}")
        let openedLock = await store.get("lock")?["id"]?.stringValue
        XCTAssertEqual(openedLock, "lock1")
    }

    /// What is written while the lock is on is sealed at once: a message that
    /// arrives is not in the file in the clear.
    func testWhatIsWrittenWhileTheLockIsOnIsSealed() throws {
        let store = try store()
        store.setDbKey(DbCrypto.newDbKey())
        try store.save(Message(peer: "peerA", id: "m1", out: false, ts: 10, status: .received,
                               kind: .text, text: "hola"))
        XCTAssertEqual(try store.db.scalar("SELECT text FROM messages_raw WHERE peer = 'peerA' AND id = 'm1'")?.textValue, "")
        XCTAssertEqual(try store.message(peer: "peerA", id: "m1")?.text, "hola")
    }

    /// The wrong key opens nothing: the rows are there, and they are noise.
    func testTheWrongKeyReadsNoise() throws {
        let store = try store()
        try seed(store)
        store.setDbKey(DbCrypto.newDbKey())
        try store.recryptAll(to: .sealed)
        store.setDbKey(DbCrypto.newDbKey())

        XCTAssertNotEqual(try store.message(peer: "peerA", id: "m1")?.text, "hola")
    }
}
