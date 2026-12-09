// The screen of this Mac, shared with the other side of a call.
//
// The web shares it with the browser's own API (`getDisplayMedia`) and the
// caps of `web/src/lib/callvideo.ts`: a screen gets more pixels and fewer
// pictures a second than a camera, because the text has to stay readable —
// up to 1080p at 15 a second, and 720p at 5 through a relay.
//
// Here the system does the work: ScreenCaptureKit gives the frames of a
// display, and they go into the call as the frames of a track. Nothing
// leaves this Mac except those frames, and they go over the same channel
// the call uses (WebRTC, encrypted end to end).
//
// The permission is the system's: the first time a screen is shared, macOS
// asks for the Screen Recording permission for this app.

import AVFoundation
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import WebRTC

/// Why a screen could not be shared.
enum ScreenShareError: Error {
    /// The system did not let the app share anything.
    case notAllowed
    /// There was no screen to share.
    case noScreen
    /// The capture could not be started.
    case failed(String)

    /// The line the call screen says (the web's own words).
    var line: String {
        switch self {
        case .notAllowed:
            return "The system did not let cha7 share the screen."
        case .noScreen:
            return "There is no screen to share."
        case .failed:
            return "The screen could not be shared."
        }
    }

    /// The line for an error of the capture (the web's own words).
    static func note(for error: Error) -> String {
        if let error = error as? ScreenShareError { return error.line }
        return "Couldn't share the screen."
    }
}

/// The capture of a screen, as the frames of a track.
///
/// The track is what the connection sends: it takes the place of the
/// camera's while the screen is shared (the web's `toggleScreen`).
final class ScreenShare: NSObject, SCStreamOutput {
    /// The frames go here.
    let source: RTCVideoSource
    /// The track the other side sees.
    let track: RTCVideoTrack

    private var stream: SCStream?
    /// The capturer that carries the frames to the source (the framework's
    /// own recipe: the source is its delegate).
    private var capturer: RTCVideoCapturer?

    override init() {
        source = RTCPeer.factory.videoSource()
        track = RTCPeer.factory.videoTrack(with: source, trackId: "screen0")
        super.init()
        capturer = RTCVideoCapturer(delegate: source)
    }

    /// Starts the capture of the first display of this Mac.
    func start() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.current
        } catch {
            throw ScreenShareError.notAllowed
        }
        guard let display = content.displays.first else { throw ScreenShareError.noScreen }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        // The web's screen cap: 1920 at the long side, 15 pictures a second.
        config.width = 1920
        config.height = 1080
        config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        config.showsCursor = true
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(self, type: .screen,
                                       sampleHandlerQueue: DispatchQueue(label: "cha7.screen"))
            try await stream.startCapture()
        } catch {
            throw ScreenShareError.failed(error.localizedDescription)
        }
        self.stream = stream
    }

    /// Stops the capture.
    func stop() {
        let stream = self.stream
        self.stream = nil
        stream?.stopCapture(completionHandler: nil)
    }

    /// The frames of the screen go into the track.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let seconds = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels),
                                   rotation: RTCVideoRotation(rawValue: 0)!,
                                   timeStampNs: Int64(seconds * 1_000_000_000))
        // The source is the delegate of the capturer: this is how the
        // framework is told that a frame is ready.
        guard let capturer else { return }
        source.capturer(capturer, didCapture: frame)
    }
}
