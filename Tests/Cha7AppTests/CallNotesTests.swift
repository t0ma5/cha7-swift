// The lines that say how a call ended (Cha7App/Calls.swift and
// Cha7App/GroupCalls.swift), checked against the words of the web client
// (web/src/components/ChatView.svelte and web/src/lib/groupcall.ts).

import XCTest
import Cha7Core
@testable import Cha7App

final class CallNotesTests: XCTestCase {

    /// The line of a call of two people, for every way it can end.
    func testTheLineOfACall() {
        let texts: [(CallNoteKind, String)] = [
            (.missed, "Missed call"),
            (.declined, "Call declined"),
            (.noanswer, "No answer"),
            (.ended, "Call ended · 4:07"),
            (.lost, "Call lost · 4:07"),
            (.failed, "Couldn't connect the call. Try again."),
            (.nosend, "Couldn't start the call. Check your connection."),
            (.norelay, "Relay only is on, but the relay isn't available right now, so the call didn't start."),
            (.nomic, "No microphone, or it is blocked. Allow it for cha7 in the system settings."),
        ]
        for (kind, text) in texts {
            let note = CallNote(kind: kind, secs: 247)
            XCTAssertEqual(note.line, text, "the line of \(kind)")
        }
    }

    /// The line of the call of a group, for every way it can end.
    func testTheLineOfAGroupCall() {
        let texts: [(GroupCallNote.Kind, String)] = [
            (.ended, "Group call, 4 min"),
            (.lost, "Group call lost, 4 min"),
            (.missed, "Missed group call"),
            (.noanswer, "Nobody joined the group call."),
            (.over, "The group call is over."),
            (.failed, "Couldn't connect to the group call. Try again."),
            (.declined, "Call declined"),
            (.nosend, "Couldn't start the group call. Check your connection."),
            (.norelay, "Relay only is on, but the relay isn't available right now, so the group call didn't start."),
            (.nomic, "No microphone, or it is blocked. Allow it for cha7 in the system settings."),
        ]
        for (kind, text) in texts {
            let note = GroupCallNote(kind: kind, secs: 247)
            XCTAssertEqual(note.line, text, "the line of \(kind)")
        }
    }
}
