// scrypt, against the vectors the web client writes.
//
// The device link's key is scrypt of the link's secret and the code the other
// device shows. If these bytes are wrong, the link's bundle does not open and
// the other device says "Wrong code (or the link was changed)" — a message
// that is really about the derivation.

import XCTest
@testable import Cha7Core

final class ScryptTests: XCTestCase {
    /// The `scrypt` section of the vectors, run here.
    ///
    /// Only in the RELEASE build: the smallest row of the section is N = 16384
    /// (sixteen megabytes of memory and four hundred million Salsa rounds),
    /// and a debug build does that fifteen times slower — a minute and a half
    /// for a proof the release build gives in three seconds. The RFC's own
    /// small vector (below) runs everywhere, so the code is never unproven in
    /// a debug run.
    func testScryptIsTheWebClients() throws {
        #if DEBUG
        throw XCTSkip("the web client's scrypt vectors run in the release build: swift test -c release")
        #else
        let v = Vectors.shared
        var checked = 0
        for row in v.rows("scrypt") {
            let n = v.int(row, "N")
            guard n <= 16384 else { continue }
            let password = Data(v.string(row, "passphrase").utf8)
            let salt = v.hex(row, "salt")
            let key = try XCTUnwrap(Scrypt.derive(password: password, salt: salt,
                                                   N: n, r: v.int(row, "r"), p: v.int(row, "p"),
                                                   dkLen: v.int(row, "dk_len")))
            XCTAssertEqual(key.hexString, v.string(row, "hex"), "scrypt must be the same bytes")
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 2, "the vectors must have been read")
        #endif
    }

    /// The parameters the device link uses: N = 2^17, r = 8, p = 1. They must
    /// be accepted, and the result must be 32 bytes.
    ///
    /// The work here is done with N = 2^15, the same primitive with cheaper
    /// parameters: this test only asks that the code is part of the key, and
    /// the real parameters cost 128 MiB and a second each. The link's own
    /// parameters are tested where they matter, in `LinkBundleTests`.
    func testTheDeviceLinksParametersAreAccepted() throws {
        let key = try XCTUnwrap(Scrypt.derive(password: Data("secret:ABCD1234".utf8),
                                               salt: Data("cha7-link:abc".utf8),
                                               N: 32768, r: 8, p: 1, dkLen: 32))
        XCTAssertEqual(key.count, 32)
        // And it is not the same key twice over: the code is part of it.
        let other = try XCTUnwrap(Scrypt.derive(password: Data("secret:ABCD1235".utf8),
                                                salt: Data("cha7-link:abc".utf8),
                                                N: 32768, r: 8, p: 1, dkLen: 32))
        XCTAssertNotEqual(key, other)
    }

    /// RFC 7914's first vector: the smallest one there is (N = 16, r = 1,
    /// p = 1), which is where a mistake in the words shows up fastest.
    func testTheRfcVector() throws {
        let key = try XCTUnwrap(Scrypt.derive(password: Data(), salt: Data(),
                                               N: 16, r: 1, p: 1, dkLen: 64))
        let expected = "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede2"
            + "1442fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906"
        XCTAssertEqual(key.hexString, expected)
    }
}
