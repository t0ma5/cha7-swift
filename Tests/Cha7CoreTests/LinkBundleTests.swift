// The device link: another device of the same account.
//
// The fixture is a REAL bundle: the web client's own code made it (the same
// scrypt, the same XChaCha20-Poly1305, the same gzip, the same JSON), and this
// side opens it with the same id, the same secret and the same code. If any
// of those four is off by a byte, the bundle does not open and the other
// device says "Wrong code (or the link was changed)" — a message that is
// really about the derivation.
//
// The web client raised the link's scrypt to N = 2^17 (its commit a56a896),
// and this fixture is made with those parameters. It was regenerated with
// `macos/scripts/regen-link-fixture.py`, which opens the old bundle (N =
// 2^15), takes its text and writes it back with the current ones. That script
// uses hashlib's scrypt and pycryptodome's cipher: implementations of its
// own, not the app's, so the fixture is a second opinion.

import XCTest
@testable import Cha7Core

final class LinkBundleTests: XCTestCase {
    /// The link the web client made: the id, the secret, and the code that was
    /// shown next to it.
    private let id = "IErMWGR4rGkVT7Nc3mTxYw"
    private let secret = "kAkREox0nhuIqxXaHJsP-fXlhpaqouv8QGRY8pCJWeI"
    private let code = "K3M7QX2P"
    private let download = "f8JLo85gwKZ_89VQOiQPEWZMZdGZZH500fN8dqnnXC9Z2MBWnNCDe0U_oQQ3q0WerOV7PQtKtCEu7N_h54x2KyYvRO4dUDa0HBJ3g_GiuRSANQO-Te1arnb6-VBcntaLtE3uuLviZjyX_E1OlN4zZWrHvykTPWOEReTaBq4hHQ4Zm8vNyCZu3-LxK1Q1diIaChUmiUTWlNRDGHPbKOPiQYDWuZ-rd2uIel7fYWGgJMFaxsdMZt2C_rsXk5XTLrGGCErRuNjxKgwJSkSARwOqeuGWPjOKunufGhEVSv1bswhIhX4GpTYJaQGWHjQ-brrrFcvfmvVpn4kpysih862PzoyldggDz4HdBb1RXUdjfPXxITWVSvR4EMAol0WPyfKp8flEBCgoLer8CmNBbL5Tr9R1iA689ocEVOO4CdaYOBLJ_kC2YJwruweoPM-UejGx_xxFXRAViNvijVsBHNafJ1NFqbLuYoft21ZXdwPfR5_Q"

    /// The bundle opens: the seed, the name, the chain.
    func testTheBundleOpens() throws {
        let bytes = try XCTUnwrap(Base64URL.decode(download))
        let bundle = try XCTUnwrap(DeviceLink.open(id: id, secret: secret, code: code, download: bytes))
        XCTAssertEqual(Base64URL.encode(bundle.seed), "Ev-VkLuRg8JHbTIOuD145sTc18Tys4Mu7MVqdeIE79M")
        XCTAssertEqual(bundle.name, "Sam Ruiz")
        XCTAssertEqual(bundle.chain.epoch, 20000)
        XCTAssertEqual(Base64URL.encode(bundle.chain.chainKey), "wEgiJ2TkjePKzVg8lUytOmn1ANBAsPLv2oqVzw7y0-E")
        XCTAssertEqual(bundle.contacts.count, 1, "the chat list comes along")
    }

    /// The wrong code does not open it: that is the whole point of the code.
    func testTheWrongCodeDoesNotOpenIt() throws {
        let bytes = try XCTUnwrap(Base64URL.decode(download))
        XCTAssertNil(DeviceLink.open(id: id, secret: secret, code: "K3M7QX2Q", download: bytes),
                     "a code that is one character off opens nothing")
        XCTAssertNil(DeviceLink.open(id: id, secret: secret, code: "K3M7QX2", download: bytes),
                     "half a code opens nothing")
    }

    /// The code is read the way the shared reads it: Crockford base32, so an
    /// O is a zero, an I or an L is a one, and a U is a V.
    func testTheCodeIsNormalized() {
        XCTAssertEqual(DeviceLink.normalizeCode("k3m7qx2p"), "K3M7QX2P")
        XCTAssertEqual(DeviceLink.normalizeCode("K3M7-QX 2P"), "K3M7QX2P")
        XCTAssertEqual(DeviceLink.normalizeCode("OILU"), "011V")
    }

    /// The gzip is the system's: the bytes come back exactly as they went in.
    ///
    /// The fixture is what `gzip` writes on the command line — the same
    /// wrapper the browser's CompressionStream writes.
    func testTheGzipIsTheSystems() throws {
        let gzipped = try XCTUnwrap(Data(base64Encoded: "H4sIAGaiB2sAA0vOSDS3UkjNUUgqzUvJSVVISVUozVNIzctJTAZzUjKLC/KLM0syy/IBicEm8SsAAAA="))
        let plain = try XCTUnwrap(Gzip.inflate(gzipped))
        XCTAssertEqual(String(decoding: plain, as: UTF8.self),
                       "cha7: el bundle de un enlace de dispositivo")
        // And what is not gzip is not unzipped.
        XCTAssertNil(Gzip.inflate(Data("not gzip at all".utf8)))
    }

    /// The key the bundle is opened with: the same bytes the web client's
    /// scrypt gives.
    func testTheKeyIsTheWebClients() throws {
        let key = try XCTUnwrap(DeviceLink.key(id: id, secret: secret, code: code))
        XCTAssertEqual(Base64URL.encode(key), "3kD9PHlqgIx_EG_Yofq1RJybtauPspsnZdVep0Cj1rs")
    }
}
