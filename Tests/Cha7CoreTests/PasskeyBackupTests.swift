// The passkey backup's crypto (Cha7Core/PasskeyBackup.swift), checked against
// the web client's own test (scripts/passkey-test.ts) and against fixed
// vectors made with the repo's own code: the bytes below are the ones the
// web made, and this app opens them.

import XCTest
@testable import Cha7Core

final class PasskeyBackupTests: XCTestCase {

    // ---------- the vectors ----------

    /// The passkey's secret: 32 bytes, fixed.
    private let prf = Base64URL.decode("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")!
    /// The account's seed: 32 bytes, fixed.
    private let seed = Base64URL.decode("Hx4dHBsaGRgXFhUUExIREA8ODQwLCgkIBwYFBAMCAQA")!
    /// Another secret, and another account, to try to open what is not
    /// theirs.
    private let otherPrf = Data((0..<32).map { UInt8(255 - $0) })
    /// Where the web keeps the wrap of this secret.
    private let webId = "xR4S__iCW1YYBvZdjAKyJA"
    /// The account key of the seed.
    private let webPub = "cSZR9FC6BbY4mLme9fe6RWMujiUn9_cVzWcexAJMxR4"
    /// A wrap the web made with the secret and the seed above.
    private let webWrap = "ATyoRS7ZxJ4i2IWA7Cl286pNAkN2dSwRasAvh0RNjX01VijuYmLt7nyLla88UniaUkdaWO179xhTov7-TfX_2qAvcPazyZxfGA"
    /// The data blob the web sealed under the seed.
    private let webData = "AbSbi6muNdfNX9zmMhJYjT4loovfdgpIhTxnbwO36uJCjHBFT6H8wwb36qWuB0qpH-wpSPVJvsT1CaoB1K3PkA"
    /// The label the web sealed for that wrap.
    private let webMeta = "0H1bse1zerGzDIKdfsHiOlDFn9p5ba1Wde45lmEeGDvBf-nVDF6l9T-zA6c_YG89N38zqrJd0b1uib9dpS1NtN_3SPhu9am5FJezv4tQkpOc-pR0I4TYJiZdMQetmckvo2LZofOObVsEFS4R0Jyq4KBMgzC0_RmxtQWc2gOWMHzmQzDSreXWtpzHWMbxo2Pq_0EzK39ydLj7GYU5XCZbKV9fz7sB6s__"
    /// The hash of the data's JSON.
    private let webHash = "MrdpmCo6bi3xIFMLBty68ej3XgBM7qkqw-kb16JI1yg"
    /// The JSON the data blob holds.
    private let json = "{\"hello\":\"world\",\"n\":1}"

    /// Why a call was refused (the web's PkError's why).
    private func why(_ body: () throws -> Any) -> String {
        do {
            _ = try body()
            return ""
        } catch let fail as PasskeyBackup.Fail {
            switch fail {
            case .prf: return "prf"
            case .version: return "version"
            case .wrap: return "wrap"
            case .account: return "account"
            case .data: return "data"
            case .big: return "big"
            }
        } catch {
            return "other"
        }
    }

    // ---------- the vectors of the web ----------

    /// The same id, the same account key and the same hash: the maths is the
    /// web's, byte for byte.
    func testTheSameIdAndTheSameAccountKey() throws {
        XCTAssertEqual(try PasskeyBackup.id(prf: prf), webId)
        XCTAssertEqual(try PasskeyBackup.pub(seed: seed), webPub)
        XCTAssertEqual(PasskeyBackup.dataHash(json: json), webHash)
    }

    /// The bytes the web made open here: the wrap gives the seed back, the
    /// data gives the JSON, and the label gives its words.
    func testTheBytesOfTheWebOpenHere() throws {
        let opened = try PasskeyBackup.openWrap(prf: prf, wrap: webWrap)
        XCTAssertEqual(opened.id, webId)
        XCTAssertEqual(opened.seed, seed)
        XCTAssertEqual(opened.pub, webPub)
        XCTAssertEqual(try PasskeyBackup.openData(seed: opened.seed, pub: opened.pub,
                                             data: Base64URL.decode(webData)!), json)
        let meta = PasskeyBackup.openMeta(seed: seed, id: webId, meta: webMeta)
        XCTAssertEqual(meta?.label, "Saved on iPhone")
        XCTAssertEqual(meta?.host, "cha7.pages.dev")
        XCTAssertEqual(meta?.created, 1_796_000_000_000)
    }

    // ---------- the wrap ----------

    /// A wrap is 73 bytes and starts with the version.
    func testTheShapeOfAWrap() throws {
        let made = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        let bytes = Base64URL.decode(made.wrap)!
        XCTAssertEqual(bytes.count, 73)
        XCTAssertEqual(PasskeyBackup.wrapBytes, 73)
        XCTAssertEqual(bytes.first, PasskeyBackup.version)
        XCTAssertEqual(PasskeyBackup.version, 1)
        XCTAssertTrue(PasskeyBackup.isWrap(made.wrap))
        XCTAssertTrue(PasskeyBackup.isId(made.id))
    }

    /// The id comes from the secret alone, and it is 16 bytes of its own.
    func testTheIdComesFromTheSecretAlone() throws {
        let made = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        XCTAssertEqual(made.id, try PasskeyBackup.id(prf: prf))
        XCTAssertNotEqual(made.id, try PasskeyBackup.id(prf: otherPrf))
        XCTAssertEqual(made.id, try PasskeyBackup.makeWrap(prf: prf, seed: seed).id)
        XCTAssertEqual(Base64URL.decode(made.id)!.count, 16)
    }

    /// The round trip, and two wraps of the same seed are not the same bytes
    /// (the nonce is random).
    func testTheWrapRoundTrip() throws {
        let made = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        let opened = try PasskeyBackup.openWrap(prf: prf, wrap: made.wrap)
        XCTAssertEqual(opened.seed, seed)
        XCTAssertEqual(opened.pub, webPub)
        XCTAssertNotEqual(try PasskeyBackup.makeWrap(prf: prf, seed: seed).wrap, made.wrap)
    }

    /// A wrong secret, a changed wrap, a short secret and a seed of the
    /// wrong length: all refused.
    func testWhatIsRefused() throws {
        let made = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: otherPrf, wrap: made.wrap) }, "wrap")

        var bytes = Base64URL.decode(made.wrap)!
        bytes[40] ^= 1
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: prf, wrap: Base64URL.encode(bytes)) }, "wrap")

        XCTAssertEqual(why { try PasskeyBackup.makeWrap(prf: Data(repeating: 1, count: 16), seed: seed) }, "prf")
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: Data(repeating: 1, count: 8), wrap: made.wrap) }, "prf")
        XCTAssertEqual(why { try PasskeyBackup.makeWrap(prf: prf, seed: Data(repeating: 2, count: 31)) }, "wrap")
    }

    /// A format this app does not know is refused as such, and a wrap of
    /// another length is not.
    func testTheVersionAndTheLength() throws {
        let made = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        // The version is looked at before the length, like the web's
        // `openWrap`: a format this app does not know is refused as such.
        var bytes = Base64URL.decode(made.wrap)!
        bytes[0] = 2
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: prf, wrap: Base64URL.encode(bytes)) }, "version")
        let short = Base64URL.decode(made.wrap)!.dropLast()
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: prf, wrap: Base64URL.encode(short)) }, "wrap")
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: prf, wrap: "") }, "wrap")
    }

    /// A wrap made for another passkey does not open with this one's secret.
    func testASwappedId() throws {
        let mine = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        let theirs = try PasskeyBackup.makeWrap(prf: otherPrf, seed: seed)
        XCTAssertNotEqual(mine.id, theirs.id)
        XCTAssertEqual(why { try PasskeyBackup.openWrap(prf: prf, wrap: theirs.wrap) }, "wrap")
    }

    // ---------- the data blob ----------

    /// The data opens again, and two seals of the same data are not the same
    /// bytes.
    func testTheDataRoundTrip() throws {
        let data = try PasskeyBackup.sealData(seed: seed, json: json)
        XCTAssertEqual(data.first, PasskeyBackup.version)
        XCTAssertEqual(try PasskeyBackup.openData(seed: seed, pub: webPub, data: data), json)
        XCTAssertNotEqual(try PasskeyBackup.sealData(seed: seed, json: json), data)
    }

    /// A changed blob, an unknown version and an empty one are refused.
    func testWhatIsRefusedInTheData() throws {
        let data = try PasskeyBackup.sealData(seed: seed, json: json)
        var changed = data
        changed[changed.count - 1] ^= 1
        XCTAssertEqual(why { try PasskeyBackup.openData(seed: seed, pub: webPub, data: changed) }, "data")

        var v9 = data
        v9[0] = 9
        XCTAssertEqual(why { try PasskeyBackup.openData(seed: seed, pub: webPub, data: v9) }, "version")
        XCTAssertEqual(why { try PasskeyBackup.openData(seed: seed, pub: webPub, data: Data()) }, "data")
    }

    /// Another account's data does not open with this seed, and a seed that
    /// is not the account's is refused before anything is opened.
    func testASwappedAccount() throws {
        let data = try PasskeyBackup.sealData(seed: seed, json: json)
        let theirSeed = Data(repeating: 7, count: 32)
        let theirPub = try PasskeyBackup.pub(seed: theirSeed)
        let theirs = try PasskeyBackup.sealData(seed: theirSeed, json: json)
        XCTAssertEqual(why { try PasskeyBackup.openData(seed: seed, pub: webPub, data: theirs) }, "data")
        XCTAssertEqual(why { try PasskeyBackup.openData(seed: theirSeed, pub: webPub, data: data) }, "account")
        XCTAssertEqual(why { try PasskeyBackup.openData(seed: seed, pub: theirPub, data: data) }, "account")
    }

    /// The whole restore, as a blank device does it: the wrap, then the data,
    /// with nothing but the passkey's secret.
    func testTheWholeRestore() throws {
        let made = try PasskeyBackup.makeWrap(prf: prf, seed: seed)
        let data = try PasskeyBackup.sealData(seed: seed, json: json)
        let opened = try PasskeyBackup.openWrap(prf: prf, wrap: made.wrap)
        XCTAssertEqual(try PasskeyBackup.openData(seed: opened.seed, pub: opened.pub, data: data), json)
    }

    /// The hash follows the content.
    func testTheHashOfTheData() {
        XCTAssertEqual(PasskeyBackup.dataHash(json: json), PasskeyBackup.dataHash(json: json))
        XCTAssertNotEqual(PasskeyBackup.dataHash(json: json), PasskeyBackup.dataHash(json: json + " "))
        XCTAssertEqual(PasskeyBackup.dataHash(json: json).count, 43)
    }

    // ---------- the limits ----------

    /// Eight passkeys, 256 KB of data, 400 bytes of label.
    func testTheLimits() throws {
        XCTAssertEqual(PasskeyBackup.maxPerAccount, 8)
        XCTAssertEqual(PasskeyBackup.maxDataBytes, 256 * 1024)
        XCTAssertEqual(PasskeyBackup.maxMetaBytes, 400)

        let room = PasskeyBackup.maxDataBytes - 1 - 24 - 16
        XCTAssertEqual(try PasskeyBackup.sealData(seed: seed, json: String(repeating: "x", count: room)).count,
                      PasskeyBackup.maxDataBytes)
        XCTAssertEqual(why { try PasskeyBackup.sealData(seed: seed, json: String(repeating: "x", count: room + 1)) }, "big")
    }

    // ---------- the label ----------

    /// The label goes round and comes back with its words.
    func testTheLabel() throws {
        let id = try PasskeyBackup.id(prf: prf)
        let cred = Base64URL.encode(Data(repeating: 0xAA, count: 32))
        let meta = try PasskeyBackup.sealMeta(seed: seed, id: id,
                                                  meta: PkMeta(label: "Saved on iPhone",
                                                              host: "cha7.pages.dev",
                                                              cred: cred,
                                                              created: 1_796_000_000_000))
        let opened = PasskeyBackup.openMeta(seed: seed, id: id, meta: meta)
        XCTAssertEqual(opened?.label, "Saved on iPhone")
        XCTAssertEqual(opened?.host, "cha7.pages.dev")
        XCTAssertEqual(opened?.cred, cred)
        XCTAssertEqual(opened?.created, 1_796_000_000_000)
        XCTAssertTrue(PasskeyBackup.isMeta(meta))
        XCTAssertLessThanOrEqual(Base64URL.decode(meta)!.count, PasskeyBackup.maxMetaBytes)
    }

    /// A label does not open for another id, nor for another account, and
    /// junk is no label.
    func testWhatIsNotALabel() throws {
        let id = try PasskeyBackup.id(prf: prf)
        let otherId = try PasskeyBackup.id(prf: otherPrf)
        let meta = try PasskeyBackup.sealMeta(seed: seed, id: id,
                                                  meta: PkMeta(label: "Security key", host: "cha7.pages.dev",
                                                              cred: "", created: 5))
        XCTAssertNil(PasskeyBackup.openMeta(seed: seed, id: otherId, meta: meta))
        XCTAssertNil(PasskeyBackup.openMeta(seed: Data(repeating: 3, count: 32), id: id, meta: meta))
        XCTAssertNil(PasskeyBackup.openMeta(seed: seed, id: id, meta: "AAAA"))
        XCTAssertNil(PasskeyBackup.openMeta(seed: seed, id: id, meta: "***"))
    }

    /// A credential id too long for the label is left out; the label and the
    /// address are cut to size.
    func testALongLabel() throws {
        let id = try PasskeyBackup.id(prf: prf)
        let long = try PasskeyBackup.sealMeta(seed: seed, id: id,
                                                   meta: PkMeta(label: String(repeating: "L", count: 200),
                                                               host: String(repeating: "h", count: 300),
                                                               cred: Base64URL.encode(Data(repeating: 9, count: 600)),
                                                               created: 5))
        let opened = PasskeyBackup.openMeta(seed: seed, id: id, meta: long)
        XCTAssertLessThanOrEqual(Base64URL.decode(long)!.count, PasskeyBackup.maxMetaBytes)
        XCTAssertEqual(opened?.cred, "")
        XCTAssertEqual(opened?.label.count, 40)
        XCTAssertEqual(opened?.host.count, 100)
        XCTAssertTrue(PasskeyBackup.isMeta(long))

        let mid = try PasskeyBackup.sealMeta(seed: seed, id: id,
                                                  meta: PkMeta(label: "Security key", host: "cha7.pages.dev",
                                                              cred: Base64URL.encode(Data(repeating: 9, count: 128)),
                                                              created: 5))
        XCTAssertGreaterThan(PasskeyBackup.openMeta(seed: seed, id: id, meta: mid)?.cred.count ?? 0, 100)
    }
}
