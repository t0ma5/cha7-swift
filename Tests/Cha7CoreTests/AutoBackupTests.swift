// The automatic backup: the rules of the web's `lib/autobackup.ts`.
//
// The vectors in AutoBackupVectors.json are the web's own answers: the file
// scripts/autobackup-parity/main.swift runs the web's autobackup.ts
// inside node and compares it with this port, case by case. The JSON is what
// that comparison froze.

import XCTest
@testable import Cha7Core

final class AutoBackupTests: XCTestCase {
    /// One case: what was asked and what the web answered.
    private struct Vector: Decodable {
        let kind: String
        let every: String?
        let last: Double?
        let backedUpAt: Double?
        let errorAt: Double?
        let now: Double?
        let at: Double?
        let name: String?
        let names: [String]?
        /// The answer: a yes or a no, or a text.
        let answer: Answer
    }

    /// The answer of the web, in the two shapes it takes.
    private enum Answer: Decodable {
        case flag(Bool)
        case text(String)
        case list([String])

        init(from decoder: Decoder) throws {
            let box = try decoder.singleValueContainer()
            if let b = try? box.decode(Bool.self) { self = .flag(b); return }
            if let l = try? box.decode([String].self) { self = .list(l); return }
            self = .text(try box.decode(String.self))
        }

        var flag: Bool? {
            if case .flag(let b) = self { return b }
            return nil
        }

        var text: String? {
            if case .text(let s) = self { return s }
            return nil
        }

        /// The answer as a list of names.
        var list: [String]? {
            if case .list(let l) = self { return l }
            return nil
        }
    }

    /// The calendar the vectors are read in.
    ///
    /// The rule is the *local* date (the web's `getDate`, `getMonth` and
    /// `getFullYear`), so the answer depends on the timezone of the machine
    /// that made it. The vectors were made in Europe/Madrid, so that is the
    /// timezone this test compares in: the same answer everywhere, instead
    /// of one that depends on where the tests run.
    private static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Madrid") ?? TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    /// The frozen vectors, next to this file.
    private static let vectors: [Vector] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("AutoBackupVectors.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let out = try? JSONDecoder().decode([Vector].self, from: data) else {
            fatalError("AutoBackupVectors.json can not be read")
        }
        return out
    }()

    /// Every vector gives the same answer the web gives.
    func testTheVectorsAreTheWebsOwn() {
        XCTAssertFalse(Self.vectors.isEmpty, "the vectors were not read")
        var checked = 0
        for v in Self.vectors {
            switch v.kind {
            case "due":
                let every = AutoBackup.Every(rawValue: v.every!)!
                XCTAssertEqual(AutoBackup.due(every: every, last: v.last, now: v.now!,
                                       backedUpAt: v.backedUpAt),
                               v.answer.flag, "\(v.every!) \(v.last ?? -1)")
            case "retry":
                XCTAssertEqual(AutoBackup.mayRetry(errorAt: v.errorAt, now: v.now!),
                               v.answer.flag, "\(v.errorAt ?? -1)")
            case "name":
                XCTAssertEqual(AutoBackup.name(at: Date(timeIntervalSince1970: v.at! / 1000),
                                               calendar: Self.calendar),
                               v.answer.text, "\(v.at!)")
            case "isName":
                XCTAssertEqual(AutoBackup.isAutoBackupName(v.name!), v.answer.flag, v.name!)
            case "prune":
                XCTAssertEqual(AutoBackup.prune(names: v.names!), v.answer.list ?? [], "\(v.names!)")
            case "ago":
                XCTAssertEqual(AutoBackup.agoText(at: Date(timeIntervalSince1970: v.at! / 1000),
                                                    now: Date(timeIntervalSince1970: v.now! / 1000),
                                                    calendar: Self.calendar),
                               v.answer.text, "\(v.at!)")
            default:
                XCTFail("a kind of case the test does not know: \(v.kind)")
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 80, "the corpus is too small to be the web's")
    }

    /// A backup is due the first time, and then every day or every week.
    func testWhenOneIsDue() {
        let now = 1_800_000_000_000.0
        XCTAssertTrue(AutoBackup.due(every: .day, last: nil, now: now, backedUpAt: now))
        XCTAssertFalse(AutoBackup.due(every: .day, last: now - 3_600_000, now: now, backedUpAt: now))
        XCTAssertTrue(AutoBackup.due(every: .day, last: now - 25 * 3_600_000, now: now, backedUpAt: now))
        XCTAssertFalse(AutoBackup.due(every: .week, last: now - 3 * 86_400_000, now: now, backedUpAt: now))
        XCTAssertTrue(AutoBackup.due(every: .week, last: now - 8 * 86_400_000, now: now, backedUpAt: now))
        // The account's keys changed since the last one: the old file no
        // longer brings the account back, so one is due now.
        XCTAssertTrue(AutoBackup.due(every: .day, last: now - 3_600_000, now: now, backedUpAt: nil))
        // A clock that was set back counts as due.
        XCTAssertTrue(AutoBackup.due(every: .day, last: now + 7_200_000, now: now, backedUpAt: now))
    }

    /// A failed try is not hammered: the next one waits an hour.
    func testTheRetry() {
        let now = 1_800_000_000_000.0
        XCTAssertTrue(AutoBackup.mayRetry(errorAt: nil, now: now))
        XCTAssertFalse(AutoBackup.mayRetry(errorAt: now - 1_800_000, now: now))
        XCTAssertTrue(AutoBackup.mayRetry(errorAt: now - 7_200_000, now: now))
    }

    /// The file of a day, with the local date.
    func testTheName() {
        XCTAssertTrue(AutoBackup.isAutoBackupName("cha7-auto-backup-2026-11-28.json"))
        XCTAssertFalse(AutoBackup.isAutoBackupName("cha7-auto-backup-2026-1-28.json"))
        XCTAssertFalse(AutoBackup.isAutoBackupName("cha7-backup-2026-11-28.json"))
        XCTAssertFalse(AutoBackup.isAutoBackupName("not-a-backup.json"))
    }

    /// Only the files this feature named go, and only the old ones.
    func testThePruning() {
        let names = ["cha7-auto-backup-2026-01-01.json", "cha7-auto-backup-2026-01-02.json",
                     "cha7-auto-backup-2026-01-03.json", "cha7-auto-backup-2026-01-04.json",
                     "cha7-auto-backup-2026-01-05.json", "my-own-backup.json"]
        let gone = AutoBackup.prune(names: names)
        XCTAssertEqual(gone, ["cha7-auto-backup-2026-01-01.json"])
        XCTAssertFalse(gone.contains("my-own-backup.json"))
        // One file is always kept, even when the folder has one.
        XCTAssertEqual(AutoBackup.prune(names: ["cha7-auto-backup-2026-01-01.json"]), [])
    }

    /// The status line.
    func testTheWords() {
        let now = Date(timeIntervalSince1970: 1_800_000_000_000)
        XCTAssertEqual(AutoBackup.agoText(at: now, now: now), "today")
        XCTAssertEqual(AutoBackup.agoText(at: now.addingTimeInterval(-86_400), now: now), "yesterday")
        XCTAssertEqual(AutoBackup.agoText(at: now.addingTimeInterval(-5 * 86_400), now: now), "5 days ago")
    }
}