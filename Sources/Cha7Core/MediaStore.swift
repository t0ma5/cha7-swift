// The files, on disk.
//
// The web client keeps a photo's bytes in an IndexedDB object store (`media`);
// here they are a file in the app's own folder, and the row's `have` column
// says whether it is here. The record of the file — its key, its nonce prefix,
// its size — stays in the row, exactly as the web client keeps it, and only
// the bytes move.
//
// The layout is one file per blob, named by the blob's id: the id is 22
// characters of base64url, so it is a safe name and it is the name the row
// already has. There is no index and no database for the files: the row says
// what the file is, and the file is either there or not.
//
// With the lock off, the bytes on disk are the file's own: the DECRYPTED
// file, the one the user sees. With the lock on, the bytes on disk are sealed
// with the database key and carry the mark that says so (`cha7m1`), and the
// app opens them when it reads them: the file on disk is never the plain one
// while the lock is on.
//
// A file that is not here has no half-state on disk: it is written whole, and
// the row is told about it after the write, so a crash leaves a file that
// nobody claims (and the next download overwrites it) and never a row that
// promises a file that is not there.

import Foundation

/// Where the decrypted files live.
public final class MediaStore: @unchecked Sendable {
    /// The folder: `~/Library/Application Support/cha7/media`.
    public let folder: URL
    private let lock = NSLock()
    /// The database key, while the lock is on: the files are sealed with it.
    ///
    /// One box for the whole store, like the one the database has, and it is
    /// never logged and never written down.
    private let keyBox = DbKeyBox()

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The folder the app uses.
    public static func defaultFolder(fileManager: FileManager = .default) throws -> URL {
        guard let dir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { throw MediaStoreError.noFolder }
        return dir.appendingPathComponent("cha7", isDirectory: true)
            .appendingPathComponent("media", isDirectory: true)
    }

    /// Where one file is: the blob's id, as the name.
    public func url(for id: String) -> URL {
        folder.appendingPathComponent(id)
    }

    // MARK: - The lock

    /// The database key the files are sealed with, nil when the lock is off.
    public var currentDbKey: Data? { keyBox.current().key }

    /// Whether the files are being sealed right now.
    public var isSealed: Bool {
        let now = keyBox.current()
        return now.sealing && now.key != nil
    }

    /// With a key, the files are sealed: what is written is encrypted and
    /// what is read is opened. Without one, the files are plain, exactly as
    /// they were before the lock existed.
    public func setDbKey(_ key: Data?, sealing: Bool = true) {
        keyBox.set(key: key, sealing: sealing && key != nil)
    }

    /// Every file, one way or the other: the web client's `recryptAll`
    /// (`db.ts`) applied to the files.
    ///
    /// Sealing encrypts every file that is still plain; unsealing opens every
    /// file that is sealed and writes it plain. A file that can not be opened
    /// (the key is not the one that sealed it) is left as it is: it is not
    /// thrown away.
    public func recryptAll(to target: Store.RecryptTarget, progress: ((Double) -> Void)? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        let now = keyBox.current()
        guard let dk = now.key else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let total = Double(max(1, names.count))
        var done = 0.0
        for name in names {
            // A half-written file is not a file: it is the temporary name of
            // a write that did not finish, and it is not sealed (nor counted
            // as a file of its own).
            if name.hasSuffix(".part") { continue }
            let path = url(for: name).path
            guard let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }
            switch target {
            case .sealed:
                if !DbCrypto.mediaFileIsSealed(raw) {
                    guard let sealed = DbCrypto.sealMediaFile(dk: dk, id: name, bytes: raw) else { continue }
                    try write(sealed, for: name)
                }
            case .plain:
                if DbCrypto.mediaFileIsSealed(raw) {
                    guard let plain = DbCrypto.openMediaFile(dk: dk, id: name, file: raw) else { continue }
                    try write(plain, for: name)
                }
            }
            done += 1
            progress?(done / total)
        }
        progress?(1)
    }

    /// Whether the file is here.
    public func has(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return FileManager.default.fileExists(atPath: url(for: id).path)
    }

    /// The file's bytes, or nil when it is not here.
    ///
    /// A sealed file is opened with the database key: the bytes that come out
    /// are the file the user sees. A sealed file with no key (the app is
    /// locked) is not readable, and nil says so.
    public func load(_ id: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        let path = url(for: id).path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let raw = try Data(contentsOf: URL(fileURLWithPath: path))
        guard DbCrypto.mediaFileIsSealed(raw) else { return raw }
        guard let dk = keyBox.current().key else { return nil }
        return DbCrypto.openMediaFile(dk: dk, id: id, file: raw)
    }

    /// The file's bytes, whole: it is written to a temporary name and then
    /// moved into place, so a file is never half-written under its own name.
    ///
    /// With the lock on, the bytes are sealed before they are written: what
    /// is on disk is not the file the user sees.
    public func store(_ data: Data, for id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let now = keyBox.current()
        let payload: Data
        if now.sealing, let dk = now.key {
            guard let sealed = DbCrypto.sealMediaFile(dk: dk, id: id, bytes: data) else {
                throw MediaStoreError.cannotSeal
            }
            payload = sealed
        } else {
            payload = data
        }
        try write(payload, for: id)
    }

    /// The bytes on disk, under the file's own name. The lock is already
    /// held by the caller.
    private func write(_ data: Data, for id: String) throws {
        let target = url(for: id)
        let temporary = target.appendingPathExtension("part")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        try FileManager.default.moveItem(at: temporary, to: target)
    }

    /// The file goes: a deleted message, or a chat that another device of mine
    /// removed.
    public func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(for: id))
    }

    /// The files that are here, with their sizes (what the app's own disk
    /// usage is).
    public func inventory() -> [(id: String, bytes: Int)] {
        lock.lock()
        defer { lock.unlock() }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            let path = url(for: name).path
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes?[.size] as? Int) ?? 0
            return (id: name, bytes: size)
        }
    }
}

/// What can go wrong with the files.
public enum MediaStoreError: Error, Equatable {
    case noFolder
    /// The file could not be sealed with the database key.
    case cannotSeal
}

/// The bytes of a file, opened.
///
/// The chunks arrive sealed, one per chunk, and each chunk is sealed with the
/// file's own key, the nonce prefix || its index, and the file's id, its
/// index and its count as associated data — so a chunk cannot be moved to
/// another file, to another position, or to another file's count.
///
/// The id in that associated data is the id the chunks are STORED under
/// (`blobKey`): a file forwarded to several chats is one upload with one id,
/// even though each of my rows keeps an id of its own.
public enum MediaFile {
    /// The file, from its chunks.
    public static func open(chunks: [Data], ref: BlobRef) throws -> Data {
        guard let key = Base64URL.decode(ref.key), let prefix = Base64URL.decode(ref.nb) else {
            throw MediaStoreError.noFolder
        }
        var out = Data()
        out.reserveCapacity(ref.size)
        for (i, chunk) in chunks.enumerated() {
            guard let plain = XChaCha20Poly1305.open(chunk, key: key,
                                                      nonce: Blob.chunkNonce(prefix: prefix, index: i),
                                                      ad: Blob.ad(id: Blob.key(ref), index: i, total: ref.n))
            else { throw MediaStoreError.noFolder }
            out.append(plain)
        }
        return out
    }

    /// The file, in the chunks it travels in.
    ///
    /// It is deterministic for a given file and reference, so a retry after a
    /// crash creates exactly the same chunks — and no nonce is ever used with
    /// two different files.
    public static func seal(bytes: Data, ref: BlobRef) throws -> [Data] {
        guard let key = Base64URL.decode(ref.key), let prefix = Base64URL.decode(ref.nb) else {
            throw MediaStoreError.noFolder
        }
        guard bytes.count == ref.size else { throw MediaStoreError.noFolder }
        var out: [Data] = []
        out.reserveCapacity(ref.n)
        for i in 0..<ref.n {
            let start = i * Blob.chunkBytes
            let end = min(start + Blob.chunkBytes, bytes.count)
            let part = bytes.subdata(in: start..<end)
            out.append(try XChaCha20Poly1305.seal(part, key: key,
                                                  nonce: Blob.chunkNonce(prefix: prefix, index: i),
                                                  ad: Blob.ad(id: Blob.key(ref), index: i, total: ref.n)))
        }
        return out
    }

    /// A fresh reference for a file of `size` bytes: its id, its key and its
    /// nonce prefix.
    public static func newRef(size: Int) throws -> BlobRef {
        guard size > 0, size <= Blob.maxMediaBytes else { throw MediaStoreError.noFolder }
        return BlobRef(id: Base64URL.encode(cha7RandomBytes(16)),
                       key: Base64URL.encode(cha7RandomBytes(32)),
                       nb: Base64URL.encode(cha7RandomBytes(16)),
                       n: (size + Blob.chunkBytes - 1) / Blob.chunkBytes,
                       size: size)
    }
}
