// The safety number's screen: the sixty digits, the code that carries them,
// and the mark that says I compared them.
//
// The web client shows it in the chat's info page (ChatView.svelte:2969); this
// app has no chat-info page, so it is a screen of its own, opened from the
// chat's menu. What it says is the web's, word for word where the web has
// words.

import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import Cha7Core

struct SafetyNumberView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// The chat this number is about.
    let peer: String

    /// Whether the camera is open on the other person's code.
    @State private var scanning = false

    private var chat: Contact? {
        model.chats.first { $0.pub == peer } ?? model.requests.first { $0.pub == peer }
    }

    /// The name the screen calls them by.
    private var name: String { chat?.displayName ?? peer }

    /// The sixty digits.
    private var number: String { model.safetyNumber(for: peer) }

    /// Whether I already compared them.
    private var verified: Bool { chat?.verified ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            digits
            qr
            explanation
            buttons
            mark
        }
        .padding(18)
        .frame(width: 420)
        .background(Cha7Palette.bg)
        .sheet(isPresented: $scanning) {
            SafetyScannerView(number: number, name: name) {
                model.setVerified(pub: peer, on: true)
            }
        }
    }

    // ---------- the title ----------

    /// The web's label: an icon and the words, quiet.
    private var header: some View {
        HStack(spacing: 6) {
            FaIcon("shield", size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
            Text("Safety number")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                FaIcon("close", size: 13.6)
                    .foregroundStyle(Cha7Palette.muted)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
    }

    // ---------- the digits ----------

    /// Twelve groups of five digits, four to a row, centred: the web's
    /// .safety (a grid of four columns), so the two clients read alike.
    private var digits: some View {
        let groups = number.split(separator: " ").map(String.init)
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(62), spacing: 12), count: 4),
                          spacing: 6) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Text(group)
                    .font(Cha7Type.body)
                    .tracking(0.8)
                    .foregroundStyle(Cha7Palette.text)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // ---------- the code ----------

    /// The code, as the web draws it: a white square with the code in it,
    /// centred, at most 240 points wide.
    @ViewBuilder
    private var qr: some View {
        if let image = Cha7QR.image(for: Safety.qrText(number)) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: 224, height: 224)
                .padding(8)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: .infinity)
        }
    }

    // ---------- the words ----------

    /// The web's explanation, with the name in it: two chats can be called
    /// "Ana" and only one of them is this one.
    private var explanation: some View {
        Text("Ask \(name) to open this screen. If both numbers match, nobody swapped your contact links.")
            .font(Cha7Type.small)
            .foregroundStyle(Cha7Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // ---------- the buttons ----------

    /// The two buttons: the scanner (when there is a camera) and the mark.
    private var buttons: some View {
        HStack(spacing: 8) {
            if Cha7QR.cameraAvailable {
                Button {
                    scanning = true
                } label: {
                    Label {
                        Text("Scan their code")
                    } icon: {
                        FaIcon("qr", size: 13.6)
                    }
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
            }
            Button {
                model.setVerified(pub: peer, on: !verified)
            } label: {
                Label {
                    Text(verified ? "Remove verified" : "Mark as verified")
                } icon: {
                    FaIcon("verified", size: 13.6)
                }
                    .cha7Button(.ghost)
            }
            .buttonStyle(.plain)
        }
    }

    // ---------- the mark ----------

    /// The web's last line: what the mark means, and where it lives.
    private var mark: some View {
        HStack(alignment: .top, spacing: 6) {
            if verified {
                FaIcon("verified", size: 12.8)
                    .foregroundStyle(Cha7Palette.accent)
                Text("You marked this number as verified. The mark is kept on your devices only; \(name) isn't told.")
            } else {
                Text("Compared the numbers, in person or on a call? Mark it, and a tick shows next to the name. Only on your devices.")
            }
        }
        .font(Cha7Type.note)
        .foregroundStyle(Cha7Palette.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The code as a picture: the system's own generator (CoreImage), which is
/// the web's qrcode-generator without a dependency.
///
/// The correction level is M, the web's own (qr.ts): the number is short
/// enough that Q is not needed, and M reads better on a screen.
enum Cha7QR {
    /// The code of a text, as a picture. nil when there is no text.
    static func image(for text: String, scale: CGFloat = 8) -> NSImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Whether this Mac has a camera at all (the web's hasCamera): asked
    /// without a permission prompt, so the screen can decide what to offer.
    static var cameraAvailable: Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    /// One context for every code: a new one costs a lot of memory.
    private static let context = CIContext()
}
