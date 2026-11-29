import XCTest
import BasaltManagerKit

final class ActionListChoiceTests: XCTestCase {
    func testPickedActionRunsOnceAfterTheListCloses() {
        var choice = ActionListChoice<String>()
        choice.pick("edit")
        XCTAssertTrue(choice.isPending)
        XCTAssertEqual(choice.takeOnClose(), "edit")
        XCTAssertFalse(choice.isPending)
        // Closing again, or a list shown and closed later, runs nothing.
        XCTAssertNil(choice.takeOnClose())
    }

    func testListClosedWithoutAPickRunsNothing() {
        var choice = ActionListChoice<String>()
        XCTAssertFalse(choice.isPending)
        XCTAssertNil(choice.takeOnClose())
    }

    func testOnlyTheLastPickBeforeClosingRuns() {
        var choice = ActionListChoice<String>()
        choice.pick("save log")
        choice.pick("export metrics")
        XCTAssertEqual(choice.takeOnClose(), "export metrics")
        XCTAssertNil(choice.takeOnClose())
    }

    func testHoldsTheClosureThatOpensASheet() {
        var runs = 0
        var choice = ActionListChoice<() -> Void>()
        choice.pick { runs += 1 }
        // Nothing runs while the list is still closing.
        XCTAssertEqual(runs, 0)
        choice.takeOnClose()?()
        choice.takeOnClose()?()
        XCTAssertEqual(runs, 1)
    }
}
