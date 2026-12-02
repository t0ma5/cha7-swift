// "Usage today" for the admin (shared/src/usage.ts). The vectors file pins
// the limits, the threshold arithmetic, the text, and the parsed answer of
// one GraphQL set — so this file re-states those expectations against the
// same numbers, not against the Swift implementation's opinion of itself.

import XCTest
@testable import Cha7Core

final class UsageTests: XCTestCase {
    let v = Vectors.shared

    // ---------- limits and keys ----------

    func testLimitsMatchTheWebClient() throws {
        let limits = v.dict("usage")["limits"] as? [String: Any] ?? [:]
        XCTAssertEqual(limits.count, 5)
        for (key, limit) in limits {
            let usageKey = UsageKey(rawValue: key)!
            XCTAssertEqual(FREE_LIMITS[usageKey], (limit as? NSNumber)?.intValue, "limit for \(key)")
        }
    }

    func testKeysMatchTheWebClient() throws {
        let keys = v.dict("usage")["keys"] as? [String] ?? []
        XCTAssertEqual(keys, USAGE_KEYS.map { $0.rawValue })
    }

    func testAttnPercentMatchesTheWebClient() throws {
        XCTAssertEqual((v.dict("usage")["attn_percent"] as? NSNumber)?.intValue, USAGE_ATTN_PERCENT)
        XCTAssertEqual(USAGE_ATTN_PERCENT, 80)
    }

    // ---------- percent, text, level ----------

    func testPercentRows() throws {
        let rows = v.dict("usage")["percent"] as? [[String: Any]] ?? []
        XCTAssertEqual(rows.count, 7)
        for row in rows {
            let used = (row["used"] as? NSNumber)!.doubleValue
            let limit = (row["limit"] as? NSNumber)!.doubleValue
            XCTAssertEqual(usagePercent(used, limit), (row["percent"] as? NSNumber)!.intValue, "percent of \(used)/\(limit)")
            XCTAssertEqual(usagePercentText(used, limit), row["text"] as? String, "text of \(used)/\(limit)")
            XCTAssertEqual(usageLevel(used, limit).rawValue, row["level"] as? String, "level of \(used)/\(limit)")
        }
    }

    // ---------- counts and bytes ----------

    func testCountRows() throws {
        let rows = v.dict("usage")["counts"] as? [[String: Any]] ?? []
        for row in rows {
            let n = (row["n"] as? NSNumber)!.doubleValue
            XCTAssertEqual(usageCount(n), row["text"] as? String, "count of \(n)")
        }
    }

    func testBytesRows() throws {
        let rows = v.dict("usage")["bytes"] as? [[String: Any]] ?? []
        for row in rows {
            let n = (row["n"] as? NSNumber)!.doubleValue
            XCTAssertEqual(usageBytes(n), row["text"] as? String, "bytes of \(n)")
        }
    }

    // ---------- account id ----------

    func testAccountIdRegexString() throws {
        XCTAssertEqual(ACCOUNT_ID_RE, "^[0-9a-f]{32}$")
    }

    func testAccountIdCheck() throws {
        XCTAssertTrue(isAccountId("0123456789abcdef0123456789abcdef"))
        XCTAssertTrue(isAccountId("ffffffffffffffffffffffffffffffff"))
        XCTAssertFalse(isAccountId("0123456789abcdef0123456789abcdeff"))       // 33
        XCTAssertFalse(isAccountId("0123456789abcdef0123456789abcde"))          // 31
        XCTAssertFalse(isAccountId("0123456789ABCDEF0123456789abcdef"))        // upper hex
        XCTAssertFalse(isAccountId("0123456789abcdef0123456789abcdeg"))        // not hex
        XCTAssertFalse(isAccountId(""))
    }

    // ---------- queries ----------

    func testQueryKeysMatchTheWebClient() throws {
        let keys = v.dict("usage")["queries"] as? [String] ?? []
        let queries = try usageQueries(accountTag: "0123456789abcdef0123456789abcdef", now: 1_700_000_000_000)
        XCTAssertEqual(queries.keys.map { $0.rawValue }.sorted(), keys.sorted())
        XCTAssertEqual(keys.count, 6)
    }

    func testQueryTextForAFixedInstant() throws {
        // 2023-11-14T22:13:20Z; yesterday is 2023-11-13.
        let accountTag = "0123456789abcdef0123456789abcdef"
        let q = try usageQueries(accountTag: accountTag, now: 1_700_000_000_000)

        XCTAssertEqual(q[.workers], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { workersInvocationsAdaptive(limit: 1000, filter: {datetime_geq: \"2023-11-14T00:00:00Z\", datetime_leq: \"2023-11-14T22:13:20.000Z\"}) { sum { requests } dimensions { scriptName } } } } }")
        XCTAssertEqual(q[.pages], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { pagesFunctionsInvocationsAdaptiveGroups(limit: 1000, filter: {datetime_geq: \"2023-11-14T00:00:00Z\", datetime_leq: \"2023-11-14T22:13:20.000Z\"}) { sum { requests } } } } }")
        XCTAssertEqual(q[.doRequests], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsInvocationsAdaptiveGroups(limit: 1000, filter: {date_geq: \"2023-11-14\"}) { sum { requests } } } } }")
        XCTAssertEqual(q[.rows], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsPeriodicGroups(limit: 1000, filter: {date_geq: \"2023-11-14\"}) { sum { rowsRead rowsWritten } } } } }")
        XCTAssertEqual(q[.sqlStorage], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsSqlStorageGroups(limit: 1000, filter: {date_geq: \"2023-11-13\"}) { max { storedBytes } } } } }")
        XCTAssertEqual(q[.kvStorage], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsStorageGroups(limit: 1000, filter: {date_geq: \"2023-11-13\"}) { max { storedBytes } } } } }")
    }

    func testBadAccountIdThrows() throws {
        XCTAssertThrowsError(try usageQueries(accountTag: "not-an-account", now: 1_700_000_000_000)) { error in
            XCTAssertEqual(error as? UsageError, .badAccountId)
        }
    }

    // ---------- parsed ----------

    /// The same GraphQL answers `scripts/vectors.ts` parses.
    func testParseMatchesTheVector() throws {
        let workersRaw = #"{"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"dimensions":{"scriptName":"cha7-inbox"},"sum":{"requests":1200}},{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":300}}]}]}}}"#
        let pagesRaw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[{"sum":{"requests":300}}]}]}}}"#
        let doRequestsRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsInvocationsAdaptiveGroups":[{"sum":{"requests":42}}]}]}}}"#
        let rowsRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsPeriodicGroups":[{"sum":{"rowsRead":100,"rowsWritten":7}}]}]}}}"#
        let sqlStorageRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsSqlStorageGroups":[{"max":{"storedBytes":1234}}]}]}}}"#

        let answers: UsageAnswers = [
            .workers: try JSONValue.parse(workersRaw),
            .pages: try JSONValue.parse(pagesRaw),
            .doRequests: try JSONValue.parse(doRequestsRaw),
            .rows: try JSONValue.parse(rowsRaw),
            .sqlStorage: try JSONValue.parse(sqlStorageRaw),
        ]

        let (lines, parts) = parseUsage(answers)

        let parsed = v.dict("usage")["parsed"] as? [String: Any] ?? [:]
        let expectedLines = parsed["lines"] as? [[String: Any]] ?? []
        let expectedParts = parsed["parts"] as? [String: Any] ?? [:]

        XCTAssertEqual(lines.count, expectedLines.count)
        for (i, row) in expectedLines.enumerated() {
            let line = lines[i]
            XCTAssertEqual(line.key.rawValue, row["key"] as? String, "line \(i) key")
            XCTAssertEqual(line.used, (row["used"] as? NSNumber)?.intValue, "line \(i) used")
            XCTAssertEqual(line.limit, (row["limit"] as? NSNumber)?.intValue, "line \(i) limit")
        }
        XCTAssertEqual(parts.worker, (expectedParts["worker"] as? NSNumber)?.intValue)
        XCTAssertEqual(parts.pages, (expectedParts["pages"] as? NSNumber)?.intValue)

        XCTAssertEqual(parts.worker, 1200)
        XCTAssertEqual(parts.pages, 300)
    }

    // ---------- the parts logic itself ----------

    func testPagesScriptsLeaveTheWorkerCountOncePagesHasAnswered() throws {
        // Both the Workers dataset (with a pages-worker-- script) and the Pages
        // dataset answered: the pages-worker-- script is only counted once.
        let workersRaw = #"{"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"dimensions":{"scriptName":"cha7-inbox"},"sum":{"requests":10}},{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":5}}]}]}}}"#
        let pagesRaw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[{"sum":{"requests":5}}]}]}}}"#

        let (lines, parts) = parseUsage([
            .workers: try JSONValue.parse(workersRaw),
            .pages: try JSONValue.parse(pagesRaw),
        ])
        let requestsLine = lines.first { $0.key == .requests }!
        XCTAssertEqual(parts.worker, 10)
        XCTAssertEqual(parts.pages, 5)
        XCTAssertEqual(requestsLine.used, 15)
    }

    func testWorkersAloneCountsPagesScriptsWhenPagesDatasetIsMissing() throws {
        let workersRaw = #"{"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"dimensions":{"scriptName":"cha7-inbox"},"sum":{"requests":10}},{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":5}}]}]}}}"#
        let (lines, parts) = parseUsage([.workers: try JSONValue.parse(workersRaw)])
        // Pages missing: no requests line (the number would be too low), but the
        // Worker's own part is still read.
        XCTAssertEqual(lines.first { $0.key == .requests }?.used, nil)
        XCTAssertEqual(parts.worker, 10)
        XCTAssertEqual(parts.pages, nil)
    }

    func testAnAnswerWithErrorsYieldsNullLines() throws {
        let raw = #"{"errors":[{"message":"nope"}],"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"sum":{"requests":1}}]}]}}}"#
        let (lines, parts) = parseUsage([.workers: try JSONValue.parse(raw)])
        XCTAssertEqual(lines.first { $0.key == .requests }?.used, nil)
        XCTAssertEqual(parts.worker, nil)
        XCTAssertEqual(parts.pages, nil)
    }

    func testKvStorageStandsInWhenSqlStorageIsMissing() throws {
        let kvRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsStorageGroups":[{"max":{"storedBytes":777}}]}]}}}"#
        let (lines, _) = parseUsage([.kvStorage: try JSONValue.parse(kvRaw)])
        XCTAssertEqual(lines.first { $0.key == .storedBytes }?.used, 777)
    }

    func testSqlStorageWinsOverKvStorage() throws {
        let sqlRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsSqlStorageGroups":[{"max":{"storedBytes":111}}]}]}}}"#
        let kvRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsStorageGroups":[{"max":{"storedBytes":999}}]}]}}}"#
        let (lines, _) = parseUsage([
            .sqlStorage: try JSONValue.parse(sqlRaw),
            .kvStorage: try JSONValue.parse(kvRaw),
        ])
        XCTAssertEqual(lines.first { $0.key == .storedBytes }?.used, 111)
    }
}
