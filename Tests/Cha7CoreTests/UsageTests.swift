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
        // The upstream's own list (scripts/usage-test.ts): one query per dataset.
        let upstream = ["workers", "pages", "pagesScripts", "doRequests", "rows",
                        "rowsBy", "sqlStorage", "kvStorage", "turn"]
        let queries = try usageQueries(accountTag: "0123456789abcdef0123456789abcdef", now: 1_700_000_000_000)
        XCTAssertEqual(queries.keys.map { $0.rawValue }.sorted(), upstream.sorted())
        // The vectors file is written by `npm run vectors` and can be one
        // upstream commit behind: every query it names must be one of ours.
        let keys = Set(v.dict("usage")["queries"] as? [String] ?? [])
        XCTAssertTrue(keys.isSubset(of: Set(upstream)), "the vectors name a query that is not ours: \(keys.subtracting(upstream))")
    }

    func testQueryTextForAFixedInstant() throws {
        // 2023-11-14T22:13:20Z; yesterday is 2023-11-13.
        let accountTag = "0123456789abcdef0123456789abcdef"
        let q = try usageQueries(accountTag: accountTag, now: 1_700_000_000_000)

        XCTAssertEqual(q[.workers], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { workersInvocationsAdaptive(limit: 1000, filter: {datetime_geq: \"2023-11-14T00:00:00Z\", datetime_leq: \"2023-11-14T22:13:20.000Z\"}) { sum { requests } dimensions { scriptName } } } } }")
        XCTAssertEqual(q[.pages], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { pagesFunctionsInvocationsAdaptiveGroups(limit: 1000, filter: {datetime_geq: \"2023-11-14T00:00:00Z\", datetime_leq: \"2023-11-14T22:13:20.000Z\"}) { sum { requests } } } } }")
        XCTAssertEqual(q[.doRequests], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsInvocationsAdaptiveGroups(limit: 1000, filter: {date_geq: \"2023-11-14\"}) { sum { requests } } } } }")
        XCTAssertEqual(q[.rows], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsPeriodicGroups(limit: 1000, filter: {date_geq: \"2023-11-14\"}) { sum { rowsRead rowsWritten } } } } }")
        XCTAssertEqual(q[.rowsBy], "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { durableObjectsPeriodicGroups(limit: 1000, filter: {date_geq: \"2023-11-14\"}) { sum { rowsWritten } dimensions { objectId datetimeHour } } } } }")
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

        let (lines, parts, turn) = parseUsage(answers)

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
        XCTAssertEqual(parts.own, (expectedParts["own"] as? NSNumber)?.intValue)
        XCTAssertEqual(parts.scripts.count, (expectedParts["scripts"] as? [[String: Any]])?.count ?? 0)
        XCTAssertEqual(parts.ownScript, expectedParts["ownScript"] as? String)
        let expectedTurn = parsed["turn"] as? [String: Any] ?? [:]
        XCTAssertEqual(turn.used, (expectedTurn["used"] as? NSNumber)?.intValue)
        XCTAssertEqual(turn.limit, (expectedTurn["limit"] as? NSNumber)?.intValue)

        XCTAssertEqual(parts.worker, 1200)
        XCTAssertEqual(parts.pages, 300)
    }

    // ---------- the parts logic itself ----------

    func testPagesScriptsLeaveTheWorkerCountOncePagesHasAnswered() throws {
        // Both the Workers dataset (with a pages-worker-- script) and the Pages
        // dataset answered: the pages-worker-- script is only counted once.
        let workersRaw = #"{"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"dimensions":{"scriptName":"cha7-inbox"},"sum":{"requests":10}},{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":5}}]}]}}}"#
        let pagesRaw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[{"sum":{"requests":5}}]}]}}}"#

        let (lines, parts, _) = parseUsage([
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
        let (lines, parts, _) = parseUsage([.workers: try JSONValue.parse(workersRaw)])
        // Pages missing: no requests line (the number would be too low), but the
        // Worker's own part is still read.
        XCTAssertEqual(lines.first { $0.key == .requests }?.used, nil)
        XCTAssertEqual(parts.worker, 10)
        XCTAssertEqual(parts.pages, nil)
    }

    func testAnAnswerWithErrorsYieldsNullLines() throws {
        let raw = #"{"errors":[{"message":"nope"}],"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"sum":{"requests":1}}]}]}}}"#
        let (lines, parts, _) = parseUsage([.workers: try JSONValue.parse(raw)])
        XCTAssertEqual(lines.first { $0.key == .requests }?.used, nil)
        XCTAssertEqual(parts.worker, nil)
        XCTAssertEqual(parts.pages, nil)
    }

    func testKvStorageStandsInWhenSqlStorageIsMissing() throws {
        let kvRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsStorageGroups":[{"max":{"storedBytes":777}}]}]}}}"#
        let (lines, _, _) = parseUsage([.kvStorage: try JSONValue.parse(kvRaw)])
        XCTAssertEqual(lines.first { $0.key == .storedBytes }?.used, 777)
    }

    func testSqlStorageWinsOverKvStorage() throws {
        let sqlRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsSqlStorageGroups":[{"max":{"storedBytes":111}}]}]}}}"#
        let kvRaw = #"{"data":{"viewer":{"accounts":[{"durableObjectsStorageGroups":[{"max":{"storedBytes":999}}]}]}}}"#
        let (lines, _, _) = parseUsage([
            .sqlStorage: try JSONValue.parse(sqlRaw),
            .kvStorage: try JSONValue.parse(kvRaw),
        ])
        XCTAssertEqual(lines.first { $0.key == .storedBytes }?.used, 111)
    }

    // ---------- the relay (TURN) and the projects ----------

    func testTheTurnQueryAsksForThisMonth() throws {
        let q = try turnMonthQuery(accountTag: "0123456789abcdef0123456789abcdef", now: 1_700_000_000_000)
        XCTAssertEqual(q, "{ viewer { accounts(filter: {accountTag: \"0123456789abcdef0123456789abcdef\"}) { callsTurnUsageAdaptiveGroups(limit: 1000, filter: {date_geq: \"2023-11-01\", date_leq: \"2023-11-14\"}) { sum { egressBytes } } } } }")
        XCTAssertThrowsError(try turnMonthQuery(accountTag: "nope", now: 1_700_000_000_000))
    }

    func testTheTurnBytesAreRead() throws {
        let raw = #"{"data":{"viewer":{"accounts":[{"callsTurnUsageAdaptiveGroups":[{"sum":{"egressBytes":1234}}]}]}}}"#
        XCTAssertEqual(parseTurnMonth(try JSONValue.parse(raw)), 1234)
        XCTAssertNil(parseTurnMonth(nil))
    }

    func testTheRelayAllowance() {
        XCTAssertFalse(relayAllowanceUsed(nil))
        XCTAssertFalse(relayAllowanceUsed(TURN_FREE_BYTES - 1))
        XCTAssertTrue(relayAllowanceUsed(TURN_FREE_BYTES))
        XCTAssertTrue(relayAllowanceUsed(5, limit: 5))
    }

    func testTheSameMonth() {
        XCTAssertTrue(sameUtcMonth(1_700_000_000_000, 1_700_000_100_000))
        XCTAssertFalse(sameUtcMonth(1_700_000_000_000, 1_700_000_000_000 + 40 * 86_400_000))
    }

    func testTurnedAwayIsNullUnlessTheMarginIsWide() {
        XCTAssertNil(usageTurnedAway(nil, 10))
        XCTAssertNil(usageTurnedAway(100, nil))
        XCTAssertNil(usageTurnedAway(100, 100), "the same numbers are not a loop")
        XCTAssertNil(usageTurnedAway(3 * 100 + 2_000, 100), "the margin is wide")
        XCTAssertEqual(usageTurnedAway(3 * 100 + 2_001, 100), 3 * 100 + 2_001 - 100)
    }

    func testTheProjectsAndChasOwnCount() throws {
        let raw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":300}},{"dimensions":{"scriptName":"pages-worker--def-production"},"sum":{"requests":1200}}]}]}}}"#
        let (_, parts, _) = parseUsage([.pagesScripts: try JSONValue.parse(raw)])
        XCTAssertEqual(parts.scripts.map(\.name), ["pages-worker--def-production", "pages-worker--abc-production"], "busiest first")
        XCTAssertEqual(parts.scripts.map(\.requests), [1200, 300])
        XCTAssertNil(parts.own, "two projects, none named: cha7's own is not known")
        XCTAssertEqual(parts.ownScript, "")
        // Named: the one that is cha7's.
        let (_, named, _) = parseUsage([.pagesScripts: try JSONValue.parse(raw)], ownScript: "pages-worker--abc-production")
        XCTAssertEqual(named.own, 300)
        XCTAssertEqual(named.ownScript, "pages-worker--abc-production")
    }

    func testTheOnlyProjectIsChasOwn() throws {
        let raw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":300}}]}]}}}"#
        let (_, parts, _) = parseUsage([.pagesScripts: try JSONValue.parse(raw)])
        XCTAssertEqual(parts.own, 300, "the only one there is")
        XCTAssertEqual(parts.ownScript, "pages-worker--abc-production")
    }

    func testNoProjectRanIsZero() throws {
        let raw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[]}]}}}"#
        let (_, parts, _) = parseUsage([.pagesScripts: try JSONValue.parse(raw)])
        XCTAssertEqual(parts.own, 0, "nothing ran today: cha7's own count is 0 too")
    }

    func testAMisspeltNameIsNotZero() throws {
        let raw = #"{"data":{"viewer":{"accounts":[{"pagesFunctionsInvocationsAdaptiveGroups":[{"dimensions":{"scriptName":"pages-worker--abc-production"},"sum":{"requests":300}}]}]}}}"#
        let (_, parts, _) = parseUsage([.pagesScripts: try JSONValue.parse(raw)], ownScript: "pages-worker--typo")
        XCTAssertNil(parts.own, "a name that matches nothing is not 0: it may be misspelt")
        XCTAssertEqual(parts.ownScript, "")
    }


    // ---------- what cha7 stores ----------

    func testTheInboxesAnswersAreAddedUp() {
        let a = InboxStore(db: 100, msgs: 3, msgBytes: 400, files: 1, fileBytes: 900, oldest: 500, idle: 1)
        let b = InboxStore(db: 200, msgs: 2, msgBytes: 300, files: 0, fileBytes: 0, oldest: 100, idle: 0)
        let sum = sumStore(2, [a, b])
        XCTAssertEqual(sum?.db, 300)
        XCTAssertEqual(sum?.msgs, 5)
        XCTAssertEqual(sum?.msgBytes, 700)
        XCTAssertEqual(sum?.files, 1)
        XCTAssertEqual(sum?.fileBytes, 900)
        XCTAssertEqual(sum?.oldest, 100, "the oldest of all of them")
        XCTAssertEqual(sum?.idle, 1)
        XCTAssertEqual(sum?.asked, 2)
        XCTAssertEqual(sum?.answered, 2)
    }

    func testAnInboxThatDidNotAnswerIsLeftOut() {
        let a = InboxStore(db: 100, msgs: 3, msgBytes: 400, files: 1, fileBytes: 900, oldest: 0, idle: 0)
        let sum = sumStore(2, [a, nil])
        XCTAssertEqual(sum?.db, 100)
        XCTAssertEqual(sum?.answered, 1)
        XCTAssertEqual(sum?.asked, 2)
        XCTAssertEqual(sum?.oldest, 0, "nothing kept: no oldest")
    }

    func testNoAnswerAtAllIsNothing() {
        XCTAssertNil(sumStore(3, [nil, nil]))
    }

    // ---------- the rows written today ----------

    /// The breakdown the server sends: who wrote today's rows and when.
    func testTheRowsBreakdownIsRead() throws {
        let raw = #"{"registry":1200,"inboxes":340,"other":9,"busiest":[{"pub":"PUB1","written":200},{"pub":"PUB2","written":120},{"pub":"PUB3","written":5}],"hours":[{"at":1700003600000,"written":150},{"at":1700000000000,"written":6}]}"#
        let rows = UsageRows.parse(try JSONValue.parse(raw))
        XCTAssertEqual(rows?.registry, 1200, "the registry's rows")
        XCTAssertEqual(rows?.inboxes, 340, "the inboxes' rows")
        XCTAssertEqual(rows?.other, 9, "the rows of the Durable Objects that are neither")
        XCTAssertEqual(rows?.busiest.map(\.pub), ["PUB1", "PUB2", "PUB3"], "busiest first")
        XCTAssertEqual(rows?.busiest.map(\.written), [200, 120, 5])
        XCTAssertEqual(rows?.hours.map(\.at), [1_700_000_000_000, 1_700_003_600_000], "the hours in order")
        XCTAssertEqual(rows?.hours.map(\.written), [6, 150])
    }

    /// The three busiest inboxes, and no more (the upstream's MAX_USAGE_INBOXES).
    func testTheBusiestInboxesAreThreeAtMost() throws {
        let raw = #"{"registry":0,"inboxes":0,"other":0,"busiest":[{"pub":"A","written":5},{"pub":"B","written":9},{"pub":"C","written":7},{"pub":"D","written":1}],"hours":[]}"#
        let rows = UsageRows.parse(try JSONValue.parse(raw))
        XCTAssertEqual(MAX_USAGE_INBOXES, 3)
        XCTAssertEqual(rows?.busiest.map(\.pub), ["B", "C", "A"], "busiest first, three of them")
        XCTAssertEqual(rows?.busiest.map(\.written), [9, 7, 5])
    }

    /// A missing or garbled field is nil, never a crash.
    func testAGarbledRowsBreakdownIsNothing() throws {
        XCTAssertNil(UsageRows.parse(try JSONValue.parse("null")), "the server sent no breakdown")
        XCTAssertNil(UsageRows.parse(try JSONValue.parse("[]")))
        XCTAssertNil(UsageRows.parse(try JSONValue.parse("{}")), "no fields at all")
        XCTAssertNil(UsageRows.parse(try JSONValue.parse(#"{"registry":1,"inboxes":2}"#)), "the other fields are missing")
        XCTAssertNil(UsageRows.parse(try JSONValue.parse(#"{"registry":"x","inboxes":2,"other":0,"busiest":[],"hours":[]}"#)), "a number that is not one")
        XCTAssertNil(UsageRows.parse(try JSONValue.parse(#"{"registry":1,"inboxes":2,"other":0,"busiest":[{"pub":"A"}],"hours":[]}"#)), "a busy inbox without a count")
        XCTAssertNil(UsageRows.parse(try JSONValue.parse(#"{"registry":1,"inboxes":2,"other":0,"busiest":[],"hours":[{"written":3}]}"#)), "an hour without a time")
    }

    /// The server's own answer: the rows of the breakdown and the days a
    /// device is forgotten after.
    func testTheAnswerCarriesTheRowsAndTheForgetDays() throws {
        let raw = #"{"setup":true,"at":1700000000000,"lines":[],"parts":{},"turn":{},"own":{"members":3,"registryReads":10,"registryReadLimit":1000,"inboxReadLimit":500,"deviceForgetDays":30},"rows":{"registry":12,"inboxes":34,"other":0,"busiest":[],"hours":[]}}"#
        let answer = Net.TodayUsage.parse(try JSONValue.parse(raw))
        XCTAssertEqual(answer?.own.deviceForgetDays, 30, "the days a device is forgotten after")
        XCTAssertEqual(answer?.rows?.registry, 12)
        XCTAssertEqual(answer?.rows?.inboxes, 34)
        // An answer without the breakdown (an older server) is not a crash.
        let old = #"{"setup":true,"at":1700000000000,"lines":[],"parts":{},"turn":{},"own":{"members":1}}"#
        let oldAnswer = Net.TodayUsage.parse(try JSONValue.parse(old))
        XCTAssertNil(oldAnswer?.rows, "no breakdown in the answer")
        XCTAssertEqual(oldAnswer?.own.deviceForgetDays, 0, "no days in the answer")
    }
}
