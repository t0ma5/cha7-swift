// The microphone while a call is on (Cha7App/MicWatcher.swift): what the
// call screen says when the system takes the microphone away.

import XCTest
import AVFoundation
@testable import Cha7App

@MainActor
final class MicWatcherTests: XCTestCase {

    /// The system takes the microphone away: the other side hears nothing,
    /// and the call screen says so.
    func testTheLineForWhatTheSystemSays() {
        XCTAssertEqual(MicWatcher.message(for: .denied), MicWatcher.gone)
        XCTAssertEqual(MicWatcher.message(for: .restricted), MicWatcher.gone)
        XCTAssertEqual(MicWatcher.message(for: .authorized), "")
        XCTAssertEqual(MicWatcher.message(for: .notDetermined), "")
    }
}
