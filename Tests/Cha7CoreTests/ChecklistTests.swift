// The checklists of the notes chat (the port of the web's
// `web/src/lib/markdown.ts` checklist part). The cases are the ones of the
// web's own test (scripts/text-test.ts), so both sides are checked the same
// way.

import XCTest
@testable import Cha7Core

final class ChecklistTests: XCTestCase {
    func testTodoTextEveryLineWithTextBecomesATask() {
        XCTAssertEqual(todoText("milk\nbread"), "- [ ] milk\n- [ ] bread")
    }

    func testTodoTextEmptyLinesStayAndATaskStaysATask() {
        XCTAssertEqual(todoText("milk\n\n- [x] tea\n[ ] jam"),
                       "- [ ] milk\n\n- [x] tea\n- [ ] jam")
    }

    func testTodoTextABulletOrANumberIsNotDoubled() {
        XCTAssertEqual(todoText("- milk\n* tea\n1. eggs"),
                       "- [ ] milk\n- [ ] tea\n1. [ ] eggs")
    }

    func testTodoTextWhatItMakesIsDrawnAsTasks() {
        XCTAssertEqual(boxesOf(formatText(todoText("milk\n- bread\n1. eggs"))).map { $0 ? "true" : "false" }.joined(separator: ","),
                       "false,false,false")
    }

    func testToggleTaskTicksAndUnticksOneLine() {
        XCTAssertEqual(toggleTask("- [ ] a\n- [x] b", 0), "- [x] a\n- [x] b")
        XCTAssertEqual(toggleTask("- [ ] a\n- [x] b", 1), "- [ ] a\n- [ ] b")
    }

    func testToggleTaskATitleAndBareBoxes() {
        XCTAssertEqual(toggleTask("List\n[x] a\n[ ] b", 1), "List\n[x] a\n[x] b")
    }

    func testToggleTaskNothingToTickOrNoSuchBox() {
        XCTAssertNil(toggleTask("no boxes", 0))
        XCTAssertNil(toggleTask("- [ ] a", 1))
        XCTAssertNil(toggleTask("- [ ] a", -1))
    }

    func testToggleTaskABoxInsideACodeBlockIsNotCounted() {
        XCTAssertNil(toggleTask("```\n- [ ] code\n```\n- [ ] real", 0))
    }

    func testToggleTaskTheRestOfTheTextIsUntouched() {
        XCTAssertEqual(toggleTask("  - [ ]  two  spaces\n**b**", 0),
                       "  - [x]  two  spaces\n**b**")
    }

    func testTaskSummaryDoneOfAllNamedByTheFirstTask() {
        guard let s = taskSummary("- [x] a\n- [ ] b\n- [ ] c") else {
            return XCTFail("no summary")
        }
        XCTAssertEqual(s.done, 1)
        XCTAssertEqual(s.total, 3)
        XCTAssertEqual(s.first, "a")
    }

    func testTaskSummaryATitleLineNamesTheList() {
        guard let s = taskSummary("Packing list\n[x] Water\n[ ] Map") else {
            return XCTFail("no summary")
        }
        XCTAssertEqual(s.first, "Packing list")
        XCTAssertEqual(s.total, 2)
    }

    func testTaskSummaryOtherTextIsNoChecklist() {
        XCTAssertNil(taskSummary("hello"))
        XCTAssertNil(taskSummary("- a\n- b"))
        XCTAssertNil(taskSummary("# a\nb\n\n- [ ] c"))
        XCTAssertNil(taskSummary("- [ ] a\n- b"))
    }
}