// The connection of a call: the peer connection, the channel, the camera and
// the microphone.

// macOS has no WebRTC of its own, so the browser's is used (Google's, for
// macOS: `stasel/WebRTC`). This file is the app's side of it: the peer
// connection, the data channel, the local audio and video tracks, and the
// answer of the system when it asks for the camera or the microphone.

// What the web client does with it (`web/src/lib/rtc.ts`) is here too: the
// same STUN server, the same wait for the candidates (six seconds), and
// the same SDP that leaves when only a relay is allowed (the pure part is
// in the core: `Cha7Core/CallRules.swift`).

import Foundation
import AVFoundation
import WebRTC
import Cha7Core

/// How long the app waits for the candidates before it sends what it has.
public let gatherMs = 6_000
/// How long the app waits for the connection to open.
public let connectMs = 20_000

/// What the connection carries.
public enum RTCMedia: String, Sendable {
    /// Only the data channel: a P2P chat, or Nearby.
    case data
    /// The microphone and the data channel: a voice call.
    case voice
}

/// The state of one connection, as the app sees it.
public enum RTCState: String, Sendable {
    /// The offer is out.
    case offering
    /// Their offer came; the answer is being made.
    case answering
    /// The two are finding each other.
    case connecting
    /// They found each other.
    case connected
    /// They were lost and are being looked for.
    case reconnecting
    /// The path could not be found: the call is over.
    case failed
    /// It ended.
    case closed
}

/// The framework's relay is not `Sendable`, and the app only ever reads it
/// (the urls, the user and the password) to hand it to the peer connection.
extension RTCIceServer: @retroactive @unchecked Sendable {}

/// One connection of a call: to another device (1:1) or to another member of
/// a group's call.
///
/// The class is the app's half of the web's `call.svelte.ts`: what it does
/// with the offers and the answers, what it sends over the channel, and
/// what it draws. The rules that must be the web's are in the core.
public final class RTCPeer: NSObject, @unchecked Sendable {

    /// What the caller is told.
    public var onState: ((RTCState) -> Void)?
    /// What arrives over the channel, as a frame of the call.
    public var onFrame: ((CallFrame) -> Void)?
    /// What arrives over the channel, raw (the text of a P2P chat, of Nearby).
    /// What came over the channel of the data: the bytes, and whether they
    /// are the bytes of a file (the web tells the two apart with the binary
    /// flag of the channel).
    public var onMessage: ((Data, Bool) -> Void)?
    /// The channel of the data opens (true) or closes (false).
    public var onChannel: ((Bool) -> Void)?
    /// What the camera and the microphone give.
    public var onTrack: ((RTCAudioTrack?, RTCVideoTrack?) -> Void)?

    /// The peer connection itself.
    private var connection: RTCPeerConnection?
    /// The channel of the data (the chat of a P2P, the control of a call).
    private var channel: RTCDataChannel?
    /// The factory: one for the whole app.
    ///
    /// It is not Sendable (the framework is not), and it is only used from
    /// the app's own thread: the calls are made there.
    nonisolated(unsafe) static let factory = RTCPeerConnectionFactory()

    /// Whether the candidates are all in.
    private var gathered = false
    /// The candidates that came, in case they have to be added by hand.
    private var pendingCandidates: [RTCIceCandidate] = []

    /// The label of the channel: the chat of a P2P, or the call's own.
    private let label: String
    /// Whether only a relay is allowed.
    private let relay: CallRelay
    /// The relays to use, when there are any.
    private let relays: [RTCIceServer]
    /// What the connection carries.
    private let media: RTCMedia
    /// Whether a STUN server may be asked. A nearby chat asks none: it
    /// works with no server at all, only over the network the two share.
    private let stun: Bool

    /// The microphone's track, when it is on.
    private var audioTrack: RTCAudioTrack?
    /// The sender of the microphone's track (what takes it out again).
    private var audioSender: RTCRtpSender?
    /// The camera's track, when it is on.
    private var videoTrack: RTCVideoTrack?
    /// The sender of the camera's track.
    private var videoSender: RTCRtpSender?
    /// The camera behind it.
    private var capture: RTCCameraVideoCapturer?
    /// The capture of the shared screen, when it is on.
    private var screen: ScreenShare?

    public init(label: String = "cha7", relay: CallRelay = .direct, relays: [RTCIceServer] = [], media: RTCMedia = .data,
                stun: Bool = true) {
        self.label = label
        self.relay = relay
        self.relays = relays
        self.media = media
        self.stun = stun
        super.init()
    }

    /// The SDP that goes out, once the candidates are in.
    ///
    /// nil when only a relay is allowed and no relay candidate was found:
    /// then nothing goes out.
    public func localSdp() -> String? {
        guard let sdp = connection?.localDescription?.sdp else { return nil }
        return outgoingSdp(sdp, relay: relay)
    }

    /// Whether the candidates are all in.
    public var isGathered: Bool { gathered }

    /// Whether the channel of the data is open.
    public var isChannelOpen: Bool { channel?.readyState == .open }

    /// The state of the connection, as the app sees it.
    public var state: RTCState = .offering

    /// Whether my microphone is muted.
    public var isMuted: Bool { audioTrack?.isEnabled == false }

    /// Whether my camera is on.
    public var hasLocalVideo: Bool { videoTrack != nil }

    /// My camera, or my shared screen: the track the call screen draws small
    /// (the web's `calls.preview`). While the screen is shared, it is the
    /// screen that goes out and that is drawn.
    public var localVideoTrack: RTCVideoTrack? { screen?.track ?? videoTrack }

    /// Their camera: the track that arrived, so the call screen can draw it
    /// big (the web's `calls.video`).
    public private(set) var remoteVideoTrack: RTCVideoTrack?

    // ---------- the offer and the answer ----------

    /// Makes the offer and waits for the candidates.
    ///
    /// The gathering only starts once the local description is set, and the
    /// SDP that leaves is the one with the candidates in it: the web sends
    /// the whole thing at once (no trickle).
    public func makeOffer() async throws -> String {
        let connection = try openConnection()
        // The channel of the data has to be there before the offer: it is
        // what puts the `m=application` line in the SDP that leaves.
        if channel == nil { makeChannel(connection) }
        // And the microphone, when this connection carries a voice: the
        // offer has to open the audio line.
        if media == .voice, audioTrack == nil { addLocalAudio() }
        let sdp = try await makeDescription(connection, type: .offer)
        try await setLocal(connection, type: .offer, sdp: sdp)
        await waitForGathering()
        guard let out = localSdp() else { throw RTCError.nothingToSend }
        return out
    }

    /// Takes their offer and makes the answer.
    public func takeOffer(_ sdp: String) async throws -> String {
        let connection = try openConnection()
        // The microphone goes in before their description is set: the
        // answer then carries the audio line that their offer opened.
        if media == .voice, audioTrack == nil { addLocalAudio() }
        try await setRemote(connection, type: .offer, sdp: sdp)
        let answer = try await makeDescription(connection, type: .answer)
        try await setLocal(connection, type: .answer, sdp: answer)
        await waitForGathering()
        guard let out = localSdp() else { throw RTCError.nothingToSend }
        return out
    }

    /// Takes their answer.
    public func takeAnswer(_ sdp: String) async throws {
        guard let connection else { throw RTCError.noConnection }
        try await setRemote(connection, type: .answer, sdp: sdp)
    }

    /// Sends text over the channel of the data (the chat of a P2P, of
    /// Nearby).
    public func send(_ text: String) {
        guard let channel, channel.readyState == .open else { return }
        channel.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false))
    }

    /// Sends a frame over the channel of the data.
    ///
    /// false when the channel is not open or the frame is too big: then the
    /// caller has to fall back on the signalling.
    @discardableResult
    public func sendFrame(_ frame: CallFrame) -> Bool {
        guard let channel, channel.readyState == .open else { return false }
        guard let text = encodeCallFrame(frame) else { return false }
        channel.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false))
        return true
    }

    /// The call ends.
    public func close() {
        channel?.close()
        connection?.close()
        channel = nil
        connection = nil
        state = .closed
        onState?(.closed)
    }

    // ---------- the media of the running connection ----------

    /// The microphone's track goes into the connection.
    ///
    /// The system asks for the microphone the first time (the app asks
    /// before, with `requestMicrophone`); the track the factory makes is the
    /// one that draws from the system's own device.
    public func addLocalAudio() {
        guard let connection, audioTrack == nil else { return }
        let audio = RTCPeer.factory.audioTrack(withTrackId: "audio0")
        audioSender = connection.add(audio, streamIds: ["cha7"])
        audioTrack = audio
    }

    /// Mutes or unmutes the microphone.
    public func setMuted(_ muted: Bool) {
        audioTrack?.isEnabled = !muted
    }

    /// The camera goes into the connection.
    ///
    /// The offer that carries it is made after: the camera changes the
    /// running connection (`makeChangeOffer`).
    public func addLocalVideo() {
        guard let connection, videoTrack == nil else { return }
        let source = RTCPeer.factory.videoSource()
        let capturer = RTCCameraVideoCapturer(delegate: source)
        capture = capturer
        let video = RTCPeer.factory.videoTrack(with: source, trackId: "video0")
        videoSender = connection.add(video, streamIds: ["cha7"])
        videoTrack = video
        startCamera(capturer)
    }

    /// The screen goes out in place of the camera (the web's
    /// `toggleScreen`).
    ///
    /// The capture is made by the caller (the system asks for the
    /// permission), and its track is what the connection sends from now on.
    func startScreenShare(_ share: ScreenShare) {
        screen = share
        if let videoSender {
            // The camera is already in the connection: its track is swapped
            // for the screen's, and no new line goes out.
            videoSender.track = share.track
        } else if let connection {
            // There was no camera: the screen is a new line, and the offer
            // that carries it is made by the caller.
            videoSender = connection.add(share.track, streamIds: ["cha7"])
        }
    }

    /// The screen goes away: the camera takes its place again, if it was on.
    func stopScreenShare() {
        screen?.stop()
        screen = nil
        guard let videoSender else { return }
        if let videoTrack {
            videoSender.track = videoTrack
        } else {
            // There was no camera: the line goes out of the connection.
            _ = connection?.removeTrack(videoSender)
            self.videoSender = nil
        }
    }

    /// The camera goes out of the connection (its light goes out with it).
    ///
    /// While the screen is shared it is the screen that is going out, so
    /// the line stays in the connection.
    public func removeLocalVideo() {
        if screen == nil {
            if let videoSender { _ = connection?.removeTrack(videoSender) }
            videoSender = nil
        }
        videoTrack = nil
        capture?.stopCapture()
        capture = nil
    }

    /// The camera starts, if the system allows it.
    private func startCamera(_ capturer: RTCCameraVideoCapturer) {
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first else { return }
        guard let format = RTCCameraVideoCapturer.supportedFormats(for: device).first else { return }
        let fps = 30
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { return }
            capturer.startCapture(with: device, format: format, fps: fps) { error in
                if let error { NSLog("cha7: the camera did not start: \(error)") }
            }
        }
    }

    /// Asks the system for the microphone.
    public static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Asks the system for the camera.
    public static func requestCamera() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    // ---------- changing the running connection ----------

    /// A new offer for the connection that is already running: the camera
    /// adds a video line to it.
    ///
    /// The SDP goes over the call's own data channel, and the addresses are
    /// blanked (`changeSdp`): the path is already there.
    public func makeChangeOffer() async throws -> String {
        guard let connection else { throw RTCError.noConnection }
        let sdp = try await makeDescription(connection, type: .offer)
        try await setLocal(connection, type: .offer, sdp: sdp)
        guard let local = connection.localDescription?.sdp else { throw RTCError.noSdp }
        return changeSdp(local)
    }

    /// Their offer or answer for the running connection.
    ///
    /// An offer is answered here and the answer goes back; an answer ends
    /// it. nil: nothing to send back.
    public func takeChange(type: CallSdpKind, sdp: String) async throws -> String? {
        guard let connection else { throw RTCError.noConnection }
        try await setRemote(connection, type: type == .offer ? .offer : .answer, sdp: sdp)
        guard type == .offer else { return nil }
        let answer = try await makeDescription(connection, type: .answer)
        try await setLocal(connection, type: .answer, sdp: answer)
        guard let local = connection.localDescription?.sdp else { throw RTCError.noSdp }
        return changeSdp(local)
    }

    // ---------- the path ----------

    /// The statistics of the connection, as the web's `getStats()` gives them.
    public func stats() async -> [JSONValue] {
        guard let connection else { return [] }
        return await withCheckedContinuation { (cont: CheckedContinuation<[JSONValue], Never>) in
            connection.statistics { report in
                var out: [JSONValue] = []
                for stat in report.statistics.values {
                    var kv: [(key: String, value: JSONValue)] = [
                        ("id", .string(stat.id)),
                        ("type", .string(stat.type)),
                    ]
                    for (key, value) in stat.values {
                        kv.append((key, RTCPeer.jsonValue(of: value)))
                    }
                    out.append(.object(kv))
                }
                cont.resume(returning: out)
            }
        }
    }

    /// A value of the statistics, as JSON.
    private static func jsonValue(of value: NSObject) -> JSONValue {
        if let s = value as? String { return .string(s) }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        }
        return .null
    }

    // ---------- the connection ----------

    /// The peer connection, made once.
    private func openConnection() throws -> RTCPeerConnection {
        if let connection { return connection }
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.iceTransportPolicy = .all
        // A nearby chat asks no server: not even a STUN one, so the only
        // addresses that go into the code are the ones of this network.
        var servers: [RTCIceServer] = stun ? [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])] : []
        servers.append(contentsOf: relays)
        if relay == .only {
            // Only the relay: no address of this machine leaves.
            configuration.iceServers = relays
            configuration.iceTransportPolicy = .relay
        } else {
            configuration.iceServers = servers
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = RTCPeer.factory.peerConnection(with: configuration,
                                                           constraints: constraints,
                                                           delegate: self)
        else { throw RTCError.noConnection }
        self.connection = connection
        return connection
    }

    /// The channel of the data.
    ///
    /// It is made here, on the side that calls: the other side gets it in
    /// the delegate (`didOpen`).
    private func makeChannel(_ connection: RTCPeerConnection) {
        let configuration = RTCDataChannelConfiguration()
        configuration.isOrdered = true
        guard let channel = connection.dataChannel(forLabel: label, configuration: configuration) else { return }
        channel.delegate = self
        self.channel = channel
    }

    /// An offer or an answer, made by the system.
    private func makeDescription(_ connection: RTCPeerConnection, type: RTCSdpType) async throws -> String {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            let done: (RTCSessionDescription?, Error?) -> Void = { desc, error in
                if let error { cont.resume(throwing: error) }
                else if let desc { cont.resume(returning: desc.sdp) }
                else { cont.resume(throwing: RTCError.noSdp) }
            }
            if type == .offer { connection.offer(for: constraints, completionHandler: done) }
            else { connection.answer(for: constraints, completionHandler: done) }
        }
    }

    /// Waits for the candidates, up to the web's six seconds.
    private func waitForGathering() async {
        let deadline = Date().addingTimeInterval(Double(gatherMs) / 1000)
        while !gathered && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func setLocal(_ connection: RTCPeerConnection, type: RTCSdpType, sdp: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.setLocalDescription(RTCSessionDescription(type: type, sdp: sdp)) { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    private func setRemote(_ connection: RTCPeerConnection, type: RTCSdpType, sdp: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.setRemoteDescription(RTCSessionDescription(type: type, sdp: sdp)) { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }
}

/// The relay servers, or none after the wait: a slow answer for the
/// credentials must not leave the call hanging with nothing on screen.
///
/// - Parameter relays: asks the server for the relays (`fresh`: do not
///   trust a cached empty answer).
/// - Parameter relayOnly: only a relay is allowed, so it waits longer and
///   asks again.
public func waitRelays(_ relays: @escaping @Sendable (Bool) async -> [RTCIceServer], relayOnly: Bool) async -> [RTCIceServer] {
    let ms = relayOnly ? 10_000.0 : 3_000.0
    return await withTaskGroup(of: IceBox.self) { group in
        group.addTask { IceBox(servers: await relays(relayOnly)) }
        group.addTask {
            try? await Task.sleep(for: .milliseconds(Int(ms)))
            return IceBox(servers: [])
        }
        let first = await group.next() ?? IceBox(servers: [])
        group.cancelAll()
        return first.servers
    }
}

/// The relays of the server, carried between tasks: the framework's own
/// type is not `Sendable`.
private struct IceBox: @unchecked Sendable {
    let servers: [RTCIceServer]
}

/// What the system said, as its own words.
public enum RTCError: Error {
    /// The peer connection could not be made.
    case noConnection
    /// The system gave no SDP.
    case noSdp
    /// Relay only, and no relay candidate: there is nothing to send.
    case nothingToSend
}

// MARK: - The delegate of the peer connection

extension RTCPeer: RTCPeerConnectionDelegate {
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        let audio = stream.audioTracks.first
        let video = stream.videoTracks.first
        remoteVideoTrack = video
        onTrack?(audio, video)
    }
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        remoteVideoTrack = nil
    }
    public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        switch newState {
        case .checking:
            state = .connecting
            onState?(.connecting)
        case .connected, .completed:
            state = .connected
            onState?(.connected)
        case .failed:
            state = .failed
            onState?(.failed)
        case .disconnected:
            state = .reconnecting
            onState?(.reconnecting)
        default:
            break
        }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete { gathered = true }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        pendingCandidates.append(candidate)
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    /// The other side's channel: it is the one they made.
    public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.delegate = self
        channel = dataChannel
        // The channel of the other side arrives already open, so the state
        // change may have come before: the chat is told here.
        if dataChannel.readyState == .open { onChannel?(true) }
    }
}

// MARK: - The delegate of the channel

extension RTCPeer: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        // The channel that arrives from the other side is adopted when it
        // opens; the one made here is already in place.
        if dataChannel.readyState == .open {
            if channel == nil { channel = dataChannel }
            if channel === dataChannel { dataChannel.delegate = self }
            onChannel?(true)
        } else if dataChannel.readyState == .closed {
            onChannel?(false)
        }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        onMessage?(buffer.data, buffer.isBinary)
        guard let text = String(data: buffer.data, encoding: .utf8) else { return }
        guard let frame = parseCallFrame(text) else { return }
        onFrame?(frame)
    }
}
