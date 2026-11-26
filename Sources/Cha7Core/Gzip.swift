// gzip: the compression the device link's bundle travels in.
//
// The web client gzips the bundle when the browser can (`CompressionStream`)
// and sends it plain when it cannot; the reader takes both. Unzipping is the
// system's zlib (the SDK ships it with a module map, so `import zlib` is
// enough), and the wrapper is RFC 1952's: a header, the deflate stream, and
// a trailer.
//
// The limit is what the web client's `gunzip` has (MAX_UNPACKED): a bundle
// that claims to be a gigabyte is not one, and reading it would be the
// attack.

import Foundation
import zlib

public enum Gzip {
    /// How much a bundle may unpack to (the web client's MAX_UNPACKED).
    public static let maxUnpacked = 64 * 1024 * 1024

    /// The bytes of a gzip stream, uncompressed. nil when the stream is
    /// damaged or claims to be bigger than the limit.
    public static func inflate(_ data: Data, limit: Int = Gzip.maxUnpacked) -> Data? {
        var stream = z_stream()
        // 15 + 32: the deflate window, plus the gzip wrapper (32).
        let started = ZLIB_VERSION.withCString { version in
            inflateInit2_(&stream, 15 + 32, version, Int32(MemoryLayout<z_stream>.size))
        }
        guard started == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var out = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)

        let result: Bool = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(raw.count)
            repeat {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { bp -> Int32 in
                    stream.next_out = bp.baseAddress
                    stream.avail_out = uInt(chunk)
                    let s = zlib.inflate(&stream, Z_NO_FLUSH)
                    if s == Z_OK || s == Z_STREAM_END {
                        out.append(contentsOf: bp[0..<(chunk - Int(stream.avail_out))])
                    }
                    return s
                }
                if out.count > limit { return false }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return false }
            } while stream.avail_in > 0
            return true
        }
        return result ? out : nil
    }
}
