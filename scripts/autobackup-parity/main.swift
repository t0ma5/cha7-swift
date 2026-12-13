// The parity harness for the automatic backup.
//
// It runs the web client's own autobackup.ts (the real file) inside node,
// and compares it with the core's port (Cha7Core/AutoBackup.swift) over the
// same list of cases. No WebKit is needed here: the rules are pure
// functions, with no DOM.
//
// The web decides: if the two disagree, the port is the one that is wrong.
//
// The web client lives in its own repository; point this harness at a
// checkout of it (CHA7_WEB_REPO), and run it from this repository's root:
//
//   CHA7_WEB_REPO=../cha7 swiftc -o .build-c/autobackup-parity \
//     Sources/Cha7Core/AutoBackup.swift scripts/autobackup-parity/main.swift
//   .build-c/autobackup-parity            # compares
//   .build-c/autobackup-parity --write    # writes the web's vectors
import Foundation

// The web client's checkout: the authority for these rules.
let repo = ProcessInfo.processInfo.environment["CHA7_WEB_REPO"] ?? "../cha7"
let webFile = "\(repo)/web/src/lib/autobackup.ts"
// The vectors, written in this repository (from its root).
let outPath = "Tests/Cha7CoreTests/AutoBackupVectors.json"
let write = CommandLine.arguments.contains("--write")

// ---------- the cases ----------

/// One case: what was asked and what the web answered.
struct Case: Codable {
    let kind: String
    let every: String?
    let last: Double?
    let backedUpAt: Double?
    let errorAt: Double?
    let now: Double?
    let at: Double?
    let name: String?
    let names: [String]?
}

var cases: [Case] = []
let now = 1_800_000_000_000.0

for every in ["day", "week"] {
    for last in [nil, now - 3_600_000, now - 25 * 3_600_000, now - 8 * 86_400_000,
                 now + 7_200_000, now - 400 * 86_400_000] as [Double?] {
        for backedUpAt in [nil, now - 1_000] as [Double?] {
            for n in [now, now + 90_000] {
                cases.append(Case(kind: "due", every: every, last: last, backedUpAt: backedUpAt,
                                  errorAt: nil, now: n, at: nil, name: nil, names: nil))
            }
        }
    }
}

for errorAt in [nil, now - 1_800_000, now - 7_200_000, now + 3_600_000, 0] as [Double?] {
    for n in [now, now + 90_000] {
        cases.append(Case(kind: "retry", every: nil, last: nil, backedUpAt: nil,
                          errorAt: errorAt, now: n, at: nil, name: nil, names: nil))
    }
}

// A day and a time, in the local zone: the name is the local date.
for at in [0.0, 86_400_000.0, 1_700_000_000_000.0, 1_767_225_600_000.0,
           1_735_689_600_000.0, 951_782_400_000.0, 1_609_459_200_000.0,
           1_735_689_599_999.0, 1_735_689_600_001.0] {
    cases.append(Case(kind: "name", every: nil, last: nil, backedUpAt: nil, errorAt: nil,
                      now: nil, at: at, name: nil, names: nil))
}

for name in ["cha7-auto-backup-2026-11-28.json", "cha7-auto-backup-2026-1-28.json",
             "cha7-auto-backup-2026-11-28.JSON", "cha7-auto-backup-2026-11-28.txt",
             "cha7-backup-2026-11-28.json", "cha7-auto-backup-20261128.json",
             "cha7-auto-backup-2026-11-28.json.bak", "CHA7-auto-backup-2026-11-28.json",
             "cha7-auto-backup-2026-13-28.json", "cha7-auto-backup-2026-11-28x.json",
             "cha7-auto-backup-.json", "cha7-auto-backup-2026-11-28.json "] {
    cases.append(Case(kind: "isName", every: nil, last: nil, backedUpAt: nil, errorAt: nil,
                      now: nil, at: nil, name: name, names: nil))
}

for names in [["cha7-auto-backup-2026-11-28.json", "cha7-auto-backup-2026-11-29.json",
               "cha7-auto-backup-2026-11-30.json", "cha7-auto-backup-2026-12-01.json",
               "cha7-auto-backup-2026-12-02.json"],
              ["cha7-auto-backup-2026-01-01.json"],
              [],
              ["not-mine.json", "cha7-auto-backup-2026-01-01.json", "other.txt",
               "cha7-auto-backup-2026-01-02.json"],
              ["cha7-auto-backup-2026-01-01.json", "cha7-auto-backup-2026-01-01.json",
               "cha7-auto-backup-2026-01-02.json"]] {
    cases.append(Case(kind: "prune", every: nil, last: nil, backedUpAt: nil, errorAt: nil,
                      now: nil, at: nil, name: nil, names: names))
}

for (at, n) in [(now, now), (now - 86_400_000, now), (now - 5 * 86_400_000, now),
                 (now - 30 * 86_400_000, now), (now + 86_400_000, now),
                 (1_700_000_000_000.0, 1_700_086_400_000.0),
                 (1_700_000_000_000.0, 1_700_086_399_000.0)] {
    cases.append(Case(kind: "ago", every: nil, last: nil, backedUpAt: nil, errorAt: nil,
                      now: n, at: at, name: nil, names: nil))
}

// ---------- the web ----------

/// The web's own answers: its file, run by node, over the same cases.
func webAnswers() -> [Any] {
    let data = try! JSONEncoder().encode(cases)
    let casesPath = NSTemporaryDirectory() + "cha7-autobackup-cases.json"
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
      '({ autoBackupDue, autoBackupMayRetry, autoBackupName, isAutoBackupName, autoBackupPrune, agoText })',
      ctx);
    const cases = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
    const out = cases.map(c => {
      switch (c.kind) {
        case 'due': return api.autoBackupDue({ every: c.every, last: c.last ?? undefined }, c.now, c.backedUpAt ?? null);
        case 'retry': return api.autoBackupMayRetry({ errorAt: c.errorAt ?? undefined }, c.now);
        case 'name': return api.autoBackupName(c.at);
        case 'isName': return api.isAutoBackupName(c.name);
        case 'prune': return api.autoBackupPrune(c.names);
        case 'ago': return api.agoText(c.at, c.now);
      }
    });
    process.stdout.write(JSON.stringify(out));
    """
    let driverPath = NSTemporaryDirectory() + "cha7-autobackup-driver.js"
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
    return try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [Any]
}

// ---------- el port ----------

/// The port's answers, over the same cases.
func ourAnswers() -> [Any] {
    cases.map { c in
        switch c.kind {
        case "due":
            return AutoBackup.due(every: AutoBackup.Every(rawValue: c.every!)!,
                                  last: c.last, now: c.now!,
                                  backedUpAt: c.backedUpAt)
        case "retry":
            return AutoBackup.mayRetry(errorAt: c.errorAt, now: c.now!)
        case "name":
            return AutoBackup.name(at: Date(timeIntervalSince1970: c.at! / 1000))
        case "isName":
            return AutoBackup.isAutoBackupName(c.name!)
        case "prune":
            return AutoBackup.prune(names: c.names!)
        case "ago":
            return AutoBackup.agoText(at: Date(timeIntervalSince1970: c.at! / 1000),
                                       now: Date(timeIntervalSince1970: c.now! / 1000))
        default:
            return "?"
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
    var same = false
    if let x = a as? Bool, let y = b as? Bool { same = x == y }
    else if let x = a as? String, let y = b as? String { same = x == y }
    else if let x = a as? [String], let y = b as? [String] { same = x == y }
    if !same {
        bad += 1
        if bad <= 20 {
            print("MAL \(c.kind) web=\(a) port=\(b)")
        }
    }
}
print(bad == 0 ? "Todo igual (\(cases.count) casos)." : "\(bad) caso(s) distinto(s) de \(cases.count).")

// ---------- los vectores ----------

if write {
    var vectors: [[String: Any]] = []
    for (i, c) in cases.enumerated() {
        var row: [String: Any] = ["kind": c.kind, "answer": web[i]]
        if let every = c.every { row["every"] = every }
        if let last = c.last { row["last"] = last }
        if let backedUpAt = c.backedUpAt { row["backedUpAt"] = backedUpAt }
        if let errorAt = c.errorAt { row["errorAt"] = errorAt }
        if let n = c.now { row["now"] = n }
        if let at = c.at { row["at"] = at }
        if let name = c.name { row["name"] = name }
        if let names = c.names { row["names"] = names }
        vectors.append(row)
    }
    let data = try! JSONSerialization.data(withJSONObject: vectors, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: outPath))
    print("Vectores escritos en \(outPath).")
}
exit(bad == 0 ? 0 : 1)
