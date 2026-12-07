// The link cleaning: the trackers and the AMP wrappers that come off a link
// before it is sent.
//
// The vectors come from the web client (`npm run vectors` writes them into
// `macos/Vectors/vectors.json`), because the cleaning is part of what leaves
// the device: the web client cleans the text of a message BEFORE it seals it,
// so a native client that sends the text as typed sends a different link.

import XCTest
@testable import Cha7Core

final class LinkCleanTests: XCTestCase {
    let v = Vectors.shared

    /// `cleanUrl`: one link without trackers and AMP, or null when nothing
    /// changes (the link is then left exactly as typed).
    func testCleanUrl() {
        let rows = (v.dict("clean_links")["urls"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 15, "the cleaning vectors have to cover the sites")
        for row in rows {
            let href = v.string(row, "href")
            let expected = v.optionalString(row, "clean")
            XCTAssertEqual(LinkClean.cleanUrl(href), expected, href)
        }
    }

    /// `cleanLinks`: the text with every link cleaned, and the text around the
    /// links untouched.
    func testCleanLinks() {
        let rows = (v.dict("clean_links")["texts"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 3)
        for row in rows {
            let text = v.string(row, "text")
            XCTAssertEqual(LinkClean.cleanLinks(text), v.string(row, "out"), text.debugDescription)
        }
    }

    /// A link typed without https:// stays without it.
    func testBareLinkStaysBare() {
        XCTAssertEqual(LinkClean.cleanLinks("example.com/page?fbclid=IwAR0"), "example.com/page")
        XCTAssertEqual(LinkClean.cleanLinks("see example.com/page?fbclid=x now"), "see example.com/page now")
    }

    /// The text with no links at all is returned as it is.
    func testTextWithoutLinks() {
        XCTAssertEqual(LinkClean.cleanLinks("no links here, ok."), "no links here, ok.")
        XCTAssertEqual(LinkClean.cleanLinks(""), "")
    }

    /// A site with a domain per country is that site: the name, then one
    /// ending of the kinds countries use (`de`, `com`, `co.uk`, `com.br`)
    /// and nothing after it.
    func testCountrySiteHosts() {
        for host in ["google.de", "www.google.de", "google.com.br", "google.com", "www.google.com"] {
            XCTAssertTrue(LinkClean.isGoogleHost(host), host)
        }
        for host in ["amazon.co.uk", "amazon.es", "amazon.de", "www.amazon.com.mx", "amazon.com"] {
            XCTAssertTrue(LinkClean.isAmazonHost(host), host)
        }
    }

    /// A look-alike that has the site's name in front of someone else's
    /// domain is not the site: `google.scam.com` is not Google, and
    /// `amazon.com.scam.net` is not Amazon.
    func testLookAlikeHostsAreNotTheSite() {
        for host in ["google.scam.com", "www.google.scam.com", "notgoogle.de", "google.evil", "google.com.scam.net"] {
            XCTAssertFalse(LinkClean.isGoogleHost(host), host)
        }
        for host in ["amazon.com.scam.net", "notamazon.com", "amazon.evil", "amazon.de.scam.net"] {
            XCTAssertFalse(LinkClean.isAmazonHost(host), host)
        }
    }

    /// Google's AMP wrapper is unwrapped on Google's real domains only.
    func testGoogleAmpOnlyOnRealDomains() {
        XCTAssertEqual(LinkClean.cleanUrl("https://www.google.de/amp/s/www.bbc.com/news/x"), "https://www.bbc.com/news/x")
        XCTAssertEqual(LinkClean.cleanUrl("https://www.google.co.uk/amp/s/www.bbc.com/news/x"), "https://www.bbc.com/news/x")
        XCTAssertEqual(LinkClean.cleanUrl("https://www.google.com.br/amp/s/www.bbc.com/news/x"), "https://www.bbc.com/news/x")
        XCTAssertNil(LinkClean.cleanUrl("https://google.scam.com/amp/s/www.bbc.com/news/x"))
        XCTAssertNil(LinkClean.cleanUrl("https://google.com.scam.net/amp/s/www.bbc.com/news/x"))
    }

    /// Amazon's own tracking parameters go only on Amazon's real domains.
    func testAmazonTrackersOnlyOnRealDomains() {
        XCTAssertEqual(LinkClean.cleanUrl("https://amazon.es/dp/B0?tag=x-21&ref_=abc&pf_rd_p=z"), "https://amazon.es/dp/B0")
        XCTAssertEqual(LinkClean.cleanUrl("https://www.amazon.co.uk/dp/B0?tag=x-21"), "https://www.amazon.co.uk/dp/B0")
        XCTAssertEqual(LinkClean.cleanUrl("https://www.amazon.com.mx/dp/B0?ref_=abc"), "https://www.amazon.com.mx/dp/B0")
        // Not Amazon: the query is the page's, so it stays.
        XCTAssertNil(LinkClean.cleanUrl("https://amazon.com.scam.net/dp/B0?tag=x-21"))
        XCTAssertNil(LinkClean.cleanUrl("https://notamazon.com/dp/B0?tag=x-21"))
    }

    /// A clean link is left exactly as typed.
    func testCleanLinkUntouched() {
        XCTAssertNil(LinkClean.cleanUrl("https://example.com/"))
        XCTAssertNil(LinkClean.cleanUrl("https://github.com/a/b/tree/main?ref=main"))
        XCTAssertNil(LinkClean.cleanUrl("not a url"))
        XCTAssertNil(LinkClean.cleanUrl("javascript:alert(1)"))
    }
}
