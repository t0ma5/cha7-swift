// The contracts the devices screen leans on:
//
//   - the list of the account's devices comes with the hello frame (the
//     first frame of every connection), and this is where the screen gets it;
//   - the statement that forgets a device is signed over the account, the
//     device and the time, in the canonical encoding;
//   - the device link is signed over the drop's own fields, and its code
//     is spelled the way the web reads it.
//
// The bytes are written out by hand here, so the test does not lean on the
// code it checks.

import XCTest
@testable import Cha7Core

final class DevicesTests: XCTestCase {
    // ---------- the list of the devices ----------

    /// The list comes with the hello frame: the first frame of every
    /// connection. This is where the screen gets it.
    func testTheHelloCarriesTheDevices() throws {
        let json = """
        {"t":"hello","device":"IErMWGR4rGkVT7Nc3mTxYw",
         "devices":[{"id":"IErMWGR4rGkVT7Nc3mTxYw","added":1700000000000,"seen":1700000001000,"push":true},
                    {"id":"AAAAAAAAAAAAAAAAAAAAAA","added":1700000002000,"seen":1700000003000,"push":false}],
         "vapid":""}
        """
        let frame = try XCTUnwrap(ServerFrame.parse(json))
        guard case .hello(let hello) = frame else { return XCTFail("a hello is a hello") }
        XCTAssertEqual(hello.device, "IErMWGR4rGkVT7Nc3mTxYw")
        XCTAssertEqual(hello.devices.count, 2)
        XCTAssertEqual(hello.devices[0].id, "IErMWGR4rGkVT7Nc3mTxYw")
        XCTAssertEqual(hello.devices[0].added, 1_700_000_000_000)
        XCTAssertEqual(hello.devices[0].seen, 1_700_000_001_000)
        XCTAssertTrue(hello.devices[0].push)
        XCTAssertEqual(hello.devices[1].id, "AAAAAAAAAAAAAAAAAAAAAA")
        XCTAssertFalse(hello.devices[1].push)
    }

    /// A hello without a device list is no hello: the screen would show
    /// nothing and could not tell a wrong answer from no answer.
    func testAHelloWithoutDevicesIsRefused() {
        let json = "{\"t\":\"hello\",\"device\":\"IErMWGR4rGkVT7Nc3mTxYw\",\"vapid\":\"\"}"
        XCTAssertNil(ServerFrame.parse(json))
    }

    // ---------- the statement that forgets a device ----------

    /// The proof is signed over the account, the device and the time, in the
    /// canonical encoding (the web's `unlinkSigningBytes`).
    func testTheForgetStatementIsTheCanonicalBytes() {
        let inbox = "IErMWGR4rGkVT7Nc3mTxYw"
        let device = "AAAAAAAAAAAAAAAAAAAAAA"
        let ts: Int64 = 1_700_000_000_000
        XCTAssertEqual(Unlink.signingBytes(inbox: inbox, device: device, ts: ts),
                       canonical("cha7-unlink-v1", [inbox, device, String(ts)]))
    }

    /// The statement is only about its own device: a proof that names
    /// another one says nothing (the web's `unlinkProofOk`).
    func testAProofOnlyProvesItsOwnDevice() {
        let inbox = "IErMWGR4rGkVT7Nc3mTxYw"
        let device = "AAAAAAAAAAAAAAAAAAAAAA"
        let ts: Int64 = 1_700_000_000_000
        let proof = JSONValue.object([
            ("id", .string(device)),
            ("ts", .number(Double(ts))),
            ("sig", .string(String(repeating: "A", count: 86))),
        ])
        let always = { (_: String, _: String, _: Data) in true }
        XCTAssertTrue(Unlink.proofOk(proof, inbox: inbox, device: device, now: ts, verify: always))
        XCTAssertFalse(Unlink.proofOk(proof, inbox: inbox, device: "BBBBBBBBBBBBBBBBBBBBBB", now: ts, verify: always))
        // A statement stamped in the future is refused (the clock may be off
        // a little, not a lot).
        XCTAssertFalse(Unlink.proofOk(proof, inbox: inbox, device: device, now: ts - 10_000_000, verify: always))
    }

    // ---------- the link ----------

    /// The link's own signatures: the associated data of the bundle (the
    /// link's id) and the drop's part (the id, the part, the total, the
    /// time and the hash of the bytes).
    func testTheLinkSignaturesAreTheCanonicalBytes() {
        let id = "IErMWGR4rGkVT7Nc3mTxYw"
        XCTAssertEqual(Signing.linkAD(code: id), canonical("cha7-link-v1", [id]))
        XCTAssertEqual(Signing.linkPutBytes(code: id, part: 2, total: 5, ts: 1_700_000_000_000, bodyHash: "abc"),
                       canonical("cha7-linkput-v1", ["IErMWGR4rGkVT7Nc3mTxYw", "2", "5", "1700000000000", "abc"]))
    }

    /// The code of a link: eight characters, spelled the way the web reads
    /// it (a zero is a zero, I and L are ones, U is a V, and nothing else
    /// survives).
    func testTheCodeIsSpelledTheWebsWay() {
        XCTAssertEqual(DeviceLink.normalizeCode("k3m7qx2p"), "K3M7QX2P")
        XCTAssertEqual(DeviceLink.normalizeCode("K3M7QX2P"), "K3M7QX2P")
        XCTAssertEqual(DeviceLink.normalizeCode("OILU-1234"), "011V1234")
        XCTAssertEqual(DeviceLink.normalizeCode("k3m7 qx2p!"), "K3M7QX2P")
    }

    /// The link of another device is a fragment of a URL: an id, a dot and
    /// the secret. This is the shape the screen shows as a QR.
    func testTheDeviceLinkIsAFragment() {
        let id = "IErMWGR4rGkVT7Nc3mTxYw"
        let secret = "kAkREox0nhuIqxXaHJsP-fXlhpaqouv8QGRY8pCJWeI"
        let link = "https://cha7.pages.dev/#link=" + id + "." + secret
        guard case .link(let gotId, let gotSecret)? = ContactLink.parse(link) else {
            return XCTFail("a device link is a device link")
        }
        XCTAssertEqual(gotId, id)
        XCTAssertEqual(gotSecret, secret)
    }

    // ---------- the canonical encoding, written out ----------

    /// The canonical encoding of shared/src/protocol.ts: each part is a
    /// four-byte big-endian length and then its UTF-8 bytes, the context
    /// first.
    private func canonical(_ context: String, _ fields: [String]) -> Data {
        var out = Data()
        for part in [context] + fields {
            let utf = Data(part.utf8)
            var len = UInt32(utf.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(utf)
        }
        return out
    }
}
