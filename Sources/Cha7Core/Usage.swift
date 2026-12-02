// "Usage today" for the admin, one UTC day at a time: how much of Cloudflare's
// Free plan is used. The numbers come from the Cloudflare GraphQL analytics
// API, asked by the registry with two optional Worker secrets, and this file
// is everything that does not need the network: the queries, reading the
// answers, and the thresholds.
//
// Every limit is for the whole account and one UTC day, and so is every
// number: other projects on the same account are in them.
//
// Ported from shared/src/usage.ts, byte for byte.

import Foundation

/// The Free plan's limits: per UTC day, storage in total.
public enum UsageKey: String, CaseIterable, Sendable, Equatable {
    /// Workers requests; Pages Functions count.
    case requests
    /// Durable Object requests.
    case doRequests
    /// SQL rows read by Durable Objects.
    case rowsRead
    /// SQL rows written by Durable Objects.
    case rowsWritten
    /// SQL data stored by Durable Objects: 5 GB.
    case storedBytes
}

public let FREE_LIMITS: [UsageKey: Int] = [
    .requests: 100_000,
    .doRequests: 100_000,
    .rowsRead: 5_000_000,
    .rowsWritten: 100_000,
    .storedBytes: 5_000_000_000,
]

public let USAGE_KEYS: [UsageKey] = [.requests, .doRequests, .rowsRead, .rowsWritten, .storedBytes]

/// One limit. `used` nil: Cloudflare gave no number for it.
public struct UsageLine: Equatable, Sendable {
    public var key: UsageKey
    public var used: Int?
    public var limit: Int

    public init(key: UsageKey, used: Int?, limit: Int) {
        self.key = key
        self.used = used
        self.limit = limit
    }
}

/// The Account's name — a Pages project's Functions run as
/// "pages-worker--<id>-production".
public let WORKER_SCRIPT = "cha7-inbox"
public let PAGES_SCRIPT_PREFIX = "pages-worker--"

/// What the registry knows by itself (no token needed, no call to any inbox).
public struct UsageOwn: Equatable, Sendable {
    public var members: Int
    /// SQL rows the registry read today, and its daily limit (a server setting).
    public var registryReads: Int
    public var registryReadLimit: Int
    /// SQL rows each inbox may read a day (a server setting).
    public var inboxReadLimit: Int

    public init(members: Int, registryReads: Int, registryReadLimit: Int, inboxReadLimit: Int) {
        self.members = members
        self.registryReads = registryReads
        self.registryReadLimit = registryReadLimit
        self.inboxReadLimit = inboxReadLimit
    }
}

/// What `parseUsage` hands back: the lines, and of `requests` the part of this
/// Worker and of all Pages Functions on the account (nil: unknown).
public struct UsageParts: Equatable, Sendable {
    public var worker: Int?
    public var pages: Int?

    public init(worker: Int?, pages: Int?) {
        self.worker = worker
        self.pages = pages
    }
}

/// A Cloudflare account id: 32 hex characters.
public let ACCOUNT_ID_RE = "^[0-9a-f]{32}$"

public func isAccountId(_ s: String) -> Bool {
    s.count == 32 && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
}

public enum UsageQuery: String, CaseIterable, Sendable, Equatable {
    case workers, pages, doRequests, rows, sqlStorage, kvStorage
}

public enum UsageError: Error, Equatable {
    case badAccountId
}

/// The ISO string JS prints: `YYYY-MM-DDTHH:mm:ss.sssZ`, UTC.
private func isoString(_ ms: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
    return formatter.string(from: date)
}

/// One GraphQL query per dataset, not one for all: a field Cloudflare doesn't
/// know fails the whole query it is in, and then only that line is missing.
/// `accountTag` must match ACCOUNT_ID_RE (it goes into the query text).
/// Storage is asked from yesterday on: early in the day today has no sample yet.
public func usageQueries(accountTag: String, now: Int64) throws -> [UsageQuery: String] {
    if !isAccountId(accountTag) { throw UsageError.badAccountId }
    let day = String(isoString(now).prefix(10))
    let yesterday = String(isoString(now - 86_400_000).prefix(10))
    let since = "datetime_geq: \"\(day)T00:00:00Z\", datetime_leq: \"\(isoString(now))\""
    let q = { (dataset: String, filter: String, fields: String) -> String in
        "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { \(dataset)(limit: 1000, filter: {\(filter)}) { \(fields) } } } }"
    }
    return [
        .workers: q("workersInvocationsAdaptive", since, "sum { requests } dimensions { scriptName }"),
        .pages: q("pagesFunctionsInvocationsAdaptiveGroups", since, "sum { requests }"),
        .doRequests: q("durableObjectsInvocationsAdaptiveGroups", "date_geq: \"\(day)\"", "sum { requests }"),
        .rows: q("durableObjectsPeriodicGroups", "date_geq: \"\(day)\"", "sum { rowsRead rowsWritten }"),
        .sqlStorage: q("durableObjectsSqlStorageGroups", "date_geq: \"\(yesterday)\"", "max { storedBytes }"),
        .kvStorage: q("durableObjectsStorageGroups", "date_geq: \"\(yesterday)\"", "max { storedBytes }"),
    ]
}

/// A JSON object: not null, not an array, not an object-typed anything else.
private func asObject(_ v: JSONValue) -> [(key: String, value: JSONValue)]? {
    if case .object(let kv) = v { return kv }
    return nil
}

/// A finite, non-negative, rounded number from a JSON value; nil otherwise.
private func count(_ v: JSONValue?) -> Int? {
    guard case .number(let d)? = v, d.isFinite, d >= 0 else { return nil }
    return Int(d.rounded())
}

/// The groups of one dataset in a GraphQL answer, or nil when the answer has
/// errors or another shape. An empty list is an answer too: nothing happened.
public func usageGroups(_ answer: JSONValue?, _ dataset: String) -> [JSONValue]? {
    guard let answer, let root = asObject(answer) else { return nil }
    // `errors`: any list of them fails the query.
    if let errors = root.first(where: { $0.key == "errors" })?.value,
       case .array(let errs) = errors, !errs.isEmpty {
        return nil
    }
    guard let data = root.first(where: { $0.key == "data" })?.value,
          let viewerKV = asObject(data)?.first(where: { $0.key == "viewer" })?.value,
          let viewer = asObject(viewerKV).flatMap({ $0.first(where: { $0.key == "accounts" })?.value }),
          case .array(let accounts) = viewer,
          let first = accounts.first,
          let firstKV = asObject(first) else { return nil }
    guard let groups = firstKV.first(where: { $0.key == dataset })?.value,
          case .array(let list) = groups, list.allSatisfy({ asObject($0) != nil }) else {
        return nil
    }
    return list
}

private func lookup(_ kv: [(key: String, value: JSONValue)], _ name: String) -> JSONValue? {
    kv.first(where: { $0.key == name })?.value
}

/// Adds up `group.sum[field]` over the groups; nil if a group has no such number.
private func total(_ groups: [JSONValue], _ field: String) -> Int? {
    var n = 0
    for g in groups {
        guard let kv = asObject(g),
              let sum = lookup(kv, "sum"),
              let sumKV = asObject(sum),
              let v = count(lookup(sumKV, field)) else { return nil }
        n += v
    }
    return n
}

/// The largest `group.max[field]`; nil if a group has no such number.
private func largest(_ groups: [JSONValue], _ field: String) -> Int? {
    var n = 0
    for g in groups {
        guard let kv = asObject(g),
              let maxVal = lookup(kv, "max"),
              let maxKV = asObject(maxVal),
              let v = count(lookup(maxKV, field)) else { return nil }
        n = Swift.max(n, v)
    }
    return n
}

/// What `parseUsage` takes: the GraphQL answers by query; a query that failed
/// is nil or missing.
public typealias UsageAnswers = [UsageQuery: JSONValue]

/// Turns Cloudflare's answers into one line per limit.
public func parseUsage(_ answers: UsageAnswers) -> (lines: [UsageLine], parts: UsageParts) {
    let workers = usageGroups(answers[.workers], "workersInvocationsAdaptive")
    let pagesGroups = usageGroups(answers[.pages], "pagesFunctionsInvocationsAdaptiveGroups")
    let pages = pagesGroups.flatMap { total($0, "requests") }
    func script(_ g: JSONValue) -> String {
        guard let kv = asObject(g),
              let dims = lookup(kv, "dimensions"),
              let dimsKV = asObject(dims),
              case .string(let s)? = lookup(dimsKV, "scriptName") else { return "" }
        return s
    }
    // Should the Workers numbers also hold the Pages Functions (as scripts named
    // "pages-worker--…"), they are left out there once the Pages dataset has
    // answered, so nothing is counted twice.
    let plain = workers.flatMap { w in
        let kept = pages == nil ? w : w.filter { !script($0).hasPrefix(PAGES_SCRIPT_PREFIX) }
        return total(kept, "requests")
    }
    let worker = workers.flatMap { w in total(w.filter { script($0) == WORKER_SCRIPT }, "requests") }

    let doGroups = usageGroups(answers[.doRequests], "durableObjectsInvocationsAdaptiveGroups")
    let rows = usageGroups(answers[.rows], "durableObjectsPeriodicGroups")
    let sql = usageGroups(answers[.sqlStorage], "durableObjectsSqlStorageGroups")
    let kv = usageGroups(answers[.kvStorage], "durableObjectsStorageGroups")
    let stored = sql.flatMap { largest($0, "storedBytes") } ?? kv.flatMap { largest($0, "storedBytes") }

    let used: [UsageKey: Int?] = [
        // Without the Workers numbers there is no total; without the Pages ones it would be too low.
        .requests: plain.flatMap { p in pages.map { q in p + q } },
        .doRequests: doGroups.flatMap { total($0, "requests") },
        .rowsRead: rows.flatMap { total($0, "rowsRead") },
        .rowsWritten: rows.flatMap { total($0, "rowsWritten") },
        .storedBytes: stored,
    ]
    return (
        lines: USAGE_KEYS.map { UsageLine(key: $0, used: used[$0] ?? nil, limit: FREE_LIMITS[$0]!) },
        parts: UsageParts(worker: worker, pages: pages)
    )
}

/// From this share of a limit on, a line is marked.
public let USAGE_ATTN_PERCENT = 80

/// Whole percent of the limit used, rounded down (99.9% is not "100%"), never below 0.
public func usagePercent(_ used: Double, _ limit: Double) -> Int {
    if !(limit > 0) || !(used > 0) { return 0 }
    return Int(floor((used / limit) * 100))
}

/// The percent as shown: one decimal below 10% (rounded down, so a little use
/// never reads "0%": 315 of 100,000 is "0.3"), whole percent from 10% on.
public func usagePercentText(_ used: Double, _ limit: Double) -> String {
    if !(limit > 0) || !(used > 0) { return "0" }
    let p = (used / limit) * 100
    if p >= 10 { return String(Int(floor(p))) }
    let tenth = floor(p * 10) / 10
    return tenth > 0 ? String(format: "%.1f", tenth) : "<0.1"
}

public enum UsageLevel: String, Sendable, Equatable {
    case ok, attn, full
}

/// 'attn' from 80% of the limit, 'full' from 100%.
public func usageLevel(_ used: Double, _ limit: Double) -> UsageLevel {
    let p = usagePercent(used, limit)
    return p >= 100 ? .full : p >= USAGE_ATTN_PERCENT ? .attn : .ok
}

/// 1234567 -> "1,234,567".
public func usageCount(_ n: Double) -> String {
    let s = String(Int(n.rounded()))
    var out = ""
    var count = 0
    for r in s.reversed() {
        if count > 0 && count % 3 == 0 { out.append(",") }
        out.append(r)
        count += 1
    }
    return String(out.reversed())
}

/// Bytes as MB below 1 GB, else GB (decimal, like Cloudflare's 5 GB).
public func usageBytes(_ n: Double) -> String {
    if n < 1_000_000_000 {
        if n < 10_000_000 { return String(format: "%.1f MB", n / 1_000_000) }
        return "\(Int((n / 1_000_000).rounded())) MB"
    }
    return String(format: "%.\(n.truncatingRemainder(dividingBy: 1_000_000_000) == 0 ? 0 : 2)f GB", n / 1_000_000_000)
}
