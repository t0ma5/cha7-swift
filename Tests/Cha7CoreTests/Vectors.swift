// The reader for macos/Vectors/vectors.json: the file the web client writes
// with `npm run vectors`. Reading it as loose JSON (not Codable) is on purpose:
// the file is a table of fixtures, and a Codable model of it would be a second
// schema to keep in step.
//
// Path: $CHA7_VECTORS, else the repository layout next to this file. A build
// machine that puts the two somewhere else sets the variable.

import Foundation
@testable import Cha7Core

struct Vectors {
    let root: [String: Any]

    /// Loaded once. `[String: Any]` is not `Sendable`, and it does not need to
    /// be: this is read-only test data, parsed once and never written.
    nonisolated(unsafe) static let shared: Vectors = {
        var url: URL?
        if let custom = ProcessInfo.processInfo.environment["CHA7_VECTORS"] {
            url = URL(fileURLWithPath: custom)
        } else {
            let here = URL(fileURLWithPath: #filePath)
            url = here.deletingLastPathComponent()
                .deletingLastPathComponent()   // Tests
                .deletingLastPathComponent()   // macos
                .appendingPathComponent("Vectors/vectors.json")
        }
        guard let url, let data = try? Data(contentsOf: url) else {
            fatalError("vectors.json not found at \(url?.path ?? "?") — run `npm run vectors` in the repository root")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            fatalError("vectors.json is not a JSON object")
        }
        return Vectors(root: obj)
    }()

    var generated: [String: Any] { root["_generated"] as? [String: Any] ?? [:] }
    var constants: [String: Any] { root["constants"] as? [String: Any] ?? [:] }

    func rows(_ key: String) -> [[String: Any]] {
        guard let v = root[key] as? [[String: Any]] else { fatalError("vectors: \(key) is not a list of objects") }
        return v
    }

    func dict(_ key: String) -> [String: Any] {
        guard let v = root[key] as? [String: Any] else { fatalError("vectors: \(key) is not an object") }
        return v
    }

    // One accessor per kind of field; each of them stops the test on a shape
    // the file does not have, so a renamed field is never a silent skip.

    func string(_ row: [String: Any], _ field: String) -> String {
        guard let s = row[field] as? String else { fatalError("vectors: \(field) is not a string") }
        return s
    }

    func optionalString(_ row: [String: Any], _ field: String) -> String? {
        row[field] as? String
    }

    func int(_ row: [String: Any], _ field: String) -> Int {
        guard let n = row[field] as? NSNumber else { fatalError("vectors: \(field) is not a number") }
        return n.intValue
    }

    func int64(_ row: [String: Any], _ field: String) -> Int64 {
        guard let n = row[field] as? NSNumber else { fatalError("vectors: \(field) is not a number") }
        return n.int64Value
    }

    func bool(_ row: [String: Any], _ field: String) -> Bool {
        guard let b = row[field] as? Bool else { fatalError("vectors: \(field) is not a boolean") }
        return b
    }

    /// A nested object as JSONValue. `JSONSerialization` writes it, our own
    /// parser reads it: the vectors file is JSON, and going through text is
    /// how the app would meet the same object on the wire anyway.
    func json(_ row: [String: Any], _ field: String) -> JSONValue {
        guard let raw = row[field] else { fatalError("vectors: \(field) is missing") }
        let text = try! JSONSerialization.data(withJSONObject: raw)
        return try! JSONValue.parse(String(decoding: text, as: UTF8.self))
    }

    /// A hex field, as bytes.
    func hex(_ row: [String: Any], _ field: String) -> Data {
        guard let s = row[field] as? String, let d = Data(hex: s) else { fatalError("vectors: \(field) is not hex") }
        return d
    }

    /// A hex field that may be null (null means "the web client refused it").
    func optionalHex(_ row: [String: Any], _ field: String) -> Data? {
        if row[field] is NSNull { return nil }
        return hex(row, field)
    }

    func has(_ row: [String: Any], _ field: String) -> Bool {
        row[field] != nil && !(row[field] is NSNull)
    }

    func data(_ row: [String: Any], _ field: String) -> Data {
        guard let s = row[field] as? String, let d = Base64URL.decode(s) else { fatalError("vectors: \(field) is not base64url") }
        return d
    }
}
