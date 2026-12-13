// The parity harness for the video plan.
//
// It runs the web client's own videoplan.ts (the real file) inside node, and
// compares it with the core's port (Cha7Core/VideoPlan.swift) over the same
// list of cases. No WebKit is needed here: the plan's rules are pure
// functions, with no DOM.
//
// The web decides: if the two disagree, the port is the one that is wrong.
//
// The web client lives in its own repository; point this harness at a
// checkout of it (CHA7_WEB_REPO), and run it from this repository's root:
//
//   CHA7_WEB_REPO=../cha7 swiftc -o .build-c/videoplan-parity \
//     Sources/Cha7Core/VideoPlan.swift scripts/videoplan-parity/main.swift
//   .build-c/videoplan-parity            # compares
//   .build-c/videoplan-parity --write    # writes the web's vectors
import Foundation

// The web client's checkout: the authority for these rules.
let repo = ProcessInfo.processInfo.environment["CHA7_WEB_REPO"] ?? "../cha7"
let webFile = "\(repo)/web/src/lib/videoplan.ts"
// The vectors, written in this repository (from its root).
let outPath = "Tests/Cha7CoreTests/VideoPlanVectors.json"
let write = CommandLine.arguments.contains("--write")

// ---------- the cases ----------

struct Case: Codable {
    let kind: String
    let dur: Double?
    let w: Int?
    let h: Int?
    let hasAudio: Bool?
    let maxBytes: Int?
    let srcBytes: Int?
    let fps: Double?
    let scale: Double?
    let tier: Int?
    let s: Int?
    let type: String?
    let name: String?
}

/// The values the cases are made of.
let durs: [Double] = [0, 0.5, 1, 5, 30, 59, 60, 120, 300, 599, 600, 601, 1200]
let sides: [Int] = [0, 1, 2, 3, 16, 320, 640, 720, 854, 1080, 1280, 1920, 3840]
let limits: [Int] = [1, 100, 1024, 100_000, 1_000_000, 5_000_000, 25 * 1024 * 1024]
let sources: [Int?] = [nil, 0, 1, 1000, 1_000_000, 20_000_000, 50_000_000]
let fpses: [Double?] = [nil, 0.5, 1, 2, 24, 25, 29.97, 30, 60]
let scales: [Double] = [1, 0.9, 0.5, 0.1, 0.05]
let texts: [Int] = [0, 1, 4, 5, 7, 59, 60, 61, 119, 120, 121, 600]
let types: [String] = ["", "video/mp4", "video/webm", "audio/mpeg", "image/png"]
let names: [String] = ["", "clip.mp4", "clip.MOV", "clip.webm", "clip.mkv", "clip.3gp", "song.mp3", "photo.jpg"]

var cases: [Case] = []

func add(_ kind: String, dur: Double? = nil, w: Int? = nil, h: Int? = nil, hasAudio: Bool? = nil,
         maxBytes: Int? = nil, srcBytes: Int? = nil, fps: Double? = nil, scale: Double? = nil,
         tier: Int? = nil, s: Int? = nil, type: String? = nil, name: String? = nil) {
    cases.append(Case(kind: kind, dur: dur, w: w, h: h, hasAudio: hasAudio, maxBytes: maxBytes,
                      srcBytes: srcBytes, fps: fps, scale: scale, tier: tier, s: s,
                      type: type, name: name))
}

// The hand-picked ones: the corners of the rules.
for dur in durs {
    for hasAudio in [true, false] {
        add("plan", dur: dur, w: 1280, h: 720, hasAudio: hasAudio, maxBytes: 25 * 1024 * 1024,
            srcBytes: 5_000_000, fps: 30, scale: 1)
    }
}
for w in sides {
    for h in sides {
        add("plan", dur: 30, w: w, h: h, hasAudio: true, maxBytes: 5_000_000,
            srcBytes: 2_000_000, fps: 30, scale: 1)
    }
}
for limit in limits {
    for hasAudio in [true, false] {
        add("fits", hasAudio: hasAudio, maxBytes: limit)
    }
}
for tier in 0..<VideoPlan.tiers.count {
    for w in sides {
        for h in sides {
            add("fit", w: w, h: h, tier: tier)
        }
    }
}
for s in texts {
    add("text", s: s)
}
for type in types {
    for name in names {
        add("video", type: type, name: name)
    }
}

// And the mixed ones: a fixed draw, so the list is the same every time.
struct LCG {
    var state: UInt64
    mutating func next(_ upTo: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(upTo))
    }
}
var lcg = LCG(state: 20261207)
for _ in 0..<4000 {
    let dur = durs[lcg.next(durs.count)]
    let w = sides[lcg.next(sides.count)]
    let h = sides[lcg.next(sides.count)]
    let hasAudio = lcg.next(2) == 0
    let maxBytes = limits[lcg.next(limits.count)]
    let srcBytes = sources[lcg.next(sources.count)]
    let fps = fpses[lcg.next(fpses.count)]
    let scale = scales[lcg.next(scales.count)]
    add("plan", dur: dur, w: w, h: h, hasAudio: hasAudio, maxBytes: maxBytes,
        srcBytes: srcBytes, fps: fps, scale: scale)
}

// ---------- the web ----------

/// The web's own answers: its file, run by node, over the same cases.
func webAnswers() -> [Any] {
    let encoder = JSONEncoder()
    let data = try! encoder.encode(cases)
    let casesPath = NSTemporaryDirectory() + "cha7-videoplan-cases.json"
    try! data.write(to: URL(fileURLWithPath: casesPath))

    let driver = """
    const m = require('node:module');
    const fs = require('fs');
    const vm = require('node:vm');
    const src = m.stripTypeScriptTypes(fs.readFileSync(process.argv[2], 'utf8'))
      .replace(/export\\s+(function|const|let|class)\\s/g, '$1 ');
    const ctx = { console };
    vm.createContext(ctx);
    vm.runInContext(src, ctx);
    const api = vm.runInContext(
      '({ planVideo, fitSize, videoSecondsThatFit, secondsText, looksLikeVideo, VIDEO_TIERS })', ctx);
    const cases = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
    const out = cases.map(c => {
      switch (c.kind) {
        case 'plan': return api.planVideo({ dur: c.dur, w: c.w, h: c.h, hasAudio: c.hasAudio,
            maxBytes: c.maxBytes, srcBytes: c.srcBytes === undefined ? undefined : c.srcBytes,
            fps: c.fps === undefined ? undefined : c.fps, scale: c.scale === undefined ? undefined : c.scale });
        case 'fit': return api.fitSize(c.w, c.h, api.VIDEO_TIERS[c.tier]);
        case 'fits': return api.videoSecondsThatFit(c.maxBytes, c.hasAudio);
        case 'text': return api.secondsText(c.s);
        case 'video': return api.looksLikeVideo(c.type, c.name);
      }
    });
    process.stdout.write(JSON.stringify(out));
    """
    let driverPath = NSTemporaryDirectory() + "cha7-videoplan-driver.js"
    try! driver.write(toFile: driverPath, atomically: true, encoding: .utf8)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["node", driverPath, webFile, casesPath]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try! p.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let json = String(data: out, encoding: .utf8) ?? "[]"
    let parsed = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [Any]
    return parsed
}

// ---------- el port ----------

/// The port's answers, over the same cases, in the web's own shape.
func ourAnswers() -> [Any] {
    cases.map { c in
        switch c.kind {
        case "plan":
            let result = VideoPlan.plan(dur: c.dur ?? 0, w: c.w ?? 0, h: c.h ?? 0,
                                        hasAudio: c.hasAudio ?? false, maxBytes: c.maxBytes ?? 0,
                                        srcBytes: c.srcBytes, fps: c.fps, scale: c.scale ?? 1)
            switch result {
            case .ok(let plan):
                return ["ok": true, "plan": ["w": plan.w, "h": plan.h, "video": plan.video,
                                              "audio": plan.audio, "mono": plan.mono, "fps": plan.fps]]
            case .tooLong(let fits):
                return ["ok": false, "why": "too-long", "fits": fits]
            case .bad:
                return ["ok": false, "why": "bad"]
            }
        case "fit":
            let size = VideoPlan.fitSize(w: c.w ?? 0, h: c.h ?? 0, tier: VideoPlan.tiers[c.tier ?? 0])
            return ["w": size.w, "h": size.h]
        case "fits":
            return VideoPlan.videoSecondsThatFit(maxBytes: c.maxBytes ?? 0, hasAudio: c.hasAudio ?? false)
        case "text":
            return VideoPlan.secondsText(c.s ?? 0)
        case "video":
            return VideoPlan.looksLikeVideo(type: c.type ?? "", name: c.name ?? "")
        default:
            return "?"
        }
    }
}

// ---------- the comparison ----------

/// Two answers that mean the same: the numbers with a hair of slack (the
/// web rounds in halves and so does the port).
func same(_ a: Any?, _ b: Any?) -> Bool {
    if a is NSNull && b is NSNull { return true }
    if let x = a as? Bool, let y = b as? Bool { return x == y }
    if let x = a as? String, let y = b as? String { return x == y }
    if let x = a as? NSNumber, let y = b as? NSNumber {
        return abs(x.doubleValue - y.doubleValue) < 1e-9
    }
    if let x = a as? [String: Any], let y = b as? [String: Any] {
        guard x.count == y.count else { return false }
        for (key, value) in x {
            guard let other = y[key] else { return false }
            if !same(value, other) { return false }
        }
        return true
    }
    if let x = a as? [Any], let y = b as? [Any] {
        guard x.count == y.count else { return false }
        for i in 0..<x.count where !same(x[i], y[i]) { return false }
        return true
    }
    return false
}

let web = webAnswers()
let ours = ourAnswers()
var bad = 0
for (i, c) in cases.enumerated() {
    if !same(web[i], ours[i]) {
        bad += 1
        if bad <= 20 {
            let a = String(data: try! JSONSerialization.data(withJSONObject: web[i], options: [.sortedKeys]), encoding: .utf8)!
            let b = String(data: try! JSONSerialization.data(withJSONObject: ours[i], options: [.sortedKeys]), encoding: .utf8)!
            print("MAL \(c.kind) web=\(a) port=\(b)")
        }
    }
}
print(bad == 0 ? "Todo igual (\(cases.count) casos)." : "\(bad) caso(s) distinto(s) de \(cases.count).")

// ---------- los vectores ----------

if write {
    // The web's answers, frozen: the test compares the port with them.
    var vectors: [[String: Any]] = []
    for (i, c) in cases.enumerated() {
        var row: [String: Any] = ["kind": c.kind, "answer": web[i]]
        if let dur = c.dur { row["dur"] = dur }
        if let w = c.w { row["w"] = w }
        if let h = c.h { row["h"] = h }
        if let hasAudio = c.hasAudio { row["hasAudio"] = hasAudio }
        if let maxBytes = c.maxBytes { row["maxBytes"] = maxBytes }
        if let srcBytes = c.srcBytes { row["srcBytes"] = srcBytes }
        if let fps = c.fps { row["fps"] = fps }
        if let scale = c.scale { row["scale"] = scale }
        if let tier = c.tier { row["tier"] = tier }
        if let s = c.s { row["s"] = s }
        if let type = c.type { row["type"] = type }
        if let name = c.name { row["name"] = name }
        vectors.append(row)
    }
    let data = try! JSONSerialization.data(withJSONObject: vectors, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: outPath))
    print("Vectores escritos en \(outPath).")
}
exit(bad == 0 ? 0 : 1)
