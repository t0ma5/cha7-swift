//
//  ScreenParityTests.swift
//  cha7
//
//  The screens this port had to close the gaps of: the gallery's five
//  tabs, the "Clean up" choices and their counts, the two states of a
//  file that is not here for a reason of its own, and the number of a
//  photo in its album.
//

import XCTest
@testable import Cha7App
import Cha7Core

final class ScreenParityTests: XCTestCase {
    /// The gallery has the web's five tabs, with the web's names and
    /// icons.
    func testTheGalleryHasTheFiveTabsOfTheWeb() {
        XCTAssertEqual(GalleryTab.allCases.map { $0.label },
                       ["Photos", "Videos", "Audio", "Files", "Links"])
        XCTAssertEqual(GalleryTab.allCases.map { $0.icon },
                       ["image", "video", "music", "file", "link"])
    }

    /// "Clean up" offers the web's five choices, and each one covers its
    /// own kind.
    func testTheCleanUpChoicesAreTheWebs() {
        XCTAssertEqual(GalleryCleanPick.allCases.map { $0.label },
                       ["Photos", "Videos", "Audio", "Files", "All"])
        XCTAssertEqual(GalleryCleanPick.photos.kinds, [.image])
        XCTAssertEqual(GalleryCleanPick.videos.kinds, [.video])
        XCTAssertEqual(GalleryCleanPick.audio.kinds, [.audio])
        XCTAssertEqual(GalleryCleanPick.files.kinds, [.file])
        XCTAssertEqual(GalleryCleanPick.all.kinds, [.image, .video, .audio, .file])
    }

    /// The counts: what a choice covers is the sum of its kinds.
    func testTheCountsAreSummedOverTheKinds() {
        var stats = GalleryCleanStats()
        stats.add(.image, bytes: 100)
        stats.add(.image, bytes: 200)
        stats.add(.video, bytes: 50)
        XCTAssertEqual(stats.photo.n, 2)
        XCTAssertEqual(stats.photo.bytes, 300)
        XCTAssertEqual(stats.count(of: [.image, .video]).n, 3)
        XCTAssertEqual(stats.count(of: [.image, .video]).bytes, 350)
        XCTAssertEqual(stats.count(of: [.file]).n, 0)
        XCTAssertEqual(stats.count(of: [.file]).bytes, 0)
    }

    /// The two states of a file that is not here for a reason of its own:
    /// the web's words, word for word.
    func testTheWordsOfTheStatesThatAreNotThere() {
        XCTAssertEqual(MediaMissing.asked, "Asked your other devices…")
        XCTAssertEqual(MediaMissing.removed, "Removed from this device")
        XCTAssertEqual(MediaMissing.removedVideo, "Video removed from this device")
    }

    /// The number of a photo in its album: "2 / 5".
    func testTheNumberOfAPhotoInItsAlbum() {
        XCTAssertEqual(PhotoAlbum.position(at: 1, of: 5), "2 / 5")
        XCTAssertEqual(PhotoAlbum.position(at: 0, of: 1), "1 / 1")
    }
}
