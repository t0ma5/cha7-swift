// The upload of a file, chunk by chunk.
//
// The web client puts every chunk of a file to the recipient's inbox itself
// (`uploadChunks`, media.ts:187) and then sends the message that announces it.
// The order is the rule: a message that arrives before its bytes is a message
// with a photo that never loads.
//
// The upload is idempotent — the server keeps the chunk it has — so a retry
// after a crash is free, and a retry after a half-finished upload continues
// from the chunk that was refused.
//
// The network is not here: the caller says how one chunk goes up, and this
// says how many chunks there are and in what order they go. The bytes are
// sealed with `MediaFile.seal`, which is the web's `encryptChunks`.

import Foundation

public enum BlobUpload {
    /// The hash of a chunk, the way the server checks it: base64url of the
    /// SHA-256 of the chunk's bytes.
    public static func bodyHash(_ chunk: Data) -> String {
        Base64URL.encode(Kdf.sha256(chunk))
    }

    /// Puts every chunk of a file, oldest first, and stops at the first chunk
    /// the server refused.
    ///
    /// `put` is called once per chunk and answers nil when the chunk is there
    /// (the web's `uploadChunks` answers the same way: 202 is the only good
    /// answer).
    public static func upload(chunks: [Data],
                              put: @Sendable (_ index: Int, _ chunk: Data, _ hash: String) async -> SendError?) async -> SendError? {
        for (index, chunk) in chunks.enumerated() {
            if let error = await put(index, chunk, bodyHash(chunk)) { return error }
        }
        return nil
    }
}
