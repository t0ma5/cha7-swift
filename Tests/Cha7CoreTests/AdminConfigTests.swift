// The admin panel's catalogue of the server settings: every setting the
// panel shows is a setting the config has, and the range it shows is the
// range the clamp gives (the web's CONFIG_RANGES and parseConfig).

import XCTest
@testable import Cha7Core

final class AdminConfigTests: XCTestCase {
    /// The catalogue holds every setting of the config, and only those.
    func testTheCatalogueHoldsEverySetting() {
        let keys = AdminConfig.fields.map { $0.key }
        XCTAssertEqual(keys.count, 16, "the config has 16 settings")
        XCTAssertEqual(Set(keys).count, 16, "no setting is twice in the catalogue")
        let config = ServerConfig()
        for key in keys {
            let known = config.intValue(for: key) != nil || config.boolValue(for: key) != nil
            XCTAssertTrue(known, "the config has no setting called \(key)")
        }
        // Two switches and fifteen numbers.
        XCTAssertEqual(AdminConfig.fields.filter { $0.isBool }.map { $0.key },
                       ["joinsPaused", "membersCanInvite"])
        XCTAssertEqual(AdminConfig.fields.filter { !$0.isBool }.count, 14)
    }

    /// The range the panel shows is the range the clamp gives.
    func testTheRangeShownIsTheRangeTheClampGives() {
        for field in AdminConfig.fields where !field.isBool {
            let below = ServerConfig.parse(json: "{\"\(field.key)\":\(field.lo - 1)}")
            XCTAssertEqual(below.intValue(for: field.key), field.lo, "\(field.key) does not stop at its floor")
            let above = ServerConfig.parse(json: "{\"\(field.key)\":\(field.hi + 1)}")
            XCTAssertEqual(above.intValue(for: field.key), field.hi, "\(field.key) does not stop at its ceiling")
        }
    }

    /// A number out of range never leaves the app.
    func testSetIntClampsToTheRange() {
        var config = ServerConfig()
        config.setInt(1, for: "maxFileMB")
        XCTAssertEqual(config.maxFileMB, 1)
        config.setInt(999, for: "maxFileMB")
        XCTAssertEqual(config.maxFileMB, 25)
        config.setInt(0, for: "strangerMessages")
        XCTAssertEqual(config.strangerMessages, 0)
    }

    /// A switch is not a number, and a number is not a switch.
    func testTheTwoKindsOfSettingDoNotMix() {
        let config = ServerConfig()
        XCTAssertNil(config.intValue(for: "joinsPaused"))
        XCTAssertNil(config.boolValue(for: "maxFileMB"))
        XCTAssertNil(config.intValue(for: "notASetting"))
        XCTAssertNil(config.boolValue(for: "notASetting"))
        var edited = config
        edited.setBool(true, for: "joinsPaused")
        XCTAssertTrue(edited.joinsPaused)
        edited.setInt(3, for: "joinsPaused")
        XCTAssertTrue(edited.joinsPaused, "a number does not switch a switch off")
    }

    /// The JSON the panel sends carries every setting (the signature is
    /// made over that very string).
    func testTheConfigJSONCarriesEverySetting() {
        let parsed = JSONValue.tryParse(ServerConfig().jsonString())
        for field in AdminConfig.fields {
            XCTAssertNotNil(parsed?[field.key], "the JSON has no \(field.key)")
        }
    }

    /// The groups are the web's, in the web's order.
    func testTheGroupsAreTheOnesTheWebShows() {
        XCTAssertEqual(AdminConfig.groups.map { $0.title },
                       ["Free-plan safety", "Messages", "Files", "Groups", "Members and invites", "Devices"])
    }
}
