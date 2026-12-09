// The animated GIFs: what their bytes say, and when the app sends one as
// it is.
//
// The port of the web's `web/src/lib/media.ts` (`isGifHead`, `readGif`,
// `prepareGif`). The GIFs here are built by hand — the smallest bytes a GIF
// can have: a header, a colour table, and a picture with its data — so the
// test needs no file on the disk.

import XCTest
@testable import Cha7Core

final class GifTests: XCTestCase {
    /// A GIF of the given size with the given number of pictures.
    ///
    /// `comment` puts a comment block between the first and the second
    /// picture (a block that is not a picture and carries nothing the app
    /// sends), and `localTable` gives the pictures a colour table of their
    /// own instead of the file having one.
    private func gif(w: Int = 4, h: Int = 4, frames: Int = 1,
                     comment: Bool = false, localTable: Bool = false) -> Data {
        var b = Data(Array("GIF89a".utf8))
        b.append(UInt8(w & 0xff)); b.append(UInt8((w >> 8) & 0xff))
        b.append(UInt8(h & 0xff)); b.append(UInt8((h >> 8) & 0xff))
        if localTable {
            b.append(0x00)                         // no colour table of the file's own
        } else {
            b.append(0x80)                         // a colour table of two entries
        }
        b.append(0x00)                             // the colour behind the picture
        b.append(0x00)                             // the pixel ratio
        if !localTable {
            let table: [UInt8] = [UInt8](repeating: 0, count: 6)
            b.append(contentsOf: table)            // the colour table
        }
        for i in 0..<frames {
            if i == 1, comment {
                // A comment extension: its label, its size, its text, and the
                // end of its data.
                let note: [UInt8] = [0x21, 0xfe, 0x03, 0x41, 0x42, 0x43, 0x00]
                b.append(contentsOf: note)
            }
            // The timing of the picture: the graphic control extension.
            let timing: [UInt8] = [0x21, 0xf9, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00]
            b.append(contentsOf: timing)
            // The picture: its descriptor (ten bytes), the code size, and the
            // data in sub-blocks.
            var descriptor: [UInt8] = [0x2c, 0x00, 0x00, 0x00, 0x00,
                                       UInt8(w & 0xff), UInt8((w >> 8) & 0xff),
                                       UInt8(h & 0xff), UInt8((h >> 8) & 0xff),
                                       0x00]
            if localTable {
                descriptor[9] = 0x80                // a colour table of the picture's own
            }
            b.append(contentsOf: descriptor)
            if localTable {
                let table: [UInt8] = [UInt8](repeating: 0, count: 6)
                b.append(contentsOf: table)
            }
            b.append(0x02)                         // the LZW code size
            let data: [UInt8] = [0x02, 0x44, 0x01]  // a run of data
            b.append(contentsOf: data)
            b.append(0x00)                         // the end of the run
        }
        b.append(0x3b)                             // the end of the file
        return b
    }

    /// The bytes as they travel: a file that is not a GIF is not one.
    private func notAGif() -> Data {
        Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d])
    }

    // ---------- the header ----------

    /// Does it start like a GIF ("GIF87a" / "GIF89a")? The first six bytes
    /// are enough.
    func testTheHeadIsTheGifs() {
        XCTAssertTrue(Gif.isGifHead(Data(Array("GIF89a".utf8))))
        XCTAssertTrue(Gif.isGifHead(Data(Array("GIF87a".utf8))))
        XCTAssertTrue(Gif.isGifHead(gif(frames: 2)))
        XCTAssertFalse(Gif.isGifHead(Data(Array("GIF89b".utf8))))
        XCTAssertFalse(Gif.isGifHead(Data(Array("GIF".utf8))), "five bytes are not enough")
        XCTAssertFalse(Gif.isGifHead(Data()), "no bytes are not enough")
        XCTAssertFalse(Gif.isGifHead(notAGif()))
    }

    /// A file is a GIF by its bytes, whatever its name or type says — but it
    /// has to be a whole one.
    func testTheFileIsAGifByItsBytes() {
        XCTAssertTrue(Gif.isGifFile(gif(frames: 2)))
        XCTAssertFalse(Gif.isGifFile(Data(Array("GIF89a".utf8))), "a header alone is not a file")
        XCTAssertFalse(Gif.isGifFile(notAGif()))
    }

    // ---------- what is inside ----------

    /// The size of the file and how many pictures it holds.
    func testTheSizeAndTheFramesAreRead() {
        let info = Gif.readGif(gif(w: 120, h: 80, frames: 3))
        XCTAssertEqual(info?.w, 120)
        XCTAssertEqual(info?.h, 80)
        XCTAssertEqual(info?.frames, 3, "three pictures: it moves")
        XCTAssertEqual(Gif.readGif(gif(frames: 1))?.frames, 1, "one picture: it does not")
    }

    /// The blocks that are not pictures are walked over: a comment does not
    /// confuse the reader.
    func testTheBlocksThatAreNotPicturesAreSkipped() {
        let info = Gif.readGif(gif(frames: 2, comment: true))
        XCTAssertEqual(info?.frames, 2, "the comment is not a picture")
    }

    /// A picture with a colour table of its own: the reader steps over it.
    func testAPictureWithAColourTableOfItsOwn() {
        let info = Gif.readGif(gif(frames: 2, localTable: true))
        XCTAssertEqual(info?.frames, 2)
        XCTAssertEqual(info?.w, 4)
    }

    /// A file that is cut off, or that is not a GIF at all, is never read.
    func testAFileThatIsNotAWholeGifIsNotRead() {
        var cut = gif(frames: 2)
        cut.removeLast(1)                           // the end marker is gone
        XCTAssertNil(Gif.readGif(cut), "a GIF that does not end is not read")
        XCTAssertNil(Gif.readGif(Data()))
        XCTAssertNil(Gif.readGif(notAGif()))
        XCTAssertNil(Gif.readGif(Data(Array("GIF89a".utf8))), "a header alone is not a GIF")
    }

    // ---------- the decision ----------

    /// An animated GIF that fits goes as it is.
    func testAnAnimatedGifThatFitsIsSentAsItIs() {
        let bytes = gif(w: 320, h: 240, frames: 4)
        let info = Gif.gifDecision(bytes: bytes, maxBytes: 1_000_000)
        XCTAssertEqual(info?.w, 320)
        XCTAssertEqual(info?.h, 240)
        XCTAssertEqual(info?.frames, 4)
    }

    /// A GIF with one picture is a photo, not an animation: it is not sent as
    /// it is.
    func testAGifWithOnePictureIsNotSentAsItIs() {
        XCTAssertNil(Gif.gifDecision(bytes: gif(frames: 1), maxBytes: 1_000_000),
                     "one picture does not move")
    }

    /// A GIF that is too large on screen is not sent as it is either: it is
    /// shrunk like any photo.
    func testASideOverTheLimitIsNotSentAsItIs() {
        XCTAssertNil(Gif.gifDecision(bytes: gif(w: 4097, h: 10, frames: 2), maxBytes: 1_000_000),
                     "a side over 4096 is refused")
        XCTAssertNil(Gif.gifDecision(bytes: gif(w: 10, h: 4097, frames: 2), maxBytes: 1_000_000))
        XCTAssertNotNil(Gif.gifDecision(bytes: gif(w: 4096, h: 4096, frames: 2), maxBytes: 1_000_000),
                        "4096 on a side is the limit")
    }

    /// A file that is over the limit does not go on the wire.
    func testAFileOverTheLimitIsNotSentAsItIs() {
        let bytes = gif(frames: 2)
        XCTAssertNotNil(Gif.gifDecision(bytes: bytes, maxBytes: bytes.count),
                        "a file of exactly the limit fits")
        XCTAssertNil(Gif.gifDecision(bytes: bytes, maxBytes: bytes.count - 1))
    }

    /// Anything that is not a GIF is not sent as a GIF.
    func testWhatIsNotAGifIsNotSentAsItIs() {
        XCTAssertNil(Gif.gifDecision(bytes: notAGif(), maxBytes: 1_000_000))
        XCTAssertNil(Gif.gifDecision(bytes: Data(), maxBytes: 1_000_000))
        XCTAssertNil(Gif.gifDecision(bytes: Data([0x01, 0x02, 0x03]), maxBytes: 1_000_000))
    }
}
