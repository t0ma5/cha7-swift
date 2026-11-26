// The device link: another device of the same account.
//
// The fixture is a REAL bundle: the web client's own code made it (the same
// scrypt, the same XChaCha20-Poly1305, the same gzip, the same JSON), and this
// side opens it with the same id, the same secret and the same code. If any
// of those four is off by a byte, the bundle does not open and the other
// device says "Wrong code (or the link was changed)" — a message that is
// really about the derivation.

import XCTest
@testable import Cha7Core

final class LinkBundleTests: XCTestCase {
    /// The link the web client made: the id, the secret, and the code that was
    /// shown next to it.
    private let id = "IErMWGR4rGkVT7Nc3mTxYw"
    private let secret = "kAkREox0nhuIqxXaHJsP-fXlhpaqouv8QGRY8pCJWeI"
    private let code = "K3M7QX2P"
    private let download = "lzMT2T-aXp95q5TNPpMHwDilr2Buhslzx8x_NctVPgL_CK_JEikXUPzJcGjt6zZ0wOkt_9y80GiYARkau9hY13sdHwCzZGiT-8HoNRHHhcjPsi2pNA0p6s6dVQ38c5pu_G20NAcTCtPAi-XA0ubyruyPU_qdsYh6N0rXcew5zK9ZnZOALH2EAs2DHw5ygmuykuhz3SyNwSUyleOWS42scMT6t9jkVlTLeMp51Rs3QC4BpR4FsJ96PiC5AYmiZRRnSHSY6OM0DoZmHb3N8YuDnQtIjsxGaIBgdXpu7_nqUgg4r-eM-lbeCEtGX5R6tqPY_HheMw1BZ088LKruEE4afol6xk_zVFATqrHtGMSYaS1POvlPHTVbMpR9DQrxbpzTELJOHPp6cIDVZH6OfylAkY-VTd1oqiI0tmIEr8c0FIBtUm6Dw5q_WsULhYn6BtC54GjiYkgTXDKsuVGRDp8dlC3l1S6EZJP1rtbwKhv2ANAP"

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
        XCTAssertEqual(Base64URL.encode(key), "0zuxLvGn6p2t-FRVrY70PiVaY_3-cutvFZl-n1nDShE")
    }
}
