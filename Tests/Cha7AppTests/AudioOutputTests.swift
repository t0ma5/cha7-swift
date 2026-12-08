// The rule of the list of the speakers, checked without a sound card.
//
// The devices themselves come from CoreAudio, and that needs the hardware of
// a Mac with a sound. The rule of the list does not: which device goes
// first, what the names say, and what happens when two of them have the
// same name. That is here, and it is checked on its own.

import XCTest
@testable import Cha7App

final class AudioOutputTests: XCTestCase {

    /// A device, as the system gives it.
    private func raw(_ id: UInt32, _ name: String, _ isDefault: Bool = false) -> AudioOutputList.Raw {
        AudioOutputList.Raw(id: id, name: name, isDefault: isDefault)
    }

    /// No devices at all: nothing in the menu.
    func testNoDevicesGivesAnEmptyList() {
        let list = AudioOutputList.ordered([])
        XCTAssertTrue(list.isEmpty, "there is nothing to choose")
    }

    /// One device: it is in the list, with the name the system gave it.
    func testOneDeviceIsInTheList() {
        let list = AudioOutputList.ordered([raw(1, "MacBook Pro Speakers")])
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, 1)
        XCTAssertEqual(list[0].name, "MacBook Pro Speakers")
        XCTAssertFalse(list[0].isDefault, "it is not the one in use")
    }

    /// The device the sound goes out through now goes first, and the rest
    /// keep the order of the system.
    func testTheDefaultGoesFirst() {
        let list = AudioOutputList.ordered([raw(1, "SAMSUNG"),
                                            raw(2, "MacBook Pro Speakers", true),
                                            raw(3, "AirPlay")])
        XCTAssertEqual(list.map { $0.id }, [2, 1, 3], "the default is first")
        XCTAssertEqual(list[0].name, "MacBook Pro Speakers")
        XCTAssertTrue(list[0].isDefault, "it is the one in use")
        XCTAssertFalse(list[1].isDefault)
        XCTAssertFalse(list[2].isDefault)
    }

    /// A device without a name is shown as an unknown one, and two of them
    /// are both unknown: the number is only for the real names.
    func testADeviceWithoutANameIsTheUnknownOne() {
        let list = AudioOutputList.ordered([raw(1, ""), raw(2, "   \n ")])
        XCTAssertEqual(list[0].name, "Unknown device")
        XCTAssertEqual(list[1].name, "Unknown device")
    }

    /// Two devices with the same name are told apart, so the menu shows
    /// which is which.
    func testTwoDevicesWithTheSameNameAreToldApart() {
        let list = AudioOutputList.ordered([raw(1, "Speakers"), raw(2, "Speakers"), raw(3, "Speakers")])
        XCTAssertEqual(list[0].name, "Speakers")
        XCTAssertEqual(list[1].name, "Speakers (2)")
        XCTAssertEqual(list[2].name, "Speakers (3)")
        XCTAssertEqual(list.map { $0.id }, [1, 2, 3], "they are still three devices")
    }

    /// The names come trimmed of the spaces the system leaves around them.
    func testTheNamesAreTrimmed() {
        let list = AudioOutputList.ordered([raw(1, "  MacBook Pro Speakers  \n")])
        XCTAssertEqual(list[0].name, "MacBook Pro Speakers")
    }

    /// Only one device is the default one, even if the system says two.
    func testOnlyOneDeviceIsTheDefault() {
        let list = AudioOutputList.ordered([raw(1, "SAMSUNG", true), raw(2, "Speakers", true)])
        XCTAssertEqual(list.map { $0.id }, [1, 2], "the first default is the one")
        XCTAssertTrue(list[0].isDefault)
        XCTAssertFalse(list[1].isDefault, "there is only one default")
    }
}
