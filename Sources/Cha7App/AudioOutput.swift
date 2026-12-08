// The speaker of a call: the devices the sound can go out through.
//
// The web client lets the user choose where the sound of the call comes out
// (`setSinkId` on the audio track). WebRTC on macOS has no such thing: the
// sound always goes through the default device of the system. So the native
// way of doing it is the one the system's own sound panel does: change the
// default output device with CoreAudio.
//
// It is the whole system that changes, not only this app: every app that
// follows the default output goes with it, and the system remembers the
// new one.

import CoreAudio
import Foundation

/// One device the sound can go out through.
public struct AudioOutputDevice: Identifiable, Sendable, Equatable {
    /// The id the system gives to the device.
    public let id: UInt32
    /// The name the system shows for it.
    public let name: String
    /// Whether the sound goes out through it now.
    public let isDefault: Bool

    public init(id: UInt32, name: String, isDefault: Bool) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

/// The devices the sound can go out through, and the one that carries it.
@MainActor
public enum AudioOutput {
    /// Every device that can play sound: the one the sound goes out through
    /// now first, then the rest in the system's own order.
    public static func devices() -> [AudioOutputDevice] {
        AudioOutputList.ordered(rawDevices())
    }

    /// The device the sound goes out through now (nil if there is none).
    public static var current: AudioOutputDevice? {
        devices().first { $0.isDefault }
    }

    /// Makes that device the default output of the system. false when it could not.
    @discardableResult
    public static func setDefault(_ id: UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(id)
        let status = withUnsafeMutablePointer(to: &device) { pointer in
            AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                       UInt32(MemoryLayout<AudioObjectID>.size),
                                       UnsafeMutableRawPointer(pointer))
        }
        return status == noErr
    }

    // MARK: - What the system says

    /// Every device of the system, with the default one marked.
    ///
    /// Only the devices that can play sound are kept: a microphone has
    /// streams of its own, but none that come out.
    private static func rawDevices() -> [AudioOutputList.Raw] {
        let defaultId = defaultDeviceId()
        var out: [AudioOutputList.Raw] = []
        for id in deviceIds() where hasOutputStreams(id) {
            out.append(AudioOutputList.Raw(id: UInt32(id), name: name(of: id),
                                           isDefault: id == defaultId))
        }
        return out
    }

    /// Every device the system knows, in the system's own order.
    private static func deviceIds() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                              &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = ids.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudioHardwareBadPropertySizeError }
            return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                              &size, UnsafeMutableRawPointer(base))
        }
        guard status == noErr else { return [] }
        return ids
    }

    /// Whether that device can play sound: it has streams that come out.
    private static func hasOutputStreams(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return false }
        return size >= UInt32(MemoryLayout<AudioObjectID>.size)
    }

    /// The device the sound goes out through now.
    private static func defaultDeviceId() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &id) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size,
                                        UnsafeMutableRawPointer(pointer))
        }
        guard status == noErr, id != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return id
    }

    /// The name the system gives to that device.
    ///
    /// The system hands the name over and the caller has to give it back, so
    /// it is taken as owned and left to the garbage collector.
    private static func name(of id: AudioObjectID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString>.size)
        var unmanaged: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &unmanaged) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size,
                                       UnsafeMutableRawPointer(pointer))
        }
        guard status == noErr, let unmanaged else { return "" }
        let owned = unmanaged.takeRetainedValue()
        return owned as String
    }
}

/// The list of the devices as it is shown, apart from the system.
///
/// The rule is here, and not in the part that talks to CoreAudio, so it can
/// be checked without a sound card.
enum AudioOutputList {
    /// A device, as the system gives it.
    struct Raw: Equatable, Sendable {
        /// The id the system gives to the device.
        let id: UInt32
        /// The name the system shows for it.
        let name: String
        /// Whether the sound goes out through it now.
        let isDefault: Bool
    }

    /// The devices in the order they are shown, with the names they get.
    ///
    /// The device the sound goes out through now goes first, the rest keep
    /// the order of the system. The names are trimmed, a device without a
    /// name is "Unknown device", and two devices with the same name are told
    /// apart with a number, so the menu can show which is which.
    static func ordered(_ raw: [Raw]) -> [AudioOutputDevice] {
        var rest = raw
        var first: [Raw] = []
        if let index = rest.firstIndex(where: { $0.isDefault }) {
            first = [rest.remove(at: index)]
        }
        // Only one device is the default one.
        let list = first + rest.map { item in
            item.isDefault ? Raw(id: item.id, name: item.name, isDefault: false) : item
        }
        var seen: [String: Int] = [:]
        return list.map { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let count = (seen[name] ?? 0) + 1
            seen[name] = count
            // A device without a name is an unknown one, and stays that way:
            // the number is only for the devices that share a real name.
            if name.isEmpty {
                return AudioOutputDevice(id: item.id, name: "Unknown device", isDefault: item.isDefault)
            }
            let shown = count > 1 ? "\(name) (\(count))" : name
            return AudioOutputDevice(id: item.id, name: shown, isDefault: item.isDefault)
        }
    }
}
