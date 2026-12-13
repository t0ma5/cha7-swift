// The parity harness for the ID3 tags.
//
// It runs the web client's own stripId3 (the real file, `lib/media.ts`)
// inside node, and compares it with the core's port (Cha7Core/Id3.swift)
// over the same list of cases.
//
// The web's file carries imports that are not needed here (its numbers, its
// crypto), so the harness cuts out of the real file the three pieces it
// does need (the list of mimes, the one that normalises the type and the one
// that strips the tags) and evaluates them as they are.
//
// The web client lives in its own repository; point this harness at a
// checkout of it (CHA7_WEB_REPO), and run it from this repository's root:
//
//   CHA7_WEB_REPO=../cha7 swiftc -o .build-c/id3-parity \
//     Sources/Cha7Core/Id3.swift Sources/Cha7Core/Protocol.swift \
//     scripts/id3-parity/main.swift
//   .build-c/id3-parity            # compares
//   .build-c/id3-parity --write    # writes the web's vectors
import Foundation

// The web client's checkout: the authority for these rules.
let repo = ProcessInfo.processInfo.environment["CHA7_WEB_REPO"] ?? "../cha7"
let mediaFile = "\(repo)/web/src/lib/media.ts"
let payloadFile = "\(repo)/shared/src/payload.ts"
// The vectors, written in this repository (from its root).
let outPath = "Tests/Cha7CoreTests/Id3Vectors.json"
let write = CommandLine.arguments.contains("--write")

// ---------- the cases ----------

struct Case: Codable {
    let mime: String
    let bytes: String   // hex
}

/// The bytes, in hex.
func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

/// The bytes, from hex.
func unhex(_ text: String) -> Data {
    var out = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
        if let byte = UInt8(text[index..<next], radix: 16) { out.append(byte) }
        index = next
    }
    return out
}

/// An ID3v2 header: "ID3", version, flags, and a syncsafe size.
func id3v2(_ size: Int, footer: Bool) -> Data {
    var out = Data([0x49, 0x44, 0x33, 0x03, 0x00, footer ? 0x10 : 0x00])
    var s = size
    out.append(UInt8((s >> 21) & 0x7f))
    out.append(UInt8((s >> 14) & 0x7f))
    out.append(UInt8((s >> 7) & 0x7f))
    out.append(UInt8(s & 0x7f))
    return out
}

/// The 128 bytes of an ID3v1 block, with "TAG" at its start.
func id3v1() -> Data {
    var out = Data([0x54, 0x41, 0x47])
    out.append(contentsOf: [UInt8](repeating: 0x20, count: 125))
    return out
}

/// A fixed draw, so the list is the same every time.
struct LCG {
    var state: UInt64
    mutating func next(_ upTo: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(upTo))
    }
}

var lcg = LCG(state: 20261207)
var cases: [Case] = []

let mimes = ["audio/mpeg", "audio/mp3", "audio/x-m4a", "audio/mp4", "audio/wav", "audio/ogg",
             "audio/webm;codecs=opus", "audio/flac", "video/mp4", "application/octet-stream", ""]

// The plain files: nothing to remove.
for _ in 0..<40 {
    let count = lcg.next(400)
    let bytes = Data((0..<count).map { _ in UInt8(lcg.next(256)) })
    cases.append(Case(mime: mimes[lcg.next(mimes.count)], bytes: hex(bytes)))
}

// With an ID3v2 block, of every size (and with the footer).
for _ in 0..<120 {
    let size = lcg.next(300)
    let footer = lcg.next(2) == 0
    var bytes = id3v2(size, footer: footer)
    bytes.append(contentsOf: (0..<lcg.next(300)).map { _ in UInt8(lcg.next(256)) })
    cases.append(Case(mime: mimes[lcg.next(mimes.count)], bytes: hex(bytes)))
}

// With two ID3v2 blocks (the web reads them in a loop).
for _ in 0..<40 {
    var bytes = id3v2(lcg.next(200), footer: lcg.next(2) == 0)
    bytes.append(contentsOf: (0..<lcg.next(100)).map { _ in UInt8(lcg.next(256)) })
    bytes.append(id3v2(lcg.next(200), footer: lcg.next(2) == 0))
    bytes.append(contentsOf: (0..<lcg.next(100)).map { _ in UInt8(lcg.next(256)) })
    cases.append(Case(mime: mimes[lcg.next(mimes.count)], bytes: hex(bytes)))
}

// With the ID3v1 block at the end.
for _ in 0..<60 {
    var bytes = Data((0..<lcg.next(400)).map { _ in UInt8(lcg.next(256)) })
    bytes.append(id3v1())
    cases.append(Case(mime: mimes[lcg.next(mimes.count)], bytes: hex(bytes)))
}

// With both, and with the corners: the shortest file that still has a
// header, one whose size says more than it has, and the empty one.
for _ in 0..<60 {
    var bytes = id3v2(lcg.next(200), footer: lcg.next(2) == 0)
    bytes.append(contentsOf: (0..<lcg.next(200)).map { _ in UInt8(lcg.next(256)) })
    bytes.append(id3v1())
    cases.append(Case(mime: mimes[lcg.next(mimes.count)], bytes: hex(bytes)))
}
for count in [0, 1, 9, 10, 11, 127, 128, 129, 138, 139] {
    cases.append(Case(mime: "audio/mpeg", bytes: hex(Data([UInt8](repeating: 0x41, count: count)))))
    var withTag = Data([UInt8](repeating: 0x41, count: count))
    withTag.append(id3v1())
    cases.append(Case(mime: "audio/mpeg", bytes: hex(withTag)))
}

// ---------- the web ----------

/// The web's own answers: its file, run by node, over the same cases.
func webAnswers() -> [String] {
    let encoder = JSONEncoder()
    let data = try! encoder.encode(cases)
    let casesPath = NSTemporaryDirectory() + "cha7-id3-cases.json"
    try! data.write(to: URL(fileURLWithPath: casesPath))

    let driver = """
    const m = require('node:module');
    const fs = require('fs');
    const vm = require('node:vm');
    const strip = (src) => m.stripTypeScriptTypes(fs.readFileSync(src, 'utf8'));
    const media = strip(process.argv[2]);
    const payload = strip(process.argv[3]);

    // The pieces of the web's own files, cut as they are.
    function cut(src, from, to) {
      const i = src.indexOf(from);
      if (i < 0) throw new Error('no: ' + from);
      const j = src.indexOf(to, i + from.length);
      if (j < 0) throw new Error('no end: ' + from);
      return src.slice(i, j + to.length);
    }
    const mimes = cut(payload, 'export const AUDIO_MIMES', ']');
    const isAudio = cut(media, 'export const isAudioMime', ';');
    const normalize = cut(media, 'export function normalizeAudioMime', '\\n}');
    const stripId3 = cut(media, 'export async function stripId3', '\\n}');

    // The vm has no modules: the 'export' goes.
    const pieces = [mimes, isAudio, normalize, stripId3].map((s) => s.replace(/^export /gm, ''));

    const ctx = { console, Blob, Uint8Array, ArrayBuffer };
    vm.createContext(ctx);
    vm.runInContext(pieces.join('\\n'), ctx);
    const api = vm.runInContext('({ stripId3 })', ctx);

    const cases = JSON.parse(fs.readFileSync(process.argv[4], 'utf8'));
    (async () => {
      const out = [];
      for (const c of cases) {
        const bytes = Buffer.from(c.bytes, 'hex');
        const blob = new Blob([bytes], { type: c.mime });
        const stripped = await api.stripId3(blob);
        const buf = Buffer.from(await stripped.arrayBuffer());
        out.push(buf.toString('hex'));
      }
      process.stdout.write(JSON.stringify(out));
    })();
    """
    let driverPath = NSTemporaryDirectory() + "cha7-id3-driver.js"
    try! driver.write(toFile: driverPath, atomically: true, encoding: .utf8)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["node", driverPath, mediaFile, payloadFile, casesPath]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try! p.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let json = String(data: out, encoding: .utf8) ?? "[]"
    let parsed = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String]
    return parsed
}

// ---------- el port ----------

/// The port's answers, over the same cases.
func ourAnswers() -> [String] {
    cases.map { hex(Id3.strip(unhex($0.bytes), mime: $0.mime)) }
}

// ---------- the comparison ----------

let web = webAnswers()
let ours = ourAnswers()
var bad = 0
for i in 0..<cases.count {
    if web[i] != ours[i] {
        bad += 1
        if bad <= 10 {
            print("MAL mime=\(cases[i].mime) in=\(cases[i].bytes.prefix(80)) web=\(web[i].prefix(60)) port=\(ours[i].prefix(60))")
        }
    }
}
print(bad == 0 ? "Todo igual (\(cases.count) casos)." : "\(bad) caso(s) distinto(s) de \(cases.count).")

// ---------- los vectores ----------

if write {
    // The web's answers, frozen: the test compares the port with them.
    var vectors: [[String: Any]] = []
    for (i, c) in cases.enumerated() {
        vectors.append(["mime": c.mime, "bytes": c.bytes, "answer": web[i]])
    }
    let data = try! JSONSerialization.data(withJSONObject: vectors, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: outPath))
    print("Vectores escritos en \(outPath).")
}
exit(bad == 0 ? 0 : 1)
