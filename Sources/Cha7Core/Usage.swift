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

/// Cloudflare Realtime's free allowance: 1,000 GB of data sent out a calendar
/// month (UTC), shared by TURN (the relay of calls and P2P chats) and the SFU.
public let TURN_FREE_BYTES = 1_000_000_000_000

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
    /// Days after which a device that never connected again is forgotten (a server setting).
    public var deviceForgetDays: Int

    // The days default to 0 (the server always sends them; the default keeps
    // the call sites that do not know about them compiling).
    public init(members: Int, registryReads: Int, registryReadLimit: Int, inboxReadLimit: Int,
                deviceForgetDays: Int = 0) {
        self.members = members
        self.registryReads = registryReads
        self.registryReadLimit = registryReadLimit
        self.inboxReadLimit = inboxReadLimit
        self.deviceForgetDays = deviceForgetDays
    }
}

/// One inbox's rows: the member's account key and what that inbox wrote.
public struct UsageRowsInbox: Equatable, Sendable {
    public var pub: String
    public var written: Int

    public init(pub: String, written: Int) {
        self.pub = pub
        self.written = written
    }
}

/// One hour's rows: the start of the hour (epoch ms, UTC) and what was written.
public struct UsageRowsHour: Equatable, Sendable {
    public var at: Int64
    public var written: Int

    public init(at: Int64, written: Int) {
        self.at = at
        self.written = written
    }
}

/// Who wrote today's rows: the registry, the inboxes (and the busiest of
/// them, by account key), and Durable Objects that are neither (an inbox of a
/// removed member, or another project's). `hours`: rows written per UTC hour
/// of today, start of the hour in ms, in order; hours without rows left out.
public struct UsageRows: Equatable, Sendable {
    public var registry: Int
    public var inboxes: Int
    public var other: Int
    /// The busiest inboxes, busiest first (at most MAX_USAGE_INBOXES).
    public var busiest: [UsageRowsInbox]
    /// The rows written per hour, in order.
    public var hours: [UsageRowsHour]

    public init(registry: Int, inboxes: Int, other: Int,
                busiest: [UsageRowsInbox] = [], hours: [UsageRowsHour] = []) {
        self.registry = registry
        self.inboxes = inboxes
        self.other = other
        self.busiest = busiest
        self.hours = hours
    }
}

/// The busiest inboxes listed under rows written.
public let MAX_USAGE_INBOXES = 3

/// One Pages project's Functions today, by the name Cloudflare runs them
/// under ("pages-worker--<id>-production").
public struct UsageScript: Equatable, Sendable {
    public var name: String
    public var requests: Int
    public init(name: String, requests: Int) {
        self.name = name
        self.requests = requests
    }
}

/// A script name as it may be set in CF_PAGES_SCRIPT.
public let PAGES_SCRIPT_RE = "^[A-Za-z0-9_-]{1,100}$"
/// The busiest projects listed on the card.
public let MAX_USAGE_SCRIPTS = 3

/// Of `requests`: the part of this Worker and of all Pages Functions on the
/// account (nil: unknown). `own`: the requests of cha7's own Pages Functions,
/// when Cloudflare's numbers tell which project is cha7's (it is the only one
/// with Functions on the account, or the Worker variable CF_PAGES_SCRIPT names
/// it); nil otherwise. `scripts`: the three busiest projects, busiest first
/// (empty when Cloudflare gave nothing by project): who used the requests, and
/// the names to choose from for CF_PAGES_SCRIPT. `ownScript`: which of them is
/// cha7's ('' if not known).
public struct UsageParts: Equatable, Sendable {
    public var worker: Int?
    public var pages: Int?
    public var own: Int?
    public var scripts: [UsageScript]
    public var ownScript: String

    public init(worker: Int?, pages: Int?, own: Int? = nil, scripts: [UsageScript] = [], ownScript: String = "") {
        self.worker = worker
        self.pages = pages
        self.own = own
        self.scripts = scripts
        self.ownScript = ownScript
    }
}

/// A device that hasn't connected for this many days counts as idle on the
/// Usage card: what is stored for it waits.
public let STORE_IDLE_DAYS = 7
/// Inboxes asked for the Usage card, at most (Workers Free: 50 subrequests
/// per request, 8 go to Cloudflare's API).
public let STORE_REPORT_MAX = 40

/// One inbox's answer (InboxDO.storeReport): sizes and counts only.
public struct InboxStore: Equatable, Sendable {
    /// The inbox's database, as Cloudflare counts it (bytes).
    public var db: Int
    /// Messages kept for a device that doesn't have them yet, and their size.
    public var msgs: Int
    public var msgBytes: Int
    /// Photos, videos, audio and files kept (whole files, not chunks), and
    /// their size.
    public var files: Int
    public var fileBytes: Int
    /// When the oldest of them came (ms; 0: nothing kept).
    public var oldest: Int64
    /// Devices not seen for STORE_IDLE_DAYS or more, and not online now.
    public var idle: Int

    public init(db: Int, msgs: Int, msgBytes: Int, files: Int, fileBytes: Int, oldest: Int64, idle: Int) {
        self.db = db; self.msgs = msgs; self.msgBytes = msgBytes
        self.files = files; self.fileBytes = fileBytes; self.oldest = oldest; self.idle = idle
    }
}

/// All inboxes together. `asked`: how many were asked (all members, at most
/// STORE_REPORT_MAX); `answered`: how many answered.
public struct UsageStore: Equatable, Sendable {
    public var db: Int
    public var msgs: Int
    public var msgBytes: Int
    public var files: Int
    public var fileBytes: Int
    public var oldest: Int64
    public var idle: Int
    public var asked: Int
    public var answered: Int

    public init(db: Int, msgs: Int, msgBytes: Int, files: Int, fileBytes: Int,
                oldest: Int64, idle: Int, asked: Int, answered: Int) {
        self.db = db; self.msgs = msgs; self.msgBytes = msgBytes
        self.files = files; self.fileBytes = fileBytes; self.oldest = oldest; self.idle = idle
        self.asked = asked; self.answered = answered
    }
}

/// Adds the inboxes' answers up (an inbox that didn't answer is left out).
public func sumStore(_ asked: Int, _ parts: [InboxStore?]) -> UsageStore? {
    let got = parts.compactMap { $0 }
    if got.isEmpty { return nil }
    func sum(_ keyPath: KeyPath<InboxStore, Int>) -> Int {
        got.reduce(0) { $0 + $1[keyPath: keyPath] }
    }
    let olds = got.map(\.oldest).filter { $0 > 0 }
    return UsageStore(db: sum(\.db), msgs: sum(\.msgs), msgBytes: sum(\.msgBytes),
                      files: sum(\.files), fileBytes: sum(\.fileBytes),
                      oldest: olds.min() ?? 0, idle: sum(\.idle),
                      asked: asked, answered: got.count)
}

/// TURN data sent out this calendar month (UTC), whole account, against
/// TURN_FREE_BYTES. Cloudflare samples these numbers: approximate.
public struct UsageTurn: Equatable, Sendable {
    public var used: Int?
    public var limit: Int
    public init(used: Int?, limit: Int) {
        self.used = used
        self.limit = limit
    }
}

/// The breakdown of today's rows the server sends: the registry's rows, the
/// inboxes' rows, the rows of Durable Objects that are neither, the busiest
/// inboxes and the rows per hour.
///
/// A missing or garbled field is nil, never a crash: the card then draws
/// nothing of the breakdown, as the web does when the server sends no rows.
public extension UsageRows {
    static func parse(_ json: JSONValue) -> UsageRows? {
        guard let kv = asObject(json) else { return nil }
        guard let registry = count(lookup(kv, "registry")),
              let inboxes = count(lookup(kv, "inboxes")),
              let other = count(lookup(kv, "other")),
              case .array(let busy)? = lookup(kv, "busiest"),
              case .array(let hourList)? = lookup(kv, "hours") else { return nil }
        var busiest: [UsageRowsInbox] = []
        for row in busy {
            guard let rowKV = asObject(row),
                  case .string(let pub)? = lookup(rowKV, "pub"),
                  let written = count(lookup(rowKV, "written")) else { return nil }
            busiest.append(UsageRowsInbox(pub: pub, written: written))
        }
        var hours: [UsageRowsHour] = []
        for row in hourList {
            guard let rowKV = asObject(row),
                  let at = lookup(rowKV, "at")?.intValue,
                  let written = count(lookup(rowKV, "written")) else { return nil }
            hours.append(UsageRowsHour(at: at, written: written))
        }
        // Busiest first; the web's sort is stable, so a tie keeps the order they came in.
        var listed: [(i: Int, s: UsageRowsInbox)] = []
        for (i, inbox) in busiest.enumerated() {
            listed.append((i: i, s: inbox))
        }
        listed.sort { a, b in
            if a.s.written != b.s.written { return a.s.written > b.s.written }
            return a.i < b.i
        }
        return UsageRows(registry: registry, inboxes: inboxes, other: other,
                         busiest: listed.map { $0.s }.prefix(MAX_USAGE_INBOXES).map { $0 },
                         hours: hours.sorted { $0.at < $1.at })
    }
}

/// A Cloudflare account id: 32 hex characters.
public let ACCOUNT_ID_RE = "^[0-9a-f]{32}$"

public func isAccountId(_ s: String) -> Bool {
    s.count == 32 && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
}

public enum UsageQuery: String, CaseIterable, Sendable, Equatable {
    case workers, pages, pagesScripts, doRequests, rows, rowsBy, sqlStorage, kvStorage, turn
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
        usageQuery(accountTag, dataset, filter, fields)
    }
    return [
        .workers: q("workersInvocationsAdaptive", since, "sum { requests } dimensions { scriptName }"),
        .pages: q("pagesFunctionsInvocationsAdaptiveGroups", since, "sum { requests }"),
        // The same by project, as its own query: should the dataset not know the field, only cha7's own count is missing.
        .pagesScripts: q("pagesFunctionsInvocationsAdaptiveGroups", since, "sum { requests } dimensions { scriptName }"),
        .doRequests: q("durableObjectsInvocationsAdaptiveGroups", "date_geq: \"\(day)\"", "sum { requests }"),
        .rows: q("durableObjectsPeriodicGroups", "date_geq: \"\(day)\"", "sum { rowsRead rowsWritten }"),
        // Rows written by Durable Object and hour, a query of its own: should Cloudflare not know a field, only the breakdown is missing.
        .rowsBy: q("durableObjectsPeriodicGroups", "date_geq: \"\(day)\"", "sum { rowsWritten } dimensions { objectId datetimeHour }"),
        .sqlStorage: q("durableObjectsSqlStorageGroups", "date_geq: \"\(yesterday)\"", "max { storedBytes }"),
        .kvStorage: q("durableObjectsStorageGroups", "date_geq: \"\(yesterday)\"", "max { storedBytes }"),
        .turn: try turnMonthQuery(accountTag: accountTag, now: now),
    ]
}

/// One query, the way every dataset is asked.
private func usageQuery(_ accountTag: String, _ dataset: String, _ filter: String, _ fields: String) -> String {
    "{ viewer { accounts(filter: {accountTag: \"\(accountTag)\"}) { \(dataset)(limit: 1000, filter: {\(filter)}) { \(fields) } } } }"
}

let TURN_DATASET = "callsTurnUsageAdaptiveGroups"

/// TURN data sent out since the 1st of this month, 00:00 UTC (whole account).
/// A query of its own too: the registry asks it alone now and then, to know
/// whether the month's allowance is used up.
public func turnMonthQuery(accountTag: String, now: Int64) throws -> String {
    if !isAccountId(accountTag) { throw UsageError.badAccountId }
    // Whole days, as Cloudflare's own TURN examples filter (date_geq / date_leq).
    let today = String(isoString(now).prefix(10))
    return usageQuery(accountTag, TURN_DATASET,
                      "date_geq: \"\(today.prefix(7))-01\", date_leq: \"\(today)\"",
                      "sum { egressBytes }")
}

/// This month's TURN bytes from the answer to turnMonthQuery; nil if Cloudflare gave no number.
public func parseTurnMonth(_ answer: JSONValue?) -> Int? {
    guard let groups = usageGroups(answer, TURN_DATASET) else { return nil }
    return total(groups, "egressBytes")
}

/// Both times are in the same calendar month (UTC).
public func sameUtcMonth(_ a: Int64, _ b: Int64) -> Bool {
    String(isoString(a).prefix(7)) == String(isoString(b).prefix(7))
}

/// The month's relay allowance is used up: video must not go over a relayed
/// path any more (voice and direct calls go on). A missing number is "no".
public func relayAllowanceUsed(_ used: Int?, limit: Int = TURN_FREE_BYTES) -> Bool {
    guard let used else { return false }
    return used >= limit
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
/// `ownScript`: the name cha7's Pages Functions run under, if the admin set it
/// (CF_PAGES_SCRIPT).
public func parseUsage(_ answers: UsageAnswers, ownScript: String = "") -> (lines: [UsageLine], parts: UsageParts, turn: UsageTurn) {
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

    // Pages Functions by project. cha7's own: the one named, or the only one there is.
    let byScript = usageGroups(answers[.pagesScripts], "pagesFunctionsInvocationsAdaptiveGroups")
    var order: [String] = []
    var perScript: [String: Int] = [:]
    var scriptsOk = byScript != nil
    for g in byScript ?? [] {
        guard let kv = asObject(g), let sum = lookup(kv, "sum"), let sumKV = asObject(sum),
              let n = count(lookup(sumKV, "requests")), !script(g).isEmpty else {
            scriptsOk = false
            continue
        }
        let name = script(g)
        if perScript[name] == nil { order.append(name) }
        perScript[name, default: 0] += n
    }
    // Busiest first; the web's sort is stable, so a tie keeps the order they came in.
    var scripts: [UsageScript] = []
    if scriptsOk {
        var listed: [(i: Int, s: UsageScript)] = []
        for (i, name) in order.enumerated() {
            listed.append((i: i, s: UsageScript(name: name, requests: perScript[name] ?? 0)))
        }
        listed.sort { a, b in
            if a.s.requests != b.s.requests { return a.s.requests > b.s.requests }
            return a.i < b.i
        }
        scripts = listed.map { $0.s }
    }
    let named = ownScript.isEmpty ? nil : scripts.first { $0.name == ownScript }
    // (Nothing ran today at all: cha7's own count is 0 too. A name that matches nothing is not "0": it may be misspelt.)
    let own: Int?
    if !scriptsOk { own = nil }
    else if let named { own = named.requests }
    else if scripts.isEmpty { own = 0 }
    else if scripts.count == 1 && ownScript.isEmpty { own = scripts[0].requests }
    else { own = nil }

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
        parts: UsageParts(worker: worker, pages: pages, own: own,
                          scripts: Array(scripts.prefix(MAX_USAGE_SCRIPTS)),
                          ownScript: own == nil ? "" : (named?.name ?? scripts.first?.name ?? "")),
        turn: UsageTurn(used: parseTurnMonth(answers[.turn]), limit: TURN_FREE_BYTES)
    )
}

/// Requests that cha7's Functions turned away before any inbox, when there are
/// far too many of them: nil while things look normal, or when a number is
/// missing. Almost every request the Functions pass on is a Durable Object
/// request too, so Function requests far above Durable Object requests mean
/// something asks again and again and is refused each time. The margin is wide
/// (three times, plus 2,000) because the two numbers are counted apart: the
/// Durable Object one is for the whole account and holds every WebSocket
/// message.
public func usageTurnedAway(_ ownPages: Int?, _ doRequests: Int?) -> Int? {
    guard let ownPages, let doRequests else { return nil }
    return ownPages > 3 * doRequests + 2_000 ? ownPages - doRequests : nil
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
    if n.truncatingRemainder(dividingBy: 1_000_000_000) == 0 {
        return "\(usageCount(n / 1_000_000_000)) GB"
    }
    return String(format: "%.2f GB", n / 1_000_000_000)
}
