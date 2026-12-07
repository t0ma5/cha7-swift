// The importer: what a WhatsApp or Telegram export says, and how the zip
// around it is read.

import XCTest
@testable import Cha7Core
import zlib

final class ImporterTests: XCTestCase {
    // ---------- WhatsApp: the .txt ----------

    /// The Android export: `dd/mm/yy, HH:mm - Name: text`.
    func testTheAndroidExportIsRead() {
        let txt = """
        16/11/2026, 09:22 - Ann: hello
        16/11/2026, 09:23 - Me: hi there
        """
        let msgs = Importer.parseWhatsAppTxt(txt)
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs[0].sender, "Ann")
        XCTAssertEqual(msgs[0].text, "hello")
        XCTAssertEqual(msgs[1].sender, "Me")
        XCTAssertEqual(msgs[1].text, "hi there")
        // A minute later, in the local time.
        XCTAssertEqual(msgs[1].ts - msgs[0].ts, 60_000)
    }

    /// The iPhone export: `[dd/mm/yy, h:mm:ss AM] Name: text`.
    func testTheIPhoneExportIsRead() {
        let txt = "[11/16/26, 9:22:21 AM] Ann: hello\n[11/16/26, 9:23:00 AM] Me: hi"
        let msgs = Importer.parseWhatsAppTxt(txt)
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs[0].sender, "Ann")
        XCTAssertEqual(msgs[0].text, "hello")
        XCTAssertEqual(msgs[1].text, "hi")
        // The hour is the local one.
        let hour = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: msgs[0].ts / 1000))
        XCTAssertEqual(hour, 9)
    }

    /// A message over several lines is one message.
    func testAMessageOverSeveralLinesIsOne() {
        let txt = """
        16/11/2026, 09:22 - Ann: first line
        second line
        """
        let msgs = Importer.parseWhatsAppTxt(txt)
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs[0].text, "first line\nsecond line")
    }

    /// The lines WhatsApp writes itself are not messages.
    func testTheSystemLinesAreSkipped() {
        let txt = """
        Messages and calls are end-to-end encrypted.
        16/11/2026, 09:22 - Ann: hello
        """
        let msgs = Importer.parseWhatsAppTxt(txt)
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs[0].text, "hello")
    }

    /// The file of a message, and the caption that follows it.
    func testTheAttachedFileIsRead() {
        let iphone = "16/11/2026, 09:22 - Ann: <attached: IMG-20261116-WA0003.jpg>\nlook at this"
        let one = Importer.parseWhatsAppTxt(iphone)
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one[0].media?.kind, .image)
        XCTAssertEqual(one[0].media?.file, "IMG-20261116-WA0003.jpg")
        XCTAssertEqual(one[0].text, "look at this")

        let android = "16/11/2026, 09:22 - Ann: IMG-20261116-WA0003.jpg (file attached)"
        let two = Importer.parseWhatsAppTxt(android)
        XCTAssertEqual(two[0].media?.kind, .image)
        XCTAssertEqual(two[0].media?.file, "IMG-20261116-WA0003.jpg")
        XCTAssertEqual(two[0].text, "")

        let voice = "16/11/2026, 09:22 - Ann: [voice message]"
        XCTAssertEqual(Importer.parseWhatsAppTxt(voice)[0].media?.kind, .audio)
    }

    /// A message that was edited says so.
    func testTheEditedMarkIsRead() {
        let txt = "16/11/2026, 09:22 - Ann: hello <This message was edited>"
        let msgs = Importer.parseWhatsAppTxt(txt)
        XCTAssertTrue(msgs[0].edited)
        XCTAssertEqual(msgs[0].text, "hello")
    }

    /// The export says who is me when one of them is called "You".
    func testTheExportSaysWhoIsMe() {
        let txt = """
        16/11/2026, 09:22 - Ann: hello
        16/11/2026, 09:23 - You: hi
        16/11/2026, 09:24 - Ann: and again
        """
        let chat = Importer.parseWhatsApp(txt: txt, md: nil)
        XCTAssertEqual(chat.source, .whatsapp)
        XCTAssertEqual(chat.me, "You")
        // Everyone who wrote, the most active first.
        XCTAssertEqual(chat.senders.map(\.id), ["Ann", "You"])
        XCTAssertEqual(chat.senders[0].count, 2)
        XCTAssertEqual(chat.senders[0].name, "Ann")
    }

    /// A WhatsApp export with no "You" does not say who I am.
    func testAWhatsAppExportWithoutYouDoesNotSay() {
        let txt = "16/11/2026, 09:22 - Ann: hello"
        XCTAssertNil(Importer.parseWhatsApp(txt: txt, md: nil).me)
    }

    // ---------- WhatsApp: the .md ----------

    /// The .md knows what a message quotes; the .txt knows when it was said.
    func testTheMarkdownAddsTheReply() {
        let txt = """
        16/11/2026, 09:22 - Ann: hello
        16/11/2026, 09:23 - Me: answering
        """
        let md = """
        ## November 16, 2026

        [9:22] **Ann:** hello
        [9:23] **Me:**
        > _Ann: hello_
        answering
        """
        let chat = Importer.parseWhatsApp(txt: txt, md: md)
        XCTAssertEqual(chat.msgs.count, 2)
        XCTAssertEqual(chat.msgs[1].text, "answering")
        // The second message answers the first one.
        XCTAssertEqual(chat.msgs[1].replyTo, 0)
    }

    /// The .md alone is enough: the minutes are what it has.
    func testTheMarkdownAloneIsRead() {
        let md = """
        ## November 16, 2026

        [9:22] **Ann:** hello
        """
        let msgs = Importer.parseWhatsAppMd(md)
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs[0].sender, "Ann")
        XCTAssertEqual(msgs[0].text, "hello")
    }

    // ---------- Telegram ----------

    /// The export of a 1:1 chat says who is me: the one that is not the chat.
    func testTheTelegramExportIsRead() {
        let json = """
        {
          "name": "Ann",
          "type": "personal_chat",
          "id": 1234567,
          "messages": [
            { "id": 1, "type": "message", "date": "2026-11-16T09:22:00",
              "date_unixtime": "1763284920", "from": "Ann", "from_id": "user1234567",
              "text": "hello" },
            { "id": 2, "type": "message", "date": "2026-11-16T09:23:00",
              "date_unixtime": "1763284980", "from": "Me", "from_id": "user999",
              "text": [{ "type": "bold", "text": "hi" }], "reply_to_message_id": 1 }
          ]
        }
        """
        guard let parsed = JSONValue.tryParse(json) else { return XCTFail("the JSON does not parse") }
        let chat = try! Importer.parseTelegram(parsed)
        XCTAssertEqual(chat.source, .telegram)
        XCTAssertEqual(chat.msgs.count, 2)
        XCTAssertEqual(chat.msgs[0].sender, "user1234567")
        XCTAssertEqual(chat.msgs[0].text, "hello")
        // The bold piece keeps its marks.
        XCTAssertEqual(chat.msgs[1].text, "**hi**")
        // The moment is the one the export gives.
        XCTAssertEqual(chat.msgs[0].ts, 1_763_284_920_000)
        // I am the one that is not the chat itself.
        XCTAssertEqual(chat.me, "user999")
        XCTAssertEqual(chat.senders.map(\.id), ["user1234567", "user999"])
        XCTAssertEqual(chat.senders[0].name, "Ann")
        // The second message answers the first one.
        XCTAssertEqual(chat.msgs[1].replyTo, 0)
    }

    /// A group is not a chat this app can import into.
    func testATelegramGroupIsRefused() {
        let json = """
        { "name": "The Group", "type": "private_group", "id": 42, "messages": [] }
        """
        guard let parsed = JSONValue.tryParse(json) else { return XCTFail("the JSON does not parse") }
        XCTAssertThrowsError(try Importer.parseTelegram(parsed)) { error in
            XCTAssertEqual(error as? ImportError, .notPersonalChat)
        }
    }

    /// A file that is not a Telegram export is refused.
    func testAFileThatIsNotTelegramIsRefused() {
        let json = """
        { "name": "Ann", "type": "personal_chat", "id": 1 }
        """
        guard let parsed = JSONValue.tryParse(json) else { return XCTFail("the JSON does not parse") }
        XCTAssertThrowsError(try Importer.parseTelegram(parsed)) { error in
            XCTAssertEqual(error as? ImportError, .notTelegram)
        }
    }

    /// The reaction of a message is read, and only the ones cha7 knows.
    func testTheReactionsAreRead() {
        let json = """
        { "name": "Ann", "type": "personal_chat", "id": 1, "messages": [
          { "id": 1, "type": "message", "date_unixtime": "1763284920", "from_id": "user1",
            "text": "hello", "reactions": [
              { "emoji": "\u{1F44D}", "recent": [{ "from_id": "user2" }] },
              { "emoji": "\u{1F600}", "recent": [{ "from_id": "user2" }] } ] } ] }
        """
        guard let parsed = JSONValue.tryParse(json) else { return XCTFail("the JSON does not parse") }
        let chat = try! Importer.parseTelegram(parsed)
        XCTAssertEqual(chat.msgs[0].reactions.count, 1)
        XCTAssertEqual(chat.msgs[0].reactions[0].sender, "user2")
        XCTAssertEqual(chat.msgs[0].reactions[0].emoji, "\u{1F44D}")
    }

    // ---------- The zip ----------

    /// A zip with the chat inside it: the file that is stored as it is.
    func testTheStoredZipIsRead() {
        let chat = "16/11/2026, 09:22 - Ann: hello"
        let zip = ImporterTests.makeZip([("chat.txt", Data(chat.utf8), false)])
        XCTAssertTrue(Importer.isZip(zip))
        let picked = try! Importer.readExport(source: .whatsapp, name: "chat.zip", bytes: zip)
        XCTAssertEqual(picked.chat.msgs.count, 1)
        XCTAssertEqual(picked.chat.msgs[0].text, "hello")
        XCTAssertEqual(picked.chat.senders.first?.name, "Ann")
    }

    /// The same, in a zip that compresses it.
    func testTheDeflatedZipIsRead() {
        let chat = "16/11/2026, 09:22 - Ann: hello\n16/11/2026, 09:23 - Ann: hello again"
        let zip = ImporterTests.makeZip([("chat.txt", Data(chat.utf8), true)])
        let picked = try! Importer.readExport(source: .whatsapp, name: "chat.zip", bytes: zip)
        XCTAssertEqual(picked.chat.msgs.count, 2)
        XCTAssertEqual(picked.chat.msgs[1].text, "hello again")
    }

    /// A zip with a Telegram export in it.
    func testTheTelegramZipIsRead() {
        let json = """
        { "name": "Ann", "type": "personal_chat", "id": 1234567, "messages": [
          { "id": 1, "type": "message", "date_unixtime": "1763284920", "from_id": "user1234567",
            "text": "hello" },
          { "id": 2, "type": "message", "date_unixtime": "1763284980", "from_id": "user999",
            "text": "hi" } ] }
        """
        let zip = ImporterTests.makeZip([("result.json", Data(json.utf8), false)])
        let picked = try! Importer.readExport(source: .telegram, name: "export.zip", bytes: zip)
        XCTAssertEqual(picked.chat.msgs.count, 2)
        XCTAssertEqual(picked.chat.me, "user999")
    }

    /// A zip with no chat in it says so.
    func testAZipWithoutAChatIsRefused() {
        let zip = ImporterTests.makeZip([("photo.jpg", Data("not a chat".utf8), false)])
        XCTAssertThrowsError(try Importer.readExport(source: .whatsapp, name: "chat.zip", bytes: zip)) { error in
            XCTAssertEqual(error as? ImportError, .noChatFile)
        }
    }

    /// A zip that is not a zip is not read.
    func testADamagedZipIsRefused() {
        let bytes = [UInt8]("this is not a zip at all".utf8)
        XCTAssertThrowsError(try Importer.readZip(bytes)) { error in
            XCTAssertEqual(error as? ImportError, .damagedZip)
        }
    }

    // ---------- What the file is ----------

    /// The file says what it is: a .json is Telegram, a .txt is WhatsApp.
    func testTheFormatIsDetected() {
        let json = "{ \"messages\": [] }"
        XCTAssertEqual(Importer.detect(name: "result.json", bytes: [UInt8](json.utf8)), .telegram)
        XCTAssertEqual(Importer.detect(name: "chat.txt", bytes: [UInt8]("hello".utf8)), .whatsapp)
        XCTAssertEqual(Importer.detect(name: "chat.md", bytes: [UInt8]("hello".utf8)), .whatsapp)
        // By the content, when the name says nothing.
        XCTAssertEqual(Importer.detect(name: "export", bytes: [UInt8](json.utf8)), .telegram)
        // And a zip says it too.
        let zip = ImporterTests.makeZip([("result.json", Data(json.utf8), false)])
        XCTAssertEqual(Importer.detect(name: "export.zip", bytes: zip), .telegram)
    }

    // ---------- The ids ----------

    /// The ids come from the content: the same file gives the same ids, and
    /// two identical messages stay two.
    func testTheIdsComeFromTheContent() {
        let txt = """
        16/11/2026, 09:22 - Ann: hello
        16/11/2026, 09:22 - Ann: hello
        """
        let chat = Importer.parseWhatsApp(txt: txt, md: nil)
        let ids = Importer.messageIds(peer: "ann", chat: chat)
        XCTAssertEqual(ids.count, 2)
        XCTAssertNotEqual(ids[0], ids[1])
        // The same file, the same ids.
        let again = Importer.messageIds(peer: "ann", chat: chat)
        XCTAssertEqual(ids, again)
        // Another chat, other ids.
        let other = Importer.messageIds(peer: "bob", chat: chat)
        XCTAssertNotEqual(ids, other)
    }

    // ---------- The helpers ----------

    /// The text of a file the export left out.
    func testTheMissingLabel() {
        XCTAssertEqual(Importer.missingLabel(.image), "_Photo not in the export_")
        XCTAssertEqual(Importer.missingLabel(.audio), "_Audio not in the export_")
    }

    // ---------- The zip writer (the test`s own) ----------

    /// A zip with the files given: the central directory at the end, as the
    /// format says.
    private static func makeZip(_ files: [(name: String, data: Data, deflate: Bool)]) -> [UInt8] {
        var out: [UInt8] = []
        var central: [UInt8] = []
        for f in files {
            let name = [UInt8](f.name.utf8)
            let payload = f.deflate ? ImporterTests.deflate(f.data) : [UInt8](f.data)
            let method: UInt16 = f.deflate ? 8 : 0
            let crc = ImporterTests.crc32(f.data)
            let at = out.count
            out += [0x50, 0x4B, 0x03, 0x04]
            out += le16(20) + le16(0) + le16(method) + le16(0) + le16(0)
            out += le32(crc) + le32(UInt32(payload.count)) + le32(UInt32(f.data.count))
            out += le16(UInt16(name.count)) + le16(0)
            out += name + payload
            central += [0x50, 0x4B, 0x01, 0x02]
            central += le16(20) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0)
            central += le32(crc) + le32(UInt32(payload.count)) + le32(UInt32(f.data.count))
            central += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0)
            central += le32(UInt32(at))
            central += name
        }
        let centralAt = out.count
        out += central
        out += [0x50, 0x4B, 0x05, 0x06]
        out += le16(0) + le16(0) + le16(UInt16(files.count)) + le16(UInt16(files.count))
        out += le32(UInt32(central.count)) + le32(UInt32(centralAt)) + le16(0)
        return out
    }

    private static func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    /// The checksum of a file, as the zip format wants it.
    private static func crc32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { raw in
            UInt32(zlib.crc32(0, raw.baseAddress!.assumingMemoryBound(to: UInt8.self), uInt(raw.count)))
        }
    }

    /// The bytes of a deflate stream, raw (the zip format`s method 8).
    private static func deflate(_ data: Data) -> [UInt8] {
        guard !data.isEmpty else { return [] }
        var stream = z_stream()
        let started = ZLIB_VERSION.withCString { version in
            deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
                          version, Int32(MemoryLayout<z_stream>.size))
        }
        guard started == Z_OK else { return [] }
        defer { deflateEnd(&stream) }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let ok: Bool = data.withUnsafeBytes { raw -> Bool in
            stream.next_in = UnsafeMutablePointer(mutating: raw.baseAddress!.assumingMemoryBound(to: UInt8.self))
            stream.avail_in = uInt(raw.count)
            repeat {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { bp -> Int32 in
                    stream.next_out = bp.baseAddress
                    stream.avail_out = uInt(bp.count)
                    let s = zlib.deflate(&stream, Z_FINISH)
                    out.append(contentsOf: bp[0..<(bp.count - Int(stream.avail_out))])
                    return s
                }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return false }
            } while true
        }
        return ok ? [UInt8](out) : []
    }
}