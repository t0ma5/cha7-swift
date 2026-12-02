// The daily read budget of one sender (shared/src/config.ts), the rules the
// inbox keeps for itself. Every value is clamped by the server; the apps learn
// the limits from the inbox's hello and enforce them where they care.

import Foundation

public enum Budget {
    /// One day in milliseconds (DAY_MS in config.ts).
    public static let dayMs = 86_400_000
    /// Bytes in one megabyte (MB in config.ts).
    public static let mb = 1024 * 1024

    /// SQL rows one sender may make an inbox read per UTC day.
    public static func senderBudget(inboxDailyReads: Int, senderReadShare: Int) -> Int {
        max(1, Int(floor(Double(inboxDailyReads * senderReadShare) / 100)))
    }

    /// A sender's saved count goes up in steps of this many rows: about 50
    /// writes from nothing to the budget.
    public static func step(_ budget: Int) -> Int {
        max(1, Int((Double(budget) / 50).rounded()))
    }

    /// Rows to add to a sender's saved count for `rows` just read. Whole steps
    /// are added as they are; the rest is added as one full step with a chance
    /// of rest / step (`rand`: a number in [0, 1)). On average exactly `rows`
    /// are added, with one storage write per step instead of one per request.
    public static func charge(rows: Int, step: Int, rand: Double) -> Int {
        if rows <= 0 { return 0 }
        let whole = (rows / step) * step
        return whole + (rand < Double(rows - whole) / Double(step) ? step : 0)
    }
}
