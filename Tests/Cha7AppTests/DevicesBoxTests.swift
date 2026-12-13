// The box of the devices of the account: the list the hello brings, and
// what the `devseen` frame changes in it.
//
// The box is what the screen reads and what the driver's hooks write, so the
// rules are small but they must be right: a device that just connected is
// connected now, its "last seen" is the newer of the two, and a device the
// list does not know yet is added.

import XCTest
@testable import Cha7App
@testable import Cha7Core

final class DevicesBoxTests: XCTestCase {
    private func device(_ id: String, seen: Int = 100, on: Bool = false) -> Hello.Device {
        Hello.Device(id: id, added: 10, seen: seen, push: false, on: on)
    }

    /// The list the hello brings is the list the screen shows, with the
    /// server's own rule about the devices it forgets.
    func testTheListIsTheOneTheServerSent() {
        let box = Cha7DeviceBox()
        box.set([device("a"), device("b", on: true)], thisDevice: "a", forgetDays: 30)
        let snap = box.snapshot()
        XCTAssertEqual(snap.devices.count, 2)
        XCTAssertEqual(snap.thisDevice, "a")
        XCTAssertEqual(snap.forgetDays, 30)
        XCTAssertEqual(snap.devices.first(where: { $0.id == "b" })?.on, true)
    }

    /// Another device of the account just connected: it is connected now, and
    /// its "last seen" is the newer of the two.
    func testADeviceThatJustConnectedIsConnectedNow() {
        let box = Cha7DeviceBox()
        box.set([device("a"), device("b", seen: 100)], thisDevice: "a")
        box.seen(id: "b", seen: 500)
        let b = box.snapshot().devices.first(where: { $0.id == "b" })
        XCTAssertEqual(b?.on, true)
        XCTAssertEqual(b?.seen, 500)
    }

    /// An older "seen" does not go back: the list keeps the newest.
    func testAnOlderSeenDoesNotGoBack() {
        let box = Cha7DeviceBox()
        box.set([device("b", seen: 500)], thisDevice: "a")
        box.seen(id: "b", seen: 100)
        XCTAssertEqual(box.snapshot().devices.first?.seen, 500)
    }

    /// A device the list does not know yet (a new one) is added: it is
    /// connected right now, so it holds nothing.
    func testANewDeviceIsAdded() {
        let box = Cha7DeviceBox()
        box.set([device("a")], thisDevice: "a")
        box.seen(id: "z", seen: 700)
        let snap = box.snapshot()
        XCTAssertEqual(snap.devices.count, 2)
        let z = snap.devices.first(where: { $0.id == "z" })
        XCTAssertEqual(z?.on, true)
        XCTAssertEqual(z?.seen, 700)
    }

    /// The names of the devices travel with the box: the screen shows them.
    func testTheNamesAreKeptWithTheList() {
        let box = Cha7DeviceBox()
        box.setNames(["b": DeviceNameEntry(auto: "cha7 for Mac", autoAt: 5)])
        XCTAssertEqual(Cha7DeviceNames.label("b", box.snapshot().names), "cha7 for Mac")
    }

    /// A device that was forgotten leaves the list at once: the server has
    /// not said so yet, but this one knows.
    func testAForgottenDeviceLeavesTheList() {
        let box = Cha7DeviceBox()
        box.set([device("a"), device("b")], thisDevice: "a")
        box.remove("b")
        XCTAssertEqual(box.snapshot().devices.count, 1)
    }

    /// The names the box is given reach the screen: the row of a device
    /// shows the name that was just set, with nothing else to ask for.
    @MainActor
    func testTheNamesReachTheScreen() async throws {
        // The screen's state is the one that reads the box.
        let state = DevicesState.shared
        let id = String(repeating: "a", count: 22)
        cha7Devices.setNames([
            id: DeviceNameEntry(auto: "cha7 for Mac", autoAt: 5, name: "Work laptop", at: 6),
        ])
        // The box tells the screen, and the screen publishes what the box
        // has (a moment later: it goes through the main actor).
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state.names[id]?.name, "Work laptop")
        XCTAssertEqual(Cha7DeviceNames.label(id, state.names), "Work laptop")
    }
}
