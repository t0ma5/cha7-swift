// The media of an imported message: the file of the export that is kept,
// and the note that says what was left out.

import XCTest
@testable import Cha7Core

final class ImportMediaTests: XCTestCase {

    /// A fresh reference for a file of ten bytes.
    private func ref() throws -> BlobRef {
        try MediaFile.newRef(size: 10)
    }

    /// A photo of the export is kept: the row is a media one, the file is
    /// here, and it is not uploaded (the web's `importHistory`).
    func testAnImportedPhotoIsKept() throws {
        let imported = Importer.importedMedia(kind: .image, mime: "image/jpeg", size: 10,
                                                 ref: try ref(), w: 100, h: 50, dur: nil)
        XCTAssertEqual(imported.kind, .image)
        XCTAssertTrue(imported.meta.have, "the file is here")
        XCTAssertEqual(imported.meta.uploaded, true, "and it is not sent to the server")
        XCTAssertEqual(imported.meta.mime, "image/jpeg")
        XCTAssertEqual(imported.meta.w, 100)
        XCTAssertEqual(imported.meta.h, 50)
        XCTAssertNil(imported.meta.dur)
        XCTAssertNil(imported.meta.fname)
    }

    /// An audio of the export that is not a voice note says "Audio"; a
    /// voice note (.ogg) does not.
    func testAnImportedAudioThatIsNotAVoiceNote() throws {
        let imported = Importer.importedMedia(kind: .audio, mime: "audio/mpeg", size: 10,
                                                 ref: try ref(), w: nil, h: nil, dur: 3)
        XCTAssertEqual(imported.kind, .audio)
        XCTAssertEqual(imported.meta.fname, "Audio")
        XCTAssertEqual(imported.meta.dur, 3)
        let voice = Importer.importedMedia(kind: .audio, mime: "audio/ogg", size: 10,
                                            ref: try ref(), w: nil, h: nil, dur: 3)
        XCTAssertNil(voice.meta.fname, "a voice note is a voice note")
    }

    /// The note that says what the export left out (the web's
    /// `missingLabel`).
    func testTheNoteOfWhatIsMissing() {
        XCTAssertEqual(Importer.missingLabel(.image), "_Photo not in the export_")
        XCTAssertEqual(Importer.missingLabel(.video), "_Video not in the export_")
        XCTAssertEqual(Importer.missingLabel(.audio), "_Audio not in the export_")
        XCTAssertEqual(Importer.missingLabel(.file), "_File not in the export_")
    }
}
