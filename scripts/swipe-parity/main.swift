// The parity harness for the swipe.
//
// It runs the web client's own swipe.ts (the real file) inside node, and
// compares it with the core's port (Cha7Core/Swipe.swift) over the same
// list of cases. No WebKit is needed here: the swipe rules are pure
// functions, with no DOM.
//
// The web decides: if the two disagree, the port is the one that is wrong.
//
// The web client lives in its own repository; point this harness at a
// checkout of it (CHA7_WEB_REPO), and run it from this repository's root:
//
//   CHA7_WEB_REPO=../cha7 swiftc -o .build-c/swipe-parity \
//     Sources/Cha7Core/Swipe.swift scripts/swipe-parity/main.swift
//   .build-c/swipe-parity            # compares
//   .build-c/swipe-parity --write    # writes the web's vectors
import Foundation

// The web client's checkout: the authority for these rules.
let repo = ProcessInfo.processInfo.environment["CHA7_WEB_REPO"] ?? "../cha7"
let webFile = "\(repo)/web/src/lib/swipe.ts"
// The vectors, written in this repository (from its root).
let outPath = "Tests/Cha7CoreTests/SwipeVectors.json"
let write = CommandLine.arguments.contains("--write")

// ---------- the cases ----------

/// The distances that matter: under the slop, on it, and over it.
let distances: [Double] = [-200, -120, -105, -104, -103, -56, -55, -8, -7, 0, 7, 8, 55, 56, 103, 104, 105, 120, 200]

struct Case: Codable {
    let kind: String
    let dx: Double?
    let dy: Double?
    let ctx: Swipe.Allowed?
    let action: String?
    let pointer: String?
    let selecting: Bool?
    let allowed: Swipe.DblAllowed?
    let onText: Bool?
}

var cases: [Case] = []

for dx in distances {
    for dy in distances {
        cases.append(Case(kind: "axis", dx: dx, dy: dy, ctx: nil, action: nil, pointer: nil,
                          selecting: nil, allowed: nil, onText: nil))
    }
}

for out in [true, false] {
    for deleted in [true, false] {
        for canEdit in [true, false] {
            for canReply in [true, false] {
                let ctx = Swipe.Allowed(out: out, deleted: deleted, canEdit: canEdit, canReply: canReply)
                for dx in distances {
                    cases.append(Case(kind: "action", dx: dx, dy: nil, ctx: ctx, action: nil,
                                      pointer: nil, selecting: nil, allowed: nil, onText: nil))
                }
            }
        }
    }
}

for dx in distances {
    for action in Swipe.Action.allCases {
        cases.append(Case(kind: "armed", dx: dx, dy: nil, ctx: nil, action: action.rawValue,
                          pointer: nil, selecting: nil, allowed: nil, onText: nil))
        cases.append(Case(kind: "clamp", dx: dx, dy: nil, ctx: nil, action: action.rawValue,
                          pointer: nil, selecting: nil, allowed: nil, onText: nil))
    }
    cases.append(Case(kind: "armed", dx: dx, dy: nil, ctx: nil, action: nil,
                      pointer: nil, selecting: nil, allowed: nil, onText: nil))
}

for action in Swipe.Action.allCases {
    cases.append(Case(kind: "threshold", dx: nil, dy: nil, ctx: nil, action: action.rawValue,
                      pointer: nil, selecting: nil, allowed: nil, onText: nil))
}

for pointer in ["mouse", "touch", "pen"] {
    for selecting in [true, false] {
        for deleted in [true, false] {
            for canReply in [true, false] {
                for onText in [true, false] {
                    let allowed = Swipe.DblAllowed(deleted: deleted, canReply: canReply)
                    cases.append(Case(kind: "dbl", dx: nil, dy: nil, ctx: nil, action: nil,
                                      pointer: pointer, selecting: selecting, allowed: allowed,
                                      onText: onText))
                }
            }
        }
    }
}

// ---------- the web ----------

/// The web's own answers: its file, run by node, over the same cases.
func webAnswers() -> [Any] {
    let encoder = JSONEncoder()
    let data = try! encoder.encode(cases)
    let casesPath = NSTemporaryDirectory() + "cha7-swipe-cases.json"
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
      '({ swipeAxis, swipeAction, swipeThreshold, swipeArmed, swipeClamp, dblReply })', ctx);
    const cases = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
    const out = cases.map(c => {
      switch (c.kind) {
        case 'axis': return api.swipeAxis(c.dx, c.dy);
        case 'action': return api.swipeAction(c.dx, c.ctx);
        case 'armed': return api.swipeArmed(c.dx, c.action === undefined ? null : c.action);
        case 'clamp': return api.swipeClamp(c.dx, c.action);
        case 'threshold': return api.swipeThreshold(c.action);
        case 'dbl': return api.dblReply(c.pointer, c.selecting, c.allowed, c.onText);
      }
    });
    process.stdout.write(JSON.stringify(out));
    """
    let driverPath = NSTemporaryDirectory() + "cha7-swipe-driver.js"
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

/// The port's answers, over the same cases.
func ourAnswers() -> [Any] {
    cases.map { c in
        switch c.kind {
        case "axis": return Swipe.axis(dx: c.dx ?? 0, dy: c.dy ?? 0)
        case "action": return Swipe.action(dx: c.dx ?? 0, ctx: c.ctx!).map { $0.rawValue } as Any
        case "armed": return Swipe.armed(dx: c.dx ?? 0, action: c.action.flatMap { Swipe.Action(rawValue: $0) })
        case "clamp": return Swipe.clamp(dx: c.dx ?? 0, action: Swipe.Action(rawValue: c.action!)!)
        case "threshold": return Swipe.threshold(Swipe.Action(rawValue: c.action!)!)
        case "dbl": return Swipe.dblReply(pointer: c.pointer!, selecting: c.selecting!,
                                         allowed: c.allowed!, onText: c.onText!)
        default: return "?"
        }
    }
}

// ---------- the comparison ----------

let web = webAnswers()
let ours = ourAnswers()
var bad = 0
for (i, c) in cases.enumerated() {
    let a = web[i]
    let b = ours[i]
    let same: Bool
    if let x = a as? Bool, let y = b as? Bool { same = x == y }
    else if let x = a as? String?, let y = b as? String? { same = x == y }
    else if let x = a as? NSNull, b is NSNull { same = true }
    else if let x = a as? Double, let y = b as? Double { same = x == y }
    else if let x = a as? Int, let y = b as? Int { same = x == y }
    else { same = false }
    if !same {
        bad += 1
        if bad <= 20 {
            print("MAL \(c.kind) \(c.dx.map { "\($0)" } ?? "") \(c.dy.map { "\($0)" } ?? "") "
                  + "web=\(a) port=\(b)")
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
        if let dx = c.dx { row["dx"] = dx }
        if let dy = c.dy { row["dy"] = dy }
        if let out = c.ctx?.out { row["out"] = out }
        if let deleted = c.ctx?.deleted ?? c.allowed?.deleted { row["deleted"] = deleted }
        if let canEdit = c.ctx?.canEdit { row["canEdit"] = canEdit }
        if let canReply = c.ctx?.canReply ?? c.allowed?.canReply { row["canReply"] = canReply }
        if let action = c.action { row["action"] = action }
        if let pointer = c.pointer { row["pointer"] = pointer }
        if let selecting = c.selecting { row["selecting"] = selecting }
        if let onText = c.onText { row["onText"] = onText }
        vectors.append(row)
    }
    let data = try! JSONSerialization.data(withJSONObject: vectors, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: outPath))
    print("Vectores escritos en \(outPath).")
}
exit(bad == 0 ? 0 : 1)
