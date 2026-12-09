// The link as it is drawn: the short address, the long one cut in the middle,
// and the label of a well-known site.
//
// The port of the checks of `scripts/text-test.ts` (the web client own test
// for `web/src/lib/text.ts`): every case the web client proves has to be
// proved here too, or the native client draws a link differently.

import XCTest
@testable import Cha7Core

final class TextLinksTests: XCTestCase {
    // MARK: - The short address

    /// `shortLink`: the address as a browser address bar shows it.
    func testShortLink() {
        XCTAssertEqual(TextLinks.shortLink("https://www.tiktok.com/@x/video/1"), "tiktok.com/@x/video/1")
        XCTAssertEqual(TextLinks.shortLink("http://www.example.com/a?b=1#c"), "example.com/a?b=1#c")
        XCTAssertEqual(TextLinks.shortLink("https://x.com/a/status/1"), "x.com/a/status/1")
        XCTAssertEqual(TextLinks.shortLink("https://www.example.com/"), "example.com")
        XCTAssertEqual(TextLinks.shortLink("https://example.com/a/"), "example.com/a/")
        XCTAssertEqual(TextLinks.shortLink("cha7.pages.dev/x"), "cha7.pages.dev/x")
        XCTAssertEqual(TextLinks.shortLink("https://www.localhost:8788/"), "www.localhost:8788")
        XCTAssertEqual(TextLinks.shortLink("https://wwwfoo.com/"), "wwwfoo.com")
        XCTAssertEqual(TextLinks.shortLink("HTTPS://WWW.Example.com/A"), "Example.com/A")
    }

    /// The "www." stays when nothing with a dot would be left after it.
    func testShortLinkKeepsWwwWithoutADot() {
        XCTAssertEqual(TextLinks.shortLink("https://www.localhost/"), "www.localhost")
        XCTAssertEqual(TextLinks.shortLink("https://www.example"), "www.example")
    }

    /// The text can come with spaces and line breaks around it: what is drawn
    /// is measured without them.
    func testShortLinkIgnoresTheSpacesAround() {
        XCTAssertEqual(TextLinks.shortLink("  https://x.com/a  "), "x.com/a")
        XCTAssertEqual(TextLinks.shortLink("\nhttps://x.com/a\n"), "x.com/a")
    }

    // MARK: - The long address, cut in the middle

    /// `cutLink`: a long link is cut in the middle, the host whole.
    func testCutLink() {
        XCTAssertEqual(TextLinks.linkMax, 48)
        XCTAssertEqual(TextLinks.cutLink("example.com/very/long/path/to/article-name", max: 40),
                       "example.com/very/…/article-name")
        XCTAssertEqual(TextLinks.cutLink("example.com/news/2026/12/06/world/europe/some-article-name"),
                       "example.com/news/…/some-article-name")
    }

    /// A link short enough is not cut.
    func testCutLinkKeepsAShortLink() {
        XCTAssertEqual(TextLinks.cutLink("example.com/very/long/path/to/article-name"),
                       "example.com/very/long/path/to/article-name")
        XCTAssertEqual(TextLinks.cutLink("example.com/" + String(repeating: "a/", count: 18)),
                       "example.com/" + String(repeating: "a/", count: 18))
        XCTAssertEqual(TextLinks.cutLink("example.com"), "example.com")
    }

    /// The host is never cut: it says where the link goes.
    func testCutLinkKeepsTheHostWhole() {
        let longHost = "a-very-long-subdomain-name.of-another-long-name.example.com"
        XCTAssertEqual(TextLinks.cutLink(longHost), longHost)
        XCTAssertEqual(TextLinks.cutLink(longHost + "/one/two/three/four"), longHost + "/one/…/four")
        for s in [longHost + "/" + String(repeating: "x", count: 80),
                  longHost + "?q=" + String(repeating: "x", count: 80),
                  longHost + "#" + String(repeating: "x", count: 80)] {
            let cut = TextLinks.cutLink(s)
            XCTAssertTrue(cut.hasPrefix(longHost), cut)
            XCTAssertLessThan(cut.utf16.count, s.utf16.count)
        }
    }

    /// The end of a very long segment, of a long query, of a query right after
    /// the host.
    func testCutLinkKeepsTheEnd() {
        XCTAssertEqual(TextLinks.cutLink("example.com/this-is-one-very-long-segment-without-any-slash-in-it"),
                       "example.com/…-any-slash-in-it")
        XCTAssertEqual(TextLinks.cutLink("example.com/search?q=some+long+query&page=2&sort=newest&lang=en"),
                       "example.com/search?…t=newest&lang=en")
        XCTAssertEqual(TextLinks.cutLink("example.com?token=abcdefghijklmnopqrstuvwxyz0123456789ABCDEF"),
                       "example.com?…0123456789ABCDEF")
        XCTAssertEqual(TextLinks.cutLink("example.com/a-first-segment-that-is-quite-long-indeed/and/more/end"),
                       "example.com/…/end")
        XCTAssertEqual(TextLinks.cutLink("example.com/one/two/three/four/five/six/seven/last-part/"),
                       "example.com/one/…/last-part/")
    }

    /// Nothing to leave out: the link is not cut.
    func testCutLinkWithNothingToLeaveOut() {
        let s = "example.com/first-segment-of-twenty4/last-segment-of-twenty4x"
        XCTAssertEqual(TextLinks.cutLink(s), s)
    }

    /// A cut link is never longer than the link it came from.
    func testCutLinkIsNeverLonger() {
        for s in ["a.io/" + String(repeating: "b", count: 60),
                  "a.io/x/" + String(repeating: "b", count: 60) + "/y",
                  "a.io/?" + String(repeating: "b", count: 60),
                  "a.io/" + String(repeating: "\u{1F600}", count: 30)] {
            XCTAssertLessThan(TextLinks.cutLink(s).utf16.count, s.utf16.count, s)
        }
    }

    /// An emoji in the path is not split in two.
    func testCutLinkDoesNotSplitAnEmoji() {
        let link = "a.io/" + String(repeating: "\u{1F600}", count: 30) + "x"
        let cut = TextLinks.cutLink(link)
        XCTAssertLessThan(cut.utf16.count, link.utf16.count)
        let units = Array(cut.utf16)
        var i = 0
        while i < units.count {
            let unit = units[i]
            if unit >= 0xD800 && unit <= 0xDBFF {
                XCTAssertTrue(i + 1 < units.count && units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF,
                              "a high surrogate without its pair: \(cut.debugDescription)")
                i += 2
            } else {
                XCTAssertFalse(unit >= 0xDC00 && unit <= 0xDFFF,
                               "a low surrogate without its pair: \(cut.debugDescription)")
                i += 1
            }
        }
    }

    // MARK: - The label of a well-known site

    /// `siteLabel`: the label of the sites this knows for sure.
    func testSiteLabel() {
        label("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "YouTube · video")
        label("https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=10", "YouTube · video")
        label("https://youtu.be/dQw4w9WgXcQ", "YouTube · video")
        label("https://youtube.com/shorts/abc123XYZ_-", "YouTube · short")
        label("https://www.youtube.com/live/abc123", "YouTube · live")
        label("https://www.youtube.com/playlist?list=PL123", "YouTube · playlist")
        label("https://www.youtube.com/@veritasium", "YouTube · @veritasium")
        label("https://www.youtube.com/@veritasium/videos", "YouTube · @veritasium")
        label("https://www.youtube.com/watch", nil)
        label("https://www.youtube.com/", nil)
        label("https://www.youtube.com/feed/subscriptions", nil)
        label("https://www.youtube.com/@%D0%B8%D0%BC%D1%8F", nil)
        label("https://x.com/jack/status/20", "X · @jack")
        label("https://twitter.com/jack/status/20/photo/1", "X · @jack")
        label("https://mobile.twitter.com/jack", "X · @jack")
        label("https://x.com/jack", "X · @jack")
    }

    /// The pages of a site are not people.
    func testSiteLabelOfAPageIsNothing() {
        for page in ["home", "search?q=cha7", "explore", "i/flow/login", "settings/account",
                     "Notifications", "hashtag/x", "intent/post?text=hi"] {
            label("https://x.com/\(page)", nil)
        }
        label("https://x.com/jack/followers", nil)
        label("https://x.com/a-b", nil)
        label("https://x.com/this_name_is_far_too_long", nil)
    }

    func testSiteLabelOfTikTok() {
        label("https://www.tiktok.com/@some.user/video/7300000000000000000", "TikTok · @some.user")
        label("https://www.tiktok.com/@some.user", "TikTok · @some.user")
        label("https://vm.tiktok.com/ZMabcdef/", "TikTok")
        label("https://www.tiktok.com/t/ZTabcdef/", "TikTok")
        label("https://www.tiktok.com/explore", nil)
        label("https://www.tiktok.com/@some.user/video/not-a-number", nil)
    }

    func testSiteLabelOfInstagram() {
        label("https://www.instagram.com/reel/Df4cyEaOHzZ/", "Instagram · reel")
        label("https://www.instagram.com/p/Cabc123/", "Instagram · post")
        label("https://www.instagram.com/nasa/", "Instagram · @nasa")
        label("https://www.instagram.com/nasa/reel/Df4cyEaOHzZ/", "Instagram · reel")
        for page in ["explore/", "explore/tags/x/", "accounts/login/", "direct/inbox/", "reels/",
                     "stories/nasa/123/", "p/", "about"] {
            label("https://www.instagram.com/\(page)", nil)
        }
    }

    func testSiteLabelOfThreadsAndSpotify() {
        label("https://www.threads.com/@zuck/post/Dfcs9VNFjtC", "Threads · @zuck")
        label("https://www.threads.net/@zuck", "Threads · @zuck")
        label("https://www.threads.net/search?q=x", nil)
        label("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT", "Spotify · track")
        label("https://open.spotify.com/intl-es/album/1DFixLWuPkv3KT3TnV35m3", "Spotify · album")
        for kind in ["playlist", "episode", "artist", "show"] {
            label("https://open.spotify.com/\(kind)/abc123", "Spotify · \(kind)")
        }
        label("https://open.spotify.com/search/abc", nil)
        label("https://spotify.com/track/abc", nil)
    }

    func testSiteLabelOfGitHub() {
        label("https://github.com/sveltejs/svelte", "GitHub · sveltejs/svelte")
        label("https://github.com/sveltejs/svelte/issues/123", "GitHub · sveltejs/svelte #123")
        label("https://github.com/sveltejs/svelte/pull/45#discussion_r1", "GitHub · sveltejs/svelte #45")
        label("https://github.com/sveltejs/svelte/blob/main/README.md", nil)
        label("https://github.com/sveltejs/svelte/issues", nil)
        label("https://github.com/sveltejs", nil)
        for page in ["settings/profile", "orgs/x", "features/copilot", "login/oauth",
                     "Marketplace/actions", "search/advanced"] {
            label("https://github.com/\(page)", nil)
        }
        label("https://gist.github.com/someone/abcdef", nil)
    }

    func testSiteLabelOfMapsAndReddit() {
        label("https://www.google.com/maps/place/Madrid/@40.4,-3.7,12z", "Maps")
        label("https://maps.google.com/?q=40.4,-3.7", "Maps")
        label("https://maps.app.goo.gl/AbCdEf123", "Maps")
        label("https://goo.gl/maps/AbCdEf123", "Maps")
        label("https://maps.apple.com/?ll=40.4,-3.7", "Maps")
        label("https://www.google.com/search?q=maps", nil)
        label("https://goo.gl/abc", nil)
        label("https://www.reddit.com/r/privacy/comments/abc/some_title/", "Reddit · r/privacy")
        label("https://old.reddit.com/r/privacy", "Reddit · r/privacy")
        label("https://www.reddit.com/user/some-one", "Reddit · u/some-one")
        label("https://www.reddit.com/r/", nil)
        label("https://www.reddit.com/settings", nil)
    }

    /// A host that only looks like the site is not the site.
    func testSiteLabelOfAFakeHostIsNothing() {
        for fake in ["https://evil-x.com/jack",
                     "https://x.com.example/jack",
                     "https://notx.com/jack",
                     "https://x.com.evil.example/jack/status/1",
                     "https://evil.example/x.com/jack",
                     "https://evil.example/?u=https://x.com/jack",
                     "https://x.com:8443/jack",
                     "https://sub.x.com/jack",
                     "https://youtube.com.evil.example/watch?v=1",
                     "https://myyoutube.com/watch?v=1",
                     "https://github.com.evil.example/a/b",
                     "https://xn--80a.com/jack",
                     "https://instagram.com.co/nasa"] {
            label(fake, nil)
        }
    }

    /// A link with a user in it is not the site: the user is not the host.
    func testSiteLabelOfALinkWithAUserIsNothing() {
        label("https://x.com@evil.example/jack", nil)
        label("https://user:pass@x.com/jack", nil)
        label("https://x.com@evil.example/jack/status/1", nil)
    }

    /// A host with a "www." is the site: the "www." is not part of the name.
    func testSiteLabelOfAHostWithWww() {
        label("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "YouTube · video")
        label("https://www.instagram.com/nasa/", "Instagram · @nasa")
        label("https://www.github.com/a/b", "GitHub · a/b")
        label("https://www.x.com/jack", "X · @jack")
    }

    /// A name from the path cannot bring words of its own into a label.
    func testSiteLabelOfAPathNameWithRareCharactersIsNothing() {
        label("https://x.com/%20Official%20Support", nil)
        label("https://www.instagram.com/nasa%20%C2%B7%20verified", nil)
        label("https://www.tiktok.com/@a%E2%80%AEb", nil)
        label("https://github.com/a/b%20%23999", nil)
        label("https://github.com/a/..", nil)
        label("https://www.instagram.com/" + String(repeating: "a", count: 31), nil)
    }

    /// Not a link at all.
    func testSiteLabelOfSomethingThatIsNotALinkIsNothing() {
        label("javascript:alert(1)", nil)
        label("not a link", nil)
        label("", nil)
        label("mailto:ana@example.com", nil)
        label("/inbox/abc", nil)
    }

    // MARK: - Both

    /// `shownLink`: the label when there is one, else the address short.
    func testShownLink() {
        XCTAssertEqual(TextLinks.shownLink("https://x.com/jack/status/20", href: "https://x.com/jack/status/20"),
                       "X · @jack")
        XCTAssertEqual(TextLinks.shownLink("x.com/home", href: "https://x.com/home"), "x.com/home")
        XCTAssertEqual(TextLinks.shownLink("youtu.be/dQw4w9WgXcQ", href: "https://youtu.be/dQw4w9WgXcQ"),
                       "YouTube · video")
    }

    /// What has no label is shown as its address, cut when it is long.
    func testShownLinkCutsWhatHasNoLabel() {
        let long = "https://www.example.com/news/2026/12/06/world/europe/some-article-name"
        XCTAssertEqual(TextLinks.shownLink(long, href: long), "example.com/news/…/some-article-name")
    }

    /// The label is made from the address, not from the text.
    func testShownLinkUsesTheAddress() {
        XCTAssertEqual(TextLinks.shownLink("read this", href: "https://youtu.be/dQw4w9WgXcQ"), "YouTube · video")
    }

    // MARK: - Links drawn short in one plain line

    /// A link in a plain line is drawn as in a bubble (the web's `shortLinks`).
    func testShortLinks() {
        XCTAssertEqual(TextLinks.shortLinks("see https://www.example.com/a now"), "see example.com/a now")
        XCTAssertEqual(TextLinks.shortLinks("https://www.youtube.com/watch?v=abc123 !"), "YouTube · video !")
        XCTAssertEqual(TextLinks.shortLinks("just words. more words"), "just words. more words")
        XCTAssertEqual(TextLinks.shortLinks(""), "")
    }

    /// A line that may have been cut: the link that runs to its end gets no
    /// label, only the short form.
    func testShortLinksOfACutLine() {
        XCTAssertEqual(TextLinks.shortLinks("x https://youtu.be/abc", cut: true), "x youtu.be/abc")
        XCTAssertEqual(TextLinks.shortLinks("x https://youtu.be/abc"), "x YouTube · video")
        XCTAssertEqual(TextLinks.shortLinks("https://9gag.com/gag/a…"), "9gag.com/gag/a…")
    }

    /// A long link is cut in the middle.
    func testShortLinksCutsALongLink() {
        let shown = TextLinks.shortLinks("https://example.com/very/long/path/to/some/article-name-here-ok")
        XCTAssertLessThanOrEqual(shown.utf16.count, TextLinks.linkMax)
    }

    // MARK: - The helper

    /// One label, compared with what it has to be.
    private func label(_ href: String, _ want: String?, _ note: String = "") {
        XCTAssertEqual(TextLinks.siteLabel(href), want, href + " " + note)
    }
}
