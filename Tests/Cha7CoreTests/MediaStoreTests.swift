// The files on disk.
//
// The bytes of a photo are a file in the app's folder, named by the blob's
// id, and the row says whether it is here. What matters is that the file
// comes back exactly as it went in, and that a chunk cannot be moved to
// another position: the associated data is the file's id, the chunk's index
// and the file's count.

import XCTest
@testable import Cha7Core

final class MediaStoreTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cha7-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A file goes in and comes back the same, byte for byte.
    func testAFileComesBackAsItWentIn() throws {
        let store = try MediaStore(folder: folder)
        let bytes = Data((0..<50_000).map { UInt8($0 % 251) })
        let ref = try MediaFile.newRef(size: bytes.count)
        try store.store(bytes, for: ref.id)
        XCTAssertTrue(store.has(ref.id))
        XCTAssertEqual(try store.load(ref.id), bytes)
        XCTAssertEqual(store.url(for: ref.id).lastPathComponent, ref.id, "the file is named by the blob's id")
    }

    /// The chunks of a file are the file, sealed and opened again.
    func testTheChunksAreTheFile() throws {
        let bytes = twoChunks()
        let ref = try MediaFile.newRef(size: bytes.count)
        XCTAssertEqual(ref.n, 2, "a file of two megabytes is two chunks")
        let chunks = try MediaFile.seal(bytes: bytes, ref: ref)
        XCTAssertEqual(chunks.count, ref.n)
        XCTAssertEqual(try MediaFile.open(chunks: chunks, ref: ref), bytes)
    }

    /// A file of two chunks: bigger than one chunk (1.5 MB), smaller than two.
    private func twoChunks() -> Data {
        var bytes = Data(count: 2_000_000)
        for i in 0..<bytes.count { bytes[i] = UInt8(i % 251) }
        return bytes
    }

    /// A chunk that is moved to another position does not open: the
    /// associated data is the index.
    func testAChunkMovedToAnotherPositionDoesNotOpen() throws {
        let bytes = twoChunks()
        let ref = try MediaFile.newRef(size: bytes.count)
        let chunks = try MediaFile.seal(bytes: bytes, ref: ref)
        var moved = chunks
        moved.swapAt(0, 1)
        XCTAssertNil(try? MediaFile.open(chunks: moved, ref: ref),
                     "a chunk that is not in its place does not open")
    }

    /// A file of another blob does not open: the associated data is the id.
    func testAChunkOfAnotherFileDoesNotOpen() throws {
        let bytes = Data(repeating: 7, count: 1_000)
        let ref = try MediaFile.newRef(size: bytes.count)
        let other = try MediaFile.newRef(size: bytes.count)
        let chunks = try MediaFile.seal(bytes: bytes, ref: ref)
        XCTAssertNil(try? MediaFile.open(chunks: chunks, ref: other))
    }

    /// The download queue's question is a query: the rows whose file is not
    /// here yet, and nothing else.
    func testTheFilesToDownloadAreAQuery() throws {
        let store = try Store(path: ":memory:")
        let blob = BlobRef(id: "blobid0000000000000000", key: String(repeating: "k", count: 43),
                           nb: String(repeating: "n", count: 22), n: 3, size: 4_000_000)
        let media = MediaMeta(id: blob.id, key: blob.key, nb: blob.nb, n: blob.n, size: blob.size,
                              kind: .image, mime: "image/jpeg", have: false)
        // A photo that is not here, and a text: only the photo is missing.
        try store.save(Message(peer: "ann", id: "p1", out: false, ts: 1, status: .received,
                               type: "media", kind: .image, media: media))
        try store.save(Message(peer: "ann", id: "t1", out: false, ts: 2, status: .received,
                               type: "text", kind: .text, text: "hola"))
        let missing = try store.missingFiles()
        XCTAssertEqual(missing.map(\.id), ["p1"])

        // And once the file is here, it is not missing any more.
        var here = try XCTUnwrap(try store.message(peer: "ann", id: "p1"))
        here.media?.have = true
        try store.save(here)
        XCTAssertEqual(try store.missingFiles().count, 0)
    }

    /// A file that is not here leaves nothing behind, and its name is free
    /// again.
    func testAFileThatGoesLeavesNothingBehind() throws {
        let store = try MediaStore(folder: folder)
        let ref = try MediaFile.newRef(size: 10)
        try store.store(Data(repeating: 1, count: 10), for: ref.id)
        XCTAssertTrue(store.has(ref.id))
        store.remove(ref.id)
        XCTAssertFalse(store.has(ref.id))
        XCTAssertNil(try store.load(ref.id))
        XCTAssertEqual(store.inventory().count, 0)
    }

    /// The upload: every chunk of the file goes up, oldest first, and each one
    /// carries the hash of its own bytes — the hash the server checks the
    /// signature against.
    func testTheUploadPutsEveryChunkWithItsOwnHash() async throws {
        let bytes = twoChunks()
        let ref = try MediaFile.newRef(size: bytes.count)
        let chunks = try MediaFile.seal(bytes: bytes, ref: ref)

        let seen = Recorder()
        let error = await BlobUpload.upload(chunks: chunks) { index, chunk, hash in
            seen.add((index, hash, chunk))
            return nil
        }
        XCTAssertNil(error)
        let put = seen.all
        XCTAssertEqual(put.map(\.0), [0, 1], "the chunks go in order")
        XCTAssertEqual(put.map(\.2), chunks, "the bytes that go up are the sealed ones")
        for (entry, chunk) in zip(put, chunks) {
            XCTAssertEqual(entry.1, BlobUpload.bodyHash(chunk))
            XCTAssertEqual(entry.1, Base64URL.encode(Kdf.sha256(chunk)),
                           "the hash is base64url of the SHA-256 of the chunk")
        }
    }

    /// The upload stops at the chunk the server refused, and says so: the
    /// chunks before it are there, and the ones after it never went.
    func testTheUploadStopsAtTheFirstRefusal() async throws {
        let bytes = twoChunks()
        let ref = try MediaFile.newRef(size: bytes.count)
        let chunks = try MediaFile.seal(bytes: bytes, ref: ref)

        let seen = Recorder()
        let refused = SendError("Their inbox is full for now; will retry.", retry: true, status: 429)
        let error = await BlobUpload.upload(chunks: chunks) { index, _, _ in
            seen.add((index, "", Data()))
            return index == 1 ? refused : nil
        }
        XCTAssertEqual(error?.status, 429)
        XCTAssertTrue(error?.retry == true, "a full inbox is a later, not a lost file")
        XCTAssertEqual(seen.all.map(\.0), [0, 1], "the chunk after the refusal never went")
    }

    /// What the upload's closure saw. The closure is `@Sendable`, so what it
    /// writes into has to be safe to write from anywhere.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(Int, String, Data)] = []

        func add(_ item: (Int, String, Data)) {
            lock.lock(); defer { lock.unlock() }
            items.append(item)
        }

        var all: [(Int, String, Data)] {
            lock.lock(); defer { lock.unlock() }
            return items
        }
    }
}
