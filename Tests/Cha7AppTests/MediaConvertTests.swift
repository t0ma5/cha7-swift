// The re-encoding of the files that go out: a video that is a short clip
// without the metadata of the original, and an audio without its tags.

import AVFoundation
import CoreVideo
import Foundation
import XCTest
@testable import Cha7App
@testable import Cha7Core

final class MediaConvertTests: XCTestCase {
    /// A folder of its own for the files of the test.
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cha7-convert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - The files of the test

    /// A short video with a title in it: the metadata that must not travel.
    private func makeVideo(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 240,
            ])
        writer.add(input)

        // The metadata: a title and a creation date, as a camera leaves.
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = "a title that says a lot" as NSString
        title.extendedLanguageTag = "und"
        let created = AVMutableMetadataItem()
        created.identifier = .commonIdentifierCreationDate
        created.value = "2026-01-02T03:04:05Z" as NSString
        created.extendedLanguageTag = "und"
        writer.metadata = [title, created]

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { continue }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let space = CGColorSpaceCreateDeviceRGB()
                if let ctx = CGContext(data: base, width: 320, height: 240, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
                    ctx.setFillColor(red: CGFloat(i) / 30, green: 0.3, blue: 0.6, alpha: 1)
                    ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    /// A short audio with a title and an artist in it: the tags that must
    /// not travel.
    private func makeAudio(at url: URL) async throws {
        // A second of a tone, as a wav (sixteen bits, two channels).
        let wav = folder.appendingPathComponent("tone.wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: wav, settings: settings,
                                  commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = 48_000
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                           frameCapacity: AVAudioFrameCount(frames)) else {
            return XCTFail("no buffer")
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        if let channels = buffer.int16ChannelData {
            for i in 0..<frames {
                let value = Int16(sin(Double(i) / 20) * 8000)
                channels[0][i] = value
                channels[1][i] = value
            }
        }
        try file.write(from: buffer)
        // The wav is closed: its header says how long it is, and the reader
        // needs that.
        try file.close()

        // And it as an m4a with tags: the title and the artist of a song.
        let asset = AVURLAsset(url: wav)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { return XCTFail("no sound in the wav") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 64_000,
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = "a song" as NSString
        title.extendedLanguageTag = "und"
        let artist = AVMutableMetadataItem()
        artist.identifier = .commonIdentifierArtist
        artist.value = "a singer" as NSString
        artist.extendedLanguageTag = "und"
        writer.metadata = [title, artist]
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        reader.startReading()
        var appended = 0
        while let sample = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            if !input.append(sample) { break }
            appended += 1
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

    }

    // MARK: - The tests

    /// A video goes out as a video, and its metadata stays here.
    func testAVideoGoesAsAVideoWithoutItsMetadata() async throws {
        let url = folder.appendingPathComponent("clip.mp4")
        try await makeVideo(at: url)
        let source = AVURLAsset(url: url)
        let sourceMetadata = try await source.load(.commonMetadata)
        XCTAssertFalse(sourceMetadata.isEmpty, "the video of the test has metadata in it")


        guard case .success(let video) = await MediaConvert.video(from: url, maxBytes: 5_000_000) else {
            return XCTFail("the video was not converted")
        }
        XCTAssertEqual(video.w, 320)
        XCTAssertEqual(video.h, 240)
        XCTAssertEqual(video.dur, 1, "a second of video is a second")
        XCTAssertLessThanOrEqual(video.bytes.count, 5_000_000)
        XCTAssertNotNil(video.thumb, "the first frame travels as the preview")

        // The new file is a video, and it says nothing about the sender.
        let out = folder.appendingPathComponent("out.mp4")
        try video.bytes.write(to: out)
        let asset = AVURLAsset(url: out)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1, "the new file has a picture")
        let metadata = try await asset.load(.commonMetadata)
        XCTAssertTrue(metadata.isEmpty, "the metadata of the original does not travel")
    }

    /// An audio goes out without its tags.
    func testAnAudioGoesWithoutItsTags() async throws {
        let url = folder.appendingPathComponent("song.m4a")
        try await makeAudio(at: url)
        let source = AVURLAsset(url: url)
        let sourceMetadata = try await source.load(.commonMetadata)
        XCTAssertFalse(sourceMetadata.isEmpty, "the audio of the test has tags in it")

        guard let audio = await MediaConvert.audio(from: url) else {
            return XCTFail("the audio was not converted")
        }
        XCTAssertEqual(audio.mime, "audio/x-m4a")
        XCTAssertEqual(audio.dur, 1)

        let out = folder.appendingPathComponent("out.m4a")
        try audio.bytes.write(to: out)
        let asset = AVURLAsset(url: out)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1, "the new file has a sound")
        let metadata = try await asset.load(.commonMetadata)
        XCTAssertTrue(metadata.isEmpty, "the tags of the original do not travel")
    }

    /// A file that is not a video is not converted into one.
    func testAFileThatIsNotAVideoIsLeftAlone() async throws {
        let url = folder.appendingPathComponent("notes.txt")
        try Data("not a video".utf8).write(to: url)
        let video = await MediaConvert.video(from: url, maxBytes: 1_000_000)
        if case .success = video { XCTFail("a text file is not a video") }
    }
}
