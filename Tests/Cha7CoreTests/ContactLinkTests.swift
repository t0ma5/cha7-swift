// The link that carries a contact.
//
// It is how two people find each other, and the format is the web client's to
// the letter: the same link pasted in the browser and in this app has to name
// the same inbox. The vectors come from the web client itself (`npm run
// vectors`), so a change of either side shows up here.

import XCTest
@testable import Cha7Core

final class ContactLinkTests: XCTestCase {
    let v = Vectors.shared

    /// The link this app writes is the link the web client writes.
    func testTheFragmentIsTheWebClients() {
        let section = v.dict("contact_links")
        let pub = v.string(["pub": section["pub"] as! String], "pub")
        XCTAssertEqual(ContactLink.contactFragment(pub: pub, name: "Ana Gómez"),
                       v.string(["fragment": section["fragment"] as! String], "fragment"))
        XCTAssertEqual(ContactLink.inviteFragment(token: "abcdefghijklmnop", pub: pub, name: "Ana Gómez"),
                       v.string(["invite": section["invite"] as! String], "invite"))
    }

    /// Every link the web client reads is read the same way here.
    func testTheLinksAreReadTheSameWay() {
        let section = v.dict("contact_links")
        let rows = (section["cases"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 15, "the link vectors have to cover the refusals too")
        for row in rows {
            let input = v.string(row, "input")
            let expected = row["out"]
            let got = ContactLink.parse(input)
            guard let expected, expected is [String: Any] else {
                XCTAssertNil(got, "the web client refuses \(input.debugDescription)")
                continue
            }
            let want = expected as! [String: Any]
            switch want["kind"] as? String {
            case "contact":
                guard case .contact(let pub, let name)? = got else {
                    return XCTFail("the web client reads a contact out of \(input.debugDescription)")
                }
                XCTAssertEqual(pub, want["pub"] as? String, input.debugDescription)
                XCTAssertEqual(name, want["name"] as? String, input.debugDescription)
            case "invite":
                guard case .invite(let token, let pub, let name)? = got else {
                    return XCTFail("the web client reads an invitation out of \(input.debugDescription)")
                }
                XCTAssertEqual(token, want["token"] as? String, input.debugDescription)
                XCTAssertEqual(pub, want["inviter_pub"] as? String, input.debugDescription)
                XCTAssertEqual(name, want["inviter_name"] as? String, input.debugDescription)
            case "link":
                guard case .link(let id, let key)? = got else {
                    return XCTFail("the web client reads a device link out of \(input.debugDescription)")
                }
                XCTAssertEqual(id, want["id"] as? String, input.debugDescription)
                XCTAssertEqual(key, want["key"] as? String, input.debugDescription)
            case "bootstrap":
                guard case .bootstrap(let secret)? = got else {
                    return XCTFail("the web client reads a bootstrap secret out of \(input.debugDescription)")
                }
                XCTAssertEqual(secret, want["secret"] as? String, input.debugDescription)
            default:
                XCTFail("a kind this test does not know: \(want["kind"] as? String ?? "?")")
            }
        }
    }

    /// A name is untrusted: it is cleaned, not refused.
    func testANameIsCleanedNotRefused() {
        let section = v.dict("contact_links")
        let pub = section["pub"] as? String ?? ""
        let withBell = "c=\(pub).\(Base64URL.encode(Data("A\u{07}n".utf8)))"
        guard case .contact(_, let name)? = ContactLink.parse(withBell) else {
            return XCTFail("the name of a contact is not refused")
        }
        XCTAssertEqual(name, "An", "the control character is taken out, and the name is kept")
    }
}
