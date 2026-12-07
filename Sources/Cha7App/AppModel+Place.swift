// A place and a contact, sent into the open chat.
//
// A place is one reading of where this device is, sent as numbers inside
// an encrypted message: no map is drawn and nothing is loaded from
// anywhere. The bubble shows the coordinates as text, and only a tap on
// "Open in …" hands them to a maps app. Never a live location.
//
// A contact is a key and a name: the other side sees a card with an
// "Add" button, and never adds anyone by itself.
//
// The port of the web client's `lib/location.ts` and of the "Place" and
// "Contact" items of its attach menu.

import AppKit
import CoreLocation
import Cha7Core

/// Where this device is, once (the web's `currentPosition`).
///
/// The reading is rounded to five decimals (about a metre: the reading
/// is never more exact than that) and the accuracy is whole metres.
final class LocationReader: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let manager = CLLocationManager()
    /// The answer, in a box with a lock: the reading comes from another
    /// thread and the model asks for it from the main one.
    private let box = LocationBox()
    /// The reading, when it came.
    var reading: Payload.LocInfo? { box.reading }
    /// The words when it did not come.
    var failure: String? { box.failure }
    /// Whether the person has been asked already.
    private var asked = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// Asks where this device is. The system asks the person the first
    /// time (and only then).
    func ask() {
        if manager.authorizationStatus == .notDetermined {
            asked = true
            manager.requestWhenInUseAuthorization()
            return
        }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            box.setFailure("Location is blocked. Allow it for cha7 in System Settings.")
            return
        }
        manager.requestLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard asked else { return }
        asked = false
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            box.setFailure("Location is blocked. Allow it for cha7 in System Settings.")
            return
        }
        manager.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let here = locations.last else {
            box.setFailure("The device gave no usable position.")
            return
        }
        let lat = Cha7Protocol.roundCoord(here.coordinate.latitude)
        let lon = Cha7Protocol.roundCoord(here.coordinate.longitude)
        let acc = Double(min(Cha7Protocol.maxLocAcc, max(0, Double(here.horizontalAccuracy).rounded(.up))))
        box.setReading(Payload.LocInfo(lat: lat == 0 ? 0 : lat, lon: lon == 0 ? 0 : lon, acc: acc))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        box.setFailure("Couldn't find your position.")
    }
}

@MainActor
extension AppModel {
    /// Sends where this device is (the web's "Place" item).
    ///
    /// The position is asked for at the moment the item is tapped, never
    /// before: the web asks the browser the same way.
    func sendLocation() {
        guard openPeer != nil else { return }
        let reader = LocationReader()
        cha7Location.set(reader)
        reader.ask()
        Task { @MainActor in
            // The answer comes on another turn of the run loop: the system
            // asks the person first, and the reading comes after that.
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(100))
                if let place = reader.reading {
                    await sendLocation(place)
                    cha7Location.set(nil)
                    return
                }
                if let failure = reader.failure {
                    errorText = failure
                    cha7Location.set(nil)
                    return
                }
            }
            errorText = "Finding your position took too long. Try again, outdoors or near a window."
            cha7Location.set(nil)
        }
    }

    /// The place, as a message of the open chat.
    private func sendLocation(_ place: Payload.LocInfo) async {
        guard let peer = openPeer, let store else { return }
        let ttl = timer(of: peer)
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = DeviceClock.now()
        let payload = Payload.location(.init(lat: place.lat, lon: place.lon, acc: place.acc,
                                              name: myName,
                                              ttl: ttl > 0 ? ttl : nil))
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: "loc", kind: .text, text: "",
                          ttl: ttl > 0 ? ttl : nil,
                          exp: ttl > 0 ? Cha7Expire.expiry(sent: ts, ttl: ttl, now: ts) : nil,
                          loc: place)
        _ = try? store.save(row)
        loadMessages()
        // The receipts waiting for this person ride along with the message.
        let error = await sendWithReceipts(to: peer, id: id, ts: ts, payload: payload)
        row.status = error == nil ? .sent : .failed
        _ = try? store.save(row)
        loadMessages()
        if let error { errorText = error.message }
    }

    /// Sends a contact card (the web's "Contact" item).
    ///
    /// The key is the one in the contact's link, and the name is the one
    /// they gave themselves (cleaned, because the other side's parser
    /// refuses a name that is not clean).
    func sendContactCard(pub: String, name: String) async {
        guard let peer = openPeer, let store else { return }
        guard let key = Base64URL.canonical(pub, bytes: 32) else {
            errorText = "That contact does not have a cha7 key."
            return
        }
        let ttl = timer(of: peer)
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = DeviceClock.now()
        let payload = Payload.contactCard(.init(pub: key, cname: Names.cleanName(name),
                                                 name: myName,
                                                 ttl: ttl > 0 ? ttl : nil))
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: "contact", kind: .text, text: "",
                          ttl: ttl > 0 ? ttl : nil,
                          exp: ttl > 0 ? Cha7Expire.expiry(sent: ts, ttl: ttl, now: ts) : nil,
                          card: Payload.CardInfo(pub: key, name: Names.cleanName(name)))
        _ = try? store.save(row)
        loadMessages()
        // The receipts waiting for this person ride along with the message.
        let error = await sendWithReceipts(to: peer, id: id, ts: ts, payload: payload)
        row.status = error == nil ? .sent : .failed
        _ = try? store.save(row)
        loadMessages()
        if let error { errorText = error.message }
    }
}

/// The reader's answer, in a box with a lock: the reading comes from
/// another thread, and the model asks for it from the main one.
final class LocationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _reading: Payload.LocInfo?
    private var _failure: String?

    /// Sets the reading.
    func setReading(_ v: Payload.LocInfo) {
        lock.lock()
        _reading = v
        lock.unlock()
    }

    /// Sets the words of a failure.
    func setFailure(_ v: String) {
        lock.lock()
        _failure = v
        lock.unlock()
    }

    var reading: Payload.LocInfo? {
        lock.lock()
        defer { lock.unlock() }
        return _reading
    }

    var failure: String? {
        lock.lock()
        defer { lock.unlock() }
        return _failure
    }
}
/// The one reader of the position, kept between the tap and the answer.
///
/// It is a box with a lock because the reading arrives on the thread
/// CoreLocation calls back on, and the model asks for it from the main
/// one.
final class LocationSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var _reader: LocationReader?

    /// The reader in use, if any.
    var reader: LocationReader? {
        lock.lock()
        defer { lock.unlock() }
        return _reader
    }

    /// Sets (or clears) the reader in use.
    func set(_ reader: LocationReader?) {
        lock.lock()
        _reader = reader
        lock.unlock()
    }
}

/// The slot of the position reader.
let cha7Location = LocationSlot()