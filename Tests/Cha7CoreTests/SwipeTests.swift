// The swipe of a bubble.
//
// The web client offers reply, edit and delete with a horizontal drag on a
// bubble (web/src/lib/swipe.ts). This is the port of that file: the slop, the
// distances, the decision table.
//
// The vectors in SwipeVectors.json are the web's own answers: the file
// macos/scripts/swipe-parity/main.swift runs the web's swipe.ts inside node
// and compares it with this port, case by case. The JSON is what that
// comparison froze, so a rule that drifts here fails the test instead of
// quietly changing what a drag does in the chat.

import XCTest
@testable import Cha7Core

final class SwipeTests: XCTestCase {
    /// One case: what was asked and what the web answered.
    private struct Vector: Decodable {
        let kind: String
        let dx: Double?
        let dy: Double?
        let out: Bool?
        let deleted: Bool?
        let canEdit: Bool?
        let canReply: Bool?
        let action: String?
        let pointer: String?
        let selecting: Bool?
        let onText: Bool?
        /// The answer, which is a bool, a number or a name (or nothing).
        let answer: Answer
    }

    /// The answer of the web, in the shapes it takes.
    private enum Answer: Decodable {
        case flag(Bool)
        case num(Double)
        case text(String)
        case nothing

        init(from decoder: Decoder) throws {
            let box = try decoder.singleValueContainer()
            if box.decodeNil() { self = .nothing; return }
            if let b = try? box.decode(Bool.self) { self = .flag(b); return }
            if let n = try? box.decode(Double.self) { self = .num(n); return }
            self = .text(try box.decode(String.self))
        }

        /// The answer as a number.
        var number: Double? {
            if case .num(let n) = self { return n }
            return nil
        }

        /// The answer as a yes or a no.
        var flag: Bool? {
            if case .flag(let b) = self { return b }
            return nil
        }

        /// The answer as a name (the action of a drag).
        var name: String? {
            if case .text(let s) = self { return s }
            return nil
        }
    }

    /// The frozen vectors, next to this file.
    private static let vectors: [Vector] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("SwipeVectors.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let out = try? JSONDecoder().decode([Vector].self, from: data) else {
            fatalError("SwipeVectors.json can not be read")
        }
        return out
    }()

    /// Every vector gives the same answer the web gives.
    func testTheVectorsAreTheWebsOwn() {
        XCTAssertFalse(Self.vectors.isEmpty, "the vectors were not read")
        var checked = 0
        for v in Self.vectors {
            switch v.kind {
            case "axis":
                XCTAssertEqual(Double(Swipe.axis(dx: v.dx ?? 0, dy: v.dy ?? 0)), v.answer.number, "\(v.dx ?? 0),\(v.dy ?? 0)")
            case "action":
                let ctx = Swipe.Allowed(out: v.out ?? false, deleted: v.deleted ?? false,
                                       canEdit: v.canEdit ?? false, canReply: v.canReply ?? false)
                let ours = Swipe.action(dx: v.dx ?? 0, ctx: ctx)?.rawValue
                XCTAssertEqual(ours ?? nil, v.answer.name, "\(v.dx ?? 0)")
            case "armed":
                let action = v.action.flatMap { Swipe.Action(rawValue: $0) }
                XCTAssertEqual(Swipe.armed(dx: v.dx ?? 0, action: action), v.answer.flag, "\(v.dx ?? 0)")
            case "clamp":
                let action = Swipe.Action(rawValue: v.action!)!
                XCTAssertEqual(Swipe.clamp(dx: v.dx ?? 0, action: action), v.answer.number, "\(v.dx ?? 0)")
            case "threshold":
                let action = Swipe.Action(rawValue: v.action!)!
                XCTAssertEqual(Swipe.threshold(action), v.answer.number, action.rawValue)
            case "dbl":
                let allowed = Swipe.DblAllowed(deleted: v.deleted ?? false, canReply: v.canReply ?? false)
                XCTAssertEqual(Swipe.dblReply(pointer: v.pointer!, selecting: v.selecting!,
                                              allowed: allowed, onText: v.onText!),
                               v.answer.flag, "\(v.pointer!)")
            default:
                XCTFail("a kind of case the test does not know: \(v.kind)")
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 800, "the corpus is too small to be the web's")
    }

    /// The slop: under it, the movement is a tap.
    func testTheSlop() {
        XCTAssertEqual(Swipe.axis(dx: 7, dy: 7), 0)
        XCTAssertEqual(Swipe.axis(dx: 8, dy: 8), -1, "a diagonal is not a tap")
        XCTAssertEqual(Swipe.axis(dx: 20, dy: 5), 1)
        XCTAssertEqual(Swipe.axis(dx: 5, dy: 20), -1)
    }

    /// Deleting needs a longer pull: it is the one that cannot be taken back.
    func testTheDistances() {
        XCTAssertEqual(Swipe.trigger, 56)
        XCTAssertEqual(Swipe.deleteTrigger, 104)
        XCTAssertEqual(Swipe.threshold(.reply), 56)
        XCTAssertEqual(Swipe.threshold(.edit), 56)
        XCTAssertEqual(Swipe.threshold(.delete), 104)
    }

    /// To the right mine is edited and theirs is answered; to the left mine
    /// is deleted and theirs nothing.
    func testTheDirections() {
        let mine = Swipe.Allowed(out: true, deleted: false, canEdit: true, canReply: false)
        let theirs = Swipe.Allowed(out: false, deleted: false, canEdit: false, canReply: true)
        XCTAssertEqual(Swipe.action(dx: 30, ctx: mine), .edit)
        XCTAssertEqual(Swipe.action(dx: 30, ctx: theirs), .reply)
        XCTAssertEqual(Swipe.action(dx: -30, ctx: mine), .delete)
        XCTAssertNil(Swipe.action(dx: -30, ctx: theirs))
        // A message that cannot be edited yet is not edited: nothing happens.
        let frozen = Swipe.Allowed(out: true, deleted: false, canEdit: false, canReply: false)
        XCTAssertNil(Swipe.action(dx: 30, ctx: frozen))
        // A deleted message does nothing at all.
        let gone = Swipe.Allowed(out: true, deleted: true, canEdit: true, canReply: true)
        XCTAssertNil(Swipe.action(dx: 30, ctx: gone))
        XCTAssertNil(Swipe.action(dx: -30, ctx: gone))
    }

    /// The bubble travels as far as the action needs and no more.
    func testTheTravel() {
        XCTAssertEqual(Swipe.clamp(dx: 30, action: .reply), 30)
        XCTAssertEqual(Swipe.clamp(dx: 300, action: .reply), 88, "56 + 32")
        XCTAssertEqual(Swipe.clamp(dx: -300, action: .delete), -136, "104 + 32")
        XCTAssertEqual(Swipe.clamp(dx: 0, action: .reply), 0)
    }

    /// The double click: with the mouse, on the bubble and not on a letter.
    func testTheDoubleClick() {
        let allowed = Swipe.DblAllowed(deleted: false, canReply: true)
        XCTAssertTrue(Swipe.dblReply(pointer: "mouse", selecting: false, allowed: allowed))
        XCTAssertFalse(Swipe.dblReply(pointer: "mouse", selecting: true, allowed: allowed))
        XCTAssertFalse(Swipe.dblReply(pointer: "mouse", selecting: false, allowed: allowed, onText: true))
        XCTAssertFalse(Swipe.dblReply(pointer: "touch", selecting: false, allowed: allowed))
        XCTAssertFalse(Swipe.dblReply(pointer: "mouse", selecting: false,
                                        allowed: Swipe.DblAllowed(deleted: true, canReply: true)))
        XCTAssertFalse(Swipe.dblReply(pointer: "mouse", selecting: false,
                                        allowed: Swipe.DblAllowed(deleted: false, canReply: false)))
    }
}