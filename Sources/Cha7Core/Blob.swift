// Files, in chunks. A blob is one XChaCha20-Poly1305 key, a 16-byte nonce
// prefix, and up to 7 chunks of 1.5 MB; chunk i is sealed with the nonce
// prefix || i (8 bytes, big-endian) and the file id, index and count as
// associated data, so a chunk cannot be moved to another file or position.
// Mirrors shared/src/blob.ts.

import Foundation

public enum Blob {
    public static let chunkBytes = 1536 * 1024
    public static let maxMediaBytes = 10 * 1024 * 1024
    public static var maxChunks: Int { (maxMediaBytes + chunkBytes - 1) / chunkBytes }

    /// 24-byte nonce for chunk `idx`: the random prefix, then the index.
    public static func chunkNonce(prefix: Data, index: Int) -> Data {
        var out = prefix
        var be = UInt64(index).bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        return out
    }

    public static func ad(id: String, index: Int, total: Int) -> Data {
        Canonical.bytes(context: Ctx.blobAead, fields: [id, String(index), String(total)])
    }

    /// Each chunk upload is signed, including a hash of the body.
    public static func putSigningBytes(to: String, id: String, index: Int, total: Int, ts: Int64, bodyHash: String) -> Data {
        Canonical.bytes(context: Ctx.blobPut, fields: [to, id, String(index), String(total), String(ts), bodyHash])
    }

    /// A shared upload signs the readers too: nobody can add one on the way.
    public static func sharePutSigningBytes(to: String, id: String, index: Int, total: Int, ts: Int64, bodyHash: String, readers: [String]) -> Data {
        Canonical.bytes(context: Ctx.blobShare, fields: [to, id, String(index), String(total), String(ts), bodyHash, String(readers.count)] + readers)
    }

    /// The inbox owner (or, for a shared file, a reader) signs each download.
    public static func getSigningBytes(inbox: String, id: String, index: Int, ts: Int64, nonce: String) -> Data {
        Canonical.bytes(context: Ctx.blobGet, fields: [inbox, id, String(index), String(ts), nonce])
    }

    /// Which chunks a reader was given, as bits (a file has at most 7).
    public static func chunkMaskAll(total: Int) -> Int { (1 << total) - 1 }
    public static func chunkMaskAdd(_ mask: Int, _ index: Int) -> Int { mask | (1 << index) }
    public static func readersDone(masks: [Int], total: Int) -> Bool {
        let all = chunkMaskAll(total: total)
        return masks.allSatisfy { ($0 & all) == all }
    }
}
