// Usage today: the admin panel of Cloudflare's own numbers for the whole
// account, and this server's own numbers against its limits.
//
// The web client's Usage.svelte is the source and the words are kept verbatim:
// the header, the line labels, the per-line notes, the own line and the fetched
// stamp. One difference is the level colours — a page draws with CSS variables, a
// SwiftUI window draws with system colours: ok is secondary, attn is the
// orange an "almost there" uses, full is red.
//
// The model owns the state (`AppModel.usageState`) and the fetch (the panel's
// `.task` and the Refresh button's fresh=true); this view only reads it.

import SwiftUI
import Cha7Core

struct UsageView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var usage = AppModel.usageState

    /// The line labels, verbatim from the web.
    private static let labels: [UsageKey: String] = [
        .requests: "Requests (Workers and Pages Functions)",
        .doRequests: "Durable Object requests",
        .rowsRead: "Database rows read",
        .rowsWritten: "Database rows written",
        .storedBytes: "Stored data",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Usage today")
                .font(Cha7Type.heading)
                .tracking(-0.16)
                .foregroundStyle(Cha7Palette.text)
            if let answer = usage.today {
                answerView(answer)
            } else if usage.error.isEmpty {
                Text("Loading…")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Divider()
            HStack {
                Button(action: { Task { await model.refreshUsage() } }) {
                    Text(usage.busy ? "Loading…" : "Refresh").cha7Button(.link)
                }
                .buttonStyle(.plain)
                .disabled(usage.busy)
                Spacer(minLength: 0)
                if usage.busy {
                    ProgressView().controlSize(.small)
                }
            }
            if !usage.error.isEmpty {
                Text(usage.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await model.loadUsage(fresh: false) }
    }

    // ---------- the answer ----------

    @ViewBuilder
    private func answerView(_ answer: Net.TodayUsage) -> some View {
        if !answer.setup {
            Text("Not set up. To see Cloudflare's numbers here, make an API token with the permission Account Analytics: Read and set two secrets on the Worker: CF_ANALYTICS_TOKEN (the token) and CF_ACCOUNT_ID (your account id).")
                .font(Cha7Type.small)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
        } else {
            Text("Cloudflare's numbers for the whole account since 00:00 UTC, against the Free plan's limits. Other projects on the account count too. The day starts again at 00:00 UTC.")
                .font(Cha7Type.small)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
            if answer.lines.allSatisfy({ $0.used == nil }) {
                Text("Cloudflare gave no numbers. Check the token's permission and the account id.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            VStack(alignment: .leading, spacing: 8) {
                // Stored data comes last, after TURN, right above what the
                // storage holds.
                ForEach(answer.lines.filter { $0.key != .storedBytes }, id: \.key) { line in
                    lineView(line, answer: answer)
                }
                turnView(answer.turn)
                ForEach(answer.lines.filter { $0.key == .storedBytes }, id: \.key) { line in
                    lineView(line, answer: answer)
                }
            }
        }
        if let store = answer.store {
            storeView(store, answer: answer)
        }
        ownView(answer)
        Text("Fetched \(timeText(answer.at)).\(answer.setup ? " Cloudflare’s numbers can be a few minutes behind." : "")")
            .font(Cha7Type.note)
            .foregroundStyle(Cha7Palette.muted)
    }

    private func ownView(_ answer: Net.TodayUsage) -> some View {
        let memberWord = answer.own.members == 1 ? "member" : "members"
        return Text("This server: \(usageCount(Double(answer.own.members))) \(memberWord). The registry read \(usageCount(Double(answer.own.registryReads))) of its \(usageCount(Double(answer.own.registryReadLimit))) rows today; each inbox may read \(usageCount(Double(answer.own.inboxReadLimit))).")
            .font(Cha7Type.note)
            .foregroundStyle(Cha7Palette.muted)
    }

    // ---------- the per-line drawing ----------

    private func lineView(_ line: UsageLine, answer: Net.TodayUsage) -> some View {
        let level: UsageLevel = line.used == nil ? .ok : usageLevel(Double(line.used ?? 0), Double(line.limit))
        let muted: Color = levelColor(level)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.labels[line.key] ?? line.key.rawValue)
                    .font(Cha7Type.bodyMedium)
                Spacer(minLength: 12)
                Group {
                    if let used = line.used {
                        Text("\(show(line.key, used)) / \(show(line.key, line.limit)) (\(usagePercentText(Double(used), Double(line.limit)))%)")
                    } else {
                        Text("no number / \(show(line.key, line.limit))")
                    }
                }
                .font(Cha7Type.digits(13.6, .medium))
                .foregroundStyle(muted)
            }
            if let used = line.used {
                ProgressView(value: Double(min(used, line.limit)), total: Double(line.limit))
                    .tint(muted)
                    .frame(maxWidth: .infinity)
            }
            noteView(line, answer: answer)
        }
    }

    /// The part line under requests (Pages Functions and this Worker), and the
    /// durable-object note under doRequests.
    @ViewBuilder
    private func noteView(_ line: UsageLine, answer: Net.TodayUsage) -> some View {
        if line.key == .requests, (answer.parts.pages != nil || answer.parts.worker != nil) {
            Text(partsText(answer.parts))
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
            busiestView(answer.parts)
            if let turnedAway = usageTurnedAway(answer.parts.own, answer.lines.first { $0.key == .doRequests }?.used) {
                Text("Something is retrying in a loop: \(usageCount(Double(turnedAway))) requests were turned away today before reaching an inbox.")
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.danger)
            }
        } else if line.key == .doRequests, line.used != nil {
            Text("This counts every incoming WebSocket message. The limit counts 20 of them as one, so the real figure can be lower.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
        } else if line.key == .rowsWritten, let rows = answer.rows {
            rowsView(rows, answer: answer)
        }
    }

    // ---------- who wrote today's rows ----------

    /// The breakdown of today's rows: who wrote them (the registry, the
    /// inboxes, the Durable Objects that are neither), the busiest inboxes
    /// with their names, a bar per hour of the day and the busiest hour
    /// (the web's `rowsWritten` branch of Usage.svelte).
    @ViewBuilder
    private func rowsView(_ rows: UsageRows, answer: Net.TodayUsage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(rowsSummary(rows))
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
            if !rows.busiest.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.busiest, id: \.pub) { inbox in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(model.memberName(inbox.pub, in: nil))
                                .font(Cha7Type.small)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text(usageCount(Double(inbox.written)))
                                .font(Cha7Type.digits(13.6))
                                .foregroundStyle(Cha7Palette.muted)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if !rows.hours.isEmpty {
                hoursView(rows.hours, at: answer.at)
                if let peak = peakHour(rows.hours) {
                    Text("Busiest hour \(hourText(peak.at)) (your time): \(usageCount(Double(peak.written))) rows.")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            if rows.other > 0 {
                Text("Other: Durable Objects that are neither, such as the inbox of a removed member.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Cha7Palette.border, lineWidth: 1))
    }

    /// "Registry 1,200 · inboxes 340 · other 9": who wrote today's rows.
    private func rowsSummary(_ rows: UsageRows) -> String {
        var pieces = ["Registry \(usageCount(Double(rows.registry)))",
                      "inboxes \(usageCount(Double(rows.inboxes)))"]
        if rows.other > 0 {
            pieces.append("other \(usageCount(Double(rows.other)))")
        }
        return pieces.joined(separator: " · ")
    }

    /// One thin bar per hour of today, from 00:00 UTC up to the moment of
    /// the answer, and the axis under them (the web's `allHours`).
    ///
    /// The bars are as wide as the space allows, up to 14 points each, and
    /// the axis is as wide as the bars are (the web's `flex: 1; max-width:
    /// 14px` and its `max-width: calc(var(--bars) * 16px)`).
    private func hoursView(_ hours: [UsageRowsHour], at: Int64) -> some View {
        let span = allHours(hours, at: at)
        let top = max(1, hours.map(\.written).max() ?? 1)
        return GeometryReader { geo in
            let spacing: CGFloat = 2
            let count = CGFloat(span.count)
            let total = min(geo.size.width, count * 16)
            let barWidth = max(1, min(14, (total - spacing * (count - 1)) / count))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(span, id: \.at) { hour in
                        // The web's bars: rounded at the top (2px), square at the bottom.
                        UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 0,
                                              bottomTrailingRadius: 0, topTrailingRadius: 2,
                                              style: .continuous)
                            .fill(Cha7Palette.accent)
                            .frame(width: barWidth, height: barHeight(hour.written, top))
                            // The web's title on each bar: the hour and its rows.
                            .help("\(hourText(hour.at)): \(usageCount(Double(hour.written)))")
                    }
                }
                .frame(width: total, alignment: .leading)
                .frame(height: 40, alignment: .bottom)
                .accessibilityLabel("Rows written per hour today")
                HStack {
                    Text("\(hourText(span[0].at).prefix(2)):00")
                    Spacer(minLength: 0)
                    Text("\(hourText(span[span.count - 1].at).suffix(2)):00")
                }
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: total)
            }
        }
        .frame(height: 60)
    }

    /// Every hour from 00:00 UTC of the day up to the answer, the hours
    /// without rows as 0 (the answer leaves them out).
    private func allHours(_ hours: [UsageRowsHour], at: Int64) -> [UsageRowsHour] {
        var by: [Int64: Int] = [:]
        for hour in hours { by[hour.at] = hour.written }
        let start = (at / 86_400_000) * 86_400_000
        var out: [UsageRowsHour] = []
        var t = start
        while t <= at {
            out.append(UsageRowsHour(at: t, written: by[t] ?? 0))
            t += 3_600_000
        }
        return out
    }

    /// The height of a bar, as a share of the 40 points of the chart (the
    /// web's `Math.max(4, written / top * 100)`; an hour without rows is a
    /// hairline).
    private func barHeight(_ written: Int, _ top: Int) -> CGFloat {
        guard written > 0 else { return 0.4 }
        return max(1.6, 40 * CGFloat(written) / CGFloat(top))
    }

    /// "09–10": an hour of the rows-written chart, in local time.
    private func hourText(_ at: Int64) -> String {
        func hour(_ t: Int64) -> String {
            let date = Date(timeIntervalSince1970: Double(t) / 1000)
            return String(format: "%02d", Calendar.current.component(.hour, from: date))
        }
        return "\(hour(at))–\(hour(at + 3_600_000))"
    }

    /// The busiest hour of the day; the first one when two tie.
    private func peakHour(_ hours: [UsageRowsHour]) -> UsageRowsHour? {
        var peak: UsageRowsHour? = nil
        for hour in hours {
            if let p = peak {
                if hour.written > p.written { peak = hour }
            } else {
                peak = hour
            }
        }
        return peak
    }

    // ---------- what cha7 stores ----------

    /// What the inboxes hold: the databases, what waits for a device, and how
    /// long the oldest of it has been there.
    @ViewBuilder
    private func storeView(_ s: UsageStore, answer: Net.TodayUsage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(usageBytes(Double(s.db)))
                    .font(Cha7Type.small)
                    .bold()
                Text("in its databases.")
                    .font(Cha7Type.small)
            }
            if s.msgs > 0 || s.files > 0 {
                Text(waitingText(s, answer: answer))
                    .font(Cha7Type.small)
                    .lineSpacing(3)
                Text("Envelopes: messages, receipts, reactions, edits, copies for other devices. Each waits until every linked device of its owner has it, so a device that never comes back (cleared browser data, an old phone) keeps all of it here, until its owner forgets it in Settings › Devices, or the server forgets it after \(forgetDaysText(answer)) (Server settings, below).")
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
            } else {
                Text("Nothing is waiting: every device has everything.")
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if s.answered < s.asked || s.asked < answer.own.members {
                Text(countedText(s, answer: answer))
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Cha7Palette.border, lineWidth: 1))
    }

    /// "30 days": how long the server keeps a device that never comes back.
    /// "the days set below" when the server has not said (0).
    private func forgetDaysText(_ answer: Net.TodayUsage) -> String {
        let days = answer.own.deviceForgetDays
        return days > 0 ? "\(days) days" : "the days set below"
    }

    /// "Counted from the first 3 inboxes. 2 didn't answer."
    private func countedText(_ s: UsageStore, answer: Net.TodayUsage) -> String {
        var pieces: [String] = []
        if s.asked < answer.own.members {
            pieces.append("Counted from the first \(usageCount(Double(s.asked))) inboxes.")
        }
        if s.answered < s.asked {
            pieces.append("\(usageCount(Double(s.asked - s.answered))) didn't answer.")
        }
        return pieces.joined(separator: " ")
    }

    /// "Waiting for a device: 3 files (1.5 MB) and 12 envelopes (24 KB), the
    /// oldest from 5 hours ago. 2 devices have not been online for 7+ days."
    private func waitingText(_ s: UsageStore, answer: Net.TodayUsage) -> String {
        var pieces: [String] = []
        if s.files > 0 {
            pieces.append("\(usageCount(Double(s.files))) \(s.files == 1 ? "file" : "files") (\(sizeText(s.fileBytes)))")
        }
        if s.msgs > 0 {
            pieces.append("\(usageCount(Double(s.msgs))) \(s.msgs == 1 ? "envelope" : "envelopes") (\(sizeText(s.msgBytes)))")
        }
        var out = "Waiting for a device: " + pieces.joined(separator: " and ")
        if s.oldest > 0 { out += ", the oldest from \(agoText(s.oldest, now: answer.at))" }
        out += "."
        if s.idle > 0 {
            out += " \(usageCount(Double(s.idle))) \(s.idle == 1 ? "device has" : "devices have") not been online for \(STORE_IDLE_DAYS)+ days."
        }
        return out
    }

    /// A size on the stored-data lines: small ones in KB (a few messages would
    /// read "0.0 MB").
    private func sizeText(_ n: Int) -> String {
        if n < 1_000_000 { return "\(max(1, Int((Double(n) / 1000).rounded()))) KB" }
        return usageBytes(Double(n))
    }

    /// "3 days ago", "5 hours ago", "less than 2 hours ago": how old the
    /// oldest stored thing is.
    private func agoText(_ t: Int64, now: Int64) -> String {
        let h = max(0, Double(now - t) / 3_600_000)
        if h >= 48 { return "\(Int(floor(h / 24))) days ago" }
        if h >= 2 { return "\(Int(floor(h))) hours ago" }
        return "less than 2 hours ago"
    }

    // ---------- the shared words ----------

    /// The web's `show()`: bytes for stored data, counts everywhere else.
    private func show(_ key: UsageKey, _ n: Int) -> String {
        key == .storedBytes ? usageBytes(Double(n)) : usageCount(Double(n))
    }

    private func partsText(_ parts: UsageParts) -> String {
        var pieces: [String] = []
        if let pages = parts.pages {
            pieces.append("Pages Functions, all projects: \(usageCount(Double(pages))).")
        }
        if let own = parts.own {
            pieces.append("cha7's own Pages Functions: \(usageCount(Double(own))).")
        }
        if let worker = parts.worker {
            pieces.append("The Worker cha7-inbox: \(usageCount(Double(worker))).")
        }
        return pieces.joined(separator: " ")
    }

    /// The busiest Pages projects today: one row each, the name (long, it may
    /// wrap) and its count at the end.
    @ViewBuilder
    private func busiestView(_ parts: UsageParts) -> some View {
        if !parts.scripts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Busiest Pages projects today")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                ForEach(parts.scripts, id: \.name) { script in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(script.name)
                            .font(Cha7Type.small)
                            .fixedSize(horizontal: false, vertical: true)
                        if script.name == parts.ownScript {
                            Text("cha7")
                                .font(Cha7Type.tag)
                                .foregroundStyle(Cha7Palette.accent)
                        }
                        Spacer(minLength: 8)
                        Text(usageCount(Double(script.requests)))
                            .font(Cha7Type.digits(13.6))
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    .padding(.vertical, 2)
                }
                if parts.own == nil {
                    Text("To see cha7's own count, and a warning when something retries in a loop, set the Worker variable CF_PAGES_SCRIPT to cha7's name from this list.")
                        .font(Cha7Type.note)
                        .lineSpacing(3)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Cha7Palette.border, lineWidth: 1))
        }
    }

    /// The relay: calls and P2P chats that went through Cloudflare's TURN
    /// this month, against its free allowance.
    @ViewBuilder
    private func turnView(_ turn: UsageTurn) -> some View {
        let level: UsageLevel = turn.used == nil ? .ok : usageLevel(Double(turn.used ?? 0), Double(turn.limit))
        let color = levelColor(level)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("TURN data this month")
                    .font(Cha7Type.bodyMedium)
                Spacer(minLength: 12)
                Group {
                    if let used = turn.used {
                        Text("\(usageBytes(Double(used))) / \(usageBytes(Double(turn.limit))) (\(usagePercentText(Double(used), Double(turn.limit))))%")
                    } else {
                        Text("no number / \(usageBytes(Double(turn.limit)))")
                    }
                }
                .font(Cha7Type.digits(13.6, .medium))
                .foregroundStyle(color)
            }
            if let used = turn.used {
                ProgressView(value: Double(min(used, turn.limit)), total: Double(turn.limit))
                    .tint(color)
                    .frame(maxWidth: .infinity)
            }
            Text("Calls & P2P chats that go through the relay, since the 1st of the month (UTC), against Cloudflare's free 1,000GB/month (shared with its SFU). This number is approximate.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
            if level == .full {
                Text("The allowance is used up: video in calls is off on relayed paths until next month. Voice, and video on direct calls, go on.")
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.danger)
            }
        }
    }

    /// The level colours of the web — secondary for ok, amber for attn, red for
    /// full. Same words, system colours.
    private func levelColor(_ level: UsageLevel) -> Color {
        switch level {
        case .ok: return Cha7Palette.muted
        case .attn: return Cha7Palette.yellow
        case .full: return Cha7Palette.danger
        }
    }

    /// The stamp the web writes: the time of the answer, in the device's own
    /// timezone (the server sends an epoch-ms instant).
    private func timeText(_ at: Int64) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        df.timeZone = .current
        return df.string(from: Date(timeIntervalSince1970: Double(at) / 1000))
    }
}
