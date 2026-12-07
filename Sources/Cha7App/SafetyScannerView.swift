// "Scan their code": the camera looks for the QR code on the other person's
// safety-number screen.
//
// The web's SafetyScan.svelte: the same number as mine means the mark; another
// number is a clear warning and nothing is marked; anything else is not a
// safety code at all. The camera is off as soon as there is an answer, on
// Close, and when the screen goes away.

import SwiftUI
import AppKit
import AVFoundation
import Cha7Core

/// The screen that reads the other person's code.
struct SafetyScannerView: View {
    /// My own number for this chat (the sixty digits as shown).
    let number: String
    /// The other person's name, in the words of the screen.
    let name: String
    /// The numbers are the same: the caller marks the contact verified.
    let onMatch: () -> Void
    /// The screen is closed.
    let onClose: () -> Void

    @StateObject private var scanner: SafetyScanner
    @Environment(\.dismiss) private var dismiss

    init(number: String, name: String, onMatch: @escaping () -> Void, onClose: @escaping () -> Void = {}) {
        self.number = number
        self.name = name
        self.onMatch = onMatch
        self.onClose = onClose
        _scanner = StateObject(wrappedValue: SafetyScanner(number: number))
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            stage
            foot
        }
        .frame(width: 520, height: 540)
        .background(Color.black)
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
        .onChange(of: scanner.phase) { _, phase in
            // The numbers are the same: the contact is marked, and the screen
            // says so (the web's onMatch).
            if phase == .match { onMatch() }
        }
    }

    // ---------- the bar ----------

    /// The title and the way out.
    private var bar: some View {
        HStack(spacing: 8) {
            Text("Scan \(name)'s code")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            Button {
                close()
            } label: {
                FaIcon("close", size: 13.6)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // ---------- the picture ----------

    /// The camera, with a square where the code is meant to be.
    private var stage: some View {
        ZStack {
            CameraPreview(session: scanner.session)
            if scanner.phase == .scan {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 3)
                    .frame(width: 260, height: 260)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // ---------- the words ----------

    /// What the screen says, in the web's words.
    private var foot: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch scanner.phase {
            case .scan:
                Text("Ask \(name) to open this chat's info on their phone and show the code under Safety number.")
                    .font(Cha7Type.small)
                    .foregroundStyle(.white)
                if !scanner.hint.isEmpty {
                    Text(scanner.hint)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.yellow)
                }
                Button("Cancel") { close() }
                    .cha7Button(.ghost)
                    .buttonStyle(.plain)
            case .match:
                Label {
                    Text("The numbers match. \(name) is marked as verified.")
                } icon: {
                    FaIcon("verified", size: 16)
                }
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.accent)
                Button("Done") { close() }
                    .cha7Button(.primary)
                    .buttonStyle(.plain)
            case .mismatch:
                Label {
                    Text("Doesn't match. Don't trust this chat until you've checked why.")
                } icon: {
                    FaIcon("warn", size: 16)
                }
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.danger)
                Text("Nothing was marked. Make sure \(name) showed the code of the chat with you, then scan again. If it still doesn't match, a key may have been swapped: compare the digits in person.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                HStack(spacing: 8) {
                    Button("Scan again") { scanner.start() }
                        .cha7Button(.primary)
                        .buttonStyle(.plain)
                    Button("Close") { close() }
                        .cha7Button(.ghost)
                        .buttonStyle(.plain)
                }
            case .failed:
                Label {
                    Text(scanner.error)
                } icon: {
                    FaIcon("warn", size: 16)
                }
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.danger)
                HStack(spacing: 8) {
                    Button("Try again") { scanner.start() }
                        .cha7Button(.primary)
                        .buttonStyle(.plain)
                    Button("Close") { close() }
                        .cha7Button(.ghost)
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Cha7Palette.panel)
    }

    private func close() {
        scanner.stop()
        onClose()
        dismiss()
    }
}

/// The camera behind the scanner.
///
/// It answers one question: what does the code in front of it say about my own
/// number (the web's judgeSafetyScan). The same number, another number, or
/// not a safety code at all.
@MainActor
final class SafetyScanner: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    /// Where the scan is.
    enum Phase {
        /// Looking.
        case scan
        /// The code is my own number: the contact is marked.
        case match
        /// The code is another number: nothing is marked.
        case mismatch
        /// The camera could not be opened.
        case failed
    }

    @Published private(set) var phase: Phase = .scan
    /// What the last code said, when it was not a safety code at all.
    @Published private(set) var hint = ""
    /// Why the camera is not there.
    @Published private(set) var error = ""

    /// The session the picture comes from.
    let session = AVCaptureSession()
    /// My own number, the one a scanned code is compared with.
    private let number: String
    /// Whether the camera was already set up.
    private var configured = false
    /// The session is started and stopped off the main thread: it blocks.
    private let queue = DispatchQueue(label: "app.cha7.mac.camera")

    init(number: String) {
        self.number = number
    }

    /// Opens the camera and starts looking.
    func start() {
        hint = ""
        error = ""
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.configure()
                    } else {
                        self.fail("cha7 is not allowed to use the camera. Allow it in System Settings, or compare the digits.")
                    }
                }
            }
        default:
            fail("cha7 is not allowed to use the camera. Allow it in System Settings, or compare the digits.")
        }
    }

    /// The camera is off. Safe to call more than once.
    func stop() {
        guard session.isRunning else { return }
        queue.async { [session] in session.stopRunning() }
    }

    /// The camera could not be opened: the screen says why.
    private func fail(_ text: String) {
        error = text
        phase = .failed
        stop()
    }

    /// The camera, opened and looking for codes.
    private func configure() {
        if configured {
            queue.async { [session] in session.startRunning() }
            return
        }
        guard let device = AVCaptureDevice.default(for: .video) else {
            fail("No camera found. Compare the digits instead.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            session.sessionPreset = .high
            if session.canAddInput(input) { session.addInput(input) }
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
            }
            session.commitConfiguration()
            configured = true
        } catch {
            fail("Can't open the camera. Compare the digits instead.")
            return
        }
        queue.async { [session] in session.startRunning() }
    }

    /// What a code says about my own number.
    private func read(_ text: String) {
        switch Safety.judge(text, number: number) {
        case .other:
            // Not a safety code: the scan goes on.
            hint = "That isn't a cha7 safety code. Scan the one on their Safety number screen."
        case .match:
            phase = .match
            stop()
        case .mismatch:
            phase = .mismatch
            stop()
        }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput,
                                    didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let text = object.stringValue else { return }
        Task { @MainActor [weak self] in self?.read(text) }
    }
}

/// The camera's picture: the system's own preview layer.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ nsView: CameraPreviewView, context: Context) {}
}

/// The view the preview layer draws in.
final class CameraPreviewView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.addSublayer(previewLayer)
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}
