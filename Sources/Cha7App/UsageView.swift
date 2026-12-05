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
                ForEach(answer.lines, id: \.key) { line in
                    lineView(line, answer: answer)
                }
            }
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
        } else if line.key == .doRequests, line.used != nil {
            Text("This counts every incoming WebSocket message. The limit counts 20 of them as one, so the real figure can be lower.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
        }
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
        if let worker = parts.worker {
            pieces.append("The Worker cha7-inbox: \(usageCount(Double(worker))).")
        }
        return pieces.joined(separator: " ")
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
