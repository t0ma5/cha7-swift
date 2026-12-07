// The re-encoding of a file that is going out.
//
// The web re-encodes every audio file and every video before it seals them
// (`lib/transcode.ts`): the file is smaller, and what it says about the
// sender does not travel — the tags of an audio (artist, album, cover art,
// comments) and the metadata of a video (where and when it was filmed, the
// camera).
//
// The web does it with WebCodecs and Mediabunny; here it is AVFoundation:
// AVAssetReader reads the file and AVAssetWriter writes a new one with only
// the picture and the sound. Nothing else is written, so nothing else
// travels.

import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Cha7Core

/// The re-encoding of the files that go out.
enum MediaConvert {
    /// A video, re-encoded.
    struct Video: Sendable {
        /// The bytes of the new file.
        var bytes: Data
        /// The size of the picture, in px.
        var w: Int
        var h: Int
        /// The length, in seconds.
        var dur: Double
        /// The first frame, a small JPEG (base64url).
        var thumb: String?
    }

    /// An audio, re-encoded.
    struct Audio: Sendable {
        /// The bytes of the new file.
        var bytes: Data
        /// The type of the new file.
        var mime: String
        /// The length, in seconds.
        var dur: Double
    }

    /// Why a file could not be re-encoded (the web's `VideoError`).
    enum ConvertError: Error, Equatable {
        /// The file can not be read.
        case unreadable
        /// It does not fit: this is how many seconds would.
        case tooLong(fits: Int)
        /// The system could not do it.
        case failed
    }

    /// Is a re-encoding worth it? The web's rule: a file that comes out
    /// more than ten per cent bigger than the original is not used, and the
    /// original goes instead.
    static func isWorthIt(encoded: Int, original: Int) -> Bool {
        guard original > 0 else { return true }
        return encoded <= original * 11 / 10
    }

    /// The bitrate of a stereo audio, and of a mono one (the web's).
    static let stereoBitrate = 64_000
    static let monoBitrate = 40_000

    // MARK: - Video

    /// Re-encodes a video: a clip of at most 720p and 30 frames a second
    /// that fits the limit, and without the metadata of the original.
    ///
    /// nil when the file can not be read or does not fit: the web offers it
    /// as a plain file then, and so does the app.
    static func video(from url: URL, maxBytes: Int) async -> Result<Video, ConvertError> {
        await Task.detached(priority: .userInitiated) {
            await videoSync(from: url, maxBytes: maxBytes)
        }.value
    }

    /// The re-encoding of a video, off the main thread.
    private static func videoSync(from url: URL, maxBytes: Int) async -> Result<Video, ConvertError> {
        let asset = AVURLAsset(url: url)
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video),
              let track = videoTracks.first else { return .failure(.unreadable) }
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let duration = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
        let size = displaySize(of: track)
        guard size.width >= 2, size.height >= 2, duration.isFinite, duration > 0 else {
            return .failure(.unreadable)
        }

        // The plan is the web's (`Cha7Core/VideoPlan`): the size on screen,
        // the bitrate and the frames a second.
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
        let planned = VideoPlan.plan(dur: duration, w: Int(size.width), h: Int(size.height),
                                     hasAudio: !audioTracks.isEmpty, maxBytes: maxBytes,
                                     srcBytes: bytes ?? nil, fps: frames(of: track))
        guard case .ok(let plan) = planned else {
            if case .tooLong(let fits) = planned { return .failure(.tooLong(fits: fits)) }
            return .failure(.unreadable)
        }

        // The new file.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cha7-video-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        } catch {
            return .failure(.failed)
        }

        // The picture: the rotation of the phone is baked into the frames
        // (the web's `allowTransformationMetadata: false`), and the size is
        // the one of the plan.
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: plan.w, height: plan.h)
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, plan.fps.rounded())))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(scaled(of: track, to: plan.w, h: plan.h), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.layerInstructions = [layer]
        // The instruction covers the whole clip (without a time range the
        // composition is not valid).
        instruction.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
        composition.instructions = [instruction]
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [track],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { return .failure(.failed) }
        reader.add(videoOutput)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: plan.w,
            AVVideoHeightKey: plan.h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: plan.video,
                AVVideoMaxKeyFrameIntervalKey: 3,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { return .failure(.failed) }
        writer.add(videoInput)

        // The sound: it is dropped when the plan says so, and never silent
        // without saying so.
        var audioInput: AVAssetWriterInput?
        var audioOutput: AVAssetReaderTrackOutput?
        if plan.audio > 0, let audioTrack = audioTracks.first {
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            guard reader.canAdd(output) else { return .failure(.failed) }
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: plan.mono ? 1 : 2,
                AVEncoderBitRateKey: plan.audio,
            ])
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { return .failure(.failed) }
            writer.add(input)
            audioInput = input
            audioOutput = output
        }

        guard reader.startReading() else { return .failure(.unreadable) }
        guard writer.startWriting() else { return .failure(.failed) }
        writer.startSession(atSourceTime: .zero)

        // The samples: both tracks are read at the same time, each one into
        // its own input.
        let group = DispatchGroup()
        var pumps: [Pump] = [Pump(input: videoInput, output: videoOutput, group: group)]
        if let audioInput, let audioOutput {
            pumps.append(Pump(input: audioInput, output: audioOutput, group: group))
        }
        let queue = DispatchQueue(label: "app.cha7.mac.transcode")
        for pump in pumps { pump.start(on: queue) }
        await waitFor(group)

        guard !pumps.contains(where: { $0.failed }), writer.status == .writing else {
            return .failure(.failed)
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { return .failure(.failed) }

        // The file that was written.
        guard let data = try? Data(contentsOf: tmp), !data.isEmpty else { return .failure(.failed) }
        guard data.count <= maxBytes else { return .failure(.tooLong(fits: 0)) }

        return .success(Video(bytes: data, w: plan.w, h: plan.h, dur: max(1, duration.rounded()),
                              thumb: await thumb(of: asset, plan: plan)))
    }

    /// Waits for the pumps to finish, without blocking the thread of the
    /// caller (the group can not be waited on in an async context).
    private static func waitFor(_ group: DispatchGroup) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                group.wait()
                continuation.resume()
            }
        }
    }

    /// The size the track is shown at: the rotation included.
    private static func displaySize(of track: AVAssetTrack) -> CGSize {
        let rect = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    /// The transform that puts the track (rotated as it is) into the size of
    /// the plan, without ever making it bigger.
    private static func scaled(of track: AVAssetTrack, to w: Int, h: Int) -> CGAffineTransform {
        let size = displaySize(of: track)
        guard size.width > 0, size.height > 0 else { return .identity }
        let scale = min(Double(w) / size.width, Double(h) / size.height)
        let rect = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        // The rotation first, then the move to the origin, then the size:
        // a concatenation applies what is on the right first.
        return CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(track.preferredTransform)
    }

    /// The frames a second of the source, when it says.
    private static func frames(of track: AVAssetTrack) -> Double? {
        guard track.nominalFrameRate > 0 else { return nil }
        return Double(track.nominalFrameRate)
    }

    /// The first frame as a small JPEG (base64url), the largest that fits
    /// the payload (the web's `VIDEO_THUMB_SIDES`).
    private static func thumb(of asset: AVAsset, plan: VideoPlan.Plan) async -> String? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for side in VideoPlan.thumbSides {
            generator.maximumSize = CGSize(width: side, height: side)
            guard let image = try? await generator.image(at: .zero).image else { continue }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { continue }
            let bytes = data as Data
            if bytes.count <= VideoPlan.thumbBytes { return Base64URL.encode(bytes) }
        }
        return nil
    }

    // MARK: - Audio

    /// Re-encodes an audio: AAC in an m4a, without the tags of the original.
    ///
    /// nil when the file can not be read: the original goes then (without its
    /// ID3, if it is an mp3), as in the web.
    static func audio(from url: URL) async -> Audio? {
        await Task.detached(priority: .userInitiated) {
            await audioSync(from: url)
        }.value
    }

    /// The re-encoding of an audio, off the main thread.
    private static func audioSync(from url: URL) async -> Audio? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let track = tracks.first else { return nil }
        let duration = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
        guard duration.isFinite, duration > 0 else { return nil }

        let channels = channels(of: track)
        let mono = channels == 1

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cha7-audio-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: tmp, fileType: .m4a)
        } catch {
            return nil
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)

        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: mono ? monoBitrate : stereoBitrate,
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { return nil }
        writer.add(input)

        guard reader.startReading(), writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        let pump = Pump(input: input, output: output, group: group)
        pump.start(on: DispatchQueue(label: "app.cha7.mac.transcode"))
        await waitFor(group)
        guard !pump.failed, writer.status == .writing else { return nil }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { return nil }
        guard let data = try? Data(contentsOf: tmp), !data.isEmpty else { return nil }
        // A re-encoding that is clearly bigger is not worth it: the original
        // goes instead (the web's rule: ten per cent more and the original
        // is kept).
        let original = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int) ?? 0
        guard isWorthIt(encoded: data.count, original: original) else { return nil }

        return Audio(bytes: data, mime: "audio/x-m4a", dur: duration.rounded())
    }

    /// The channels of a track (one or two: the web sends at most two).
    private static func channels(of track: AVAssetTrack) -> Int {
        guard let first = track.formatDescriptions.first else { return 2 }
        let desc = first as! CMAudioFormatDescription
        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else {
            return 2
        }
        return min(2, max(1, Int(asbd.mChannelsPerFrame)))
    }

    // MARK: - The samples

    /// One track of the conversion: the reader gives the samples and the
    /// writer takes them.
    ///
    /// The two ends are asked for their data when they are ready for it
    /// (the pattern of AVFoundation), and each one is finished once.
    final class Pump: @unchecked Sendable {
        private let input: AVAssetWriterInput
        private let output: AVAssetReaderOutput
        private let group: DispatchGroup
        private let lock = NSLock()
        private var finished = false
        /// Something went wrong (the writer said no).
        private(set) var failed = false

        init(input: AVAssetWriterInput, output: AVAssetReaderOutput, group: DispatchGroup) {
            self.input = input
            self.output = output
            self.group = group
        }

        /// Reads the samples until the track ends.
        func start(on queue: DispatchQueue) {
            group.enter()
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else {
                        finish()
                        return
                    }
                    if !input.append(sample) {
                        lock.lock()
                        failed = true
                        lock.unlock()
                        finish()
                        return
                    }
                }
            }
        }

        /// The track is done: the input is closed and the group let go.
        private func finish() {
            lock.lock()
            let already = finished
            finished = true
            lock.unlock()
            guard !already else { return }
            input.markAsFinished()
            group.leave()
        }
    }
}
