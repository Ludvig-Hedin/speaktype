import XCTest
@testable import HumCore

final class CursorDragTests: XCTestCase {
    func testHoldConsumesSpaceAndIgnoresSmallMovements() {
        var drag = CursorDrag(at: CGPoint(x: 100, y: 200))
        XCTAssertFalse(drag.isMoving)
        XCTAssertEqual(drag.move(to: CGPoint(x: 103, y: 201)), 0)
        XCTAssertTrue(drag.beginHold())
        XCTAssertTrue(drag.isMoving)
        XCTAssertEqual(drag.move(to: CGPoint(x: 107, y: 100)), 0)
        XCTAssertFalse(drag.beginHold())
    }

    func testSteppingAndReversingDirection() {
        var drag = CursorDrag(at: .zero)
        XCTAssertTrue(drag.beginHold())
        for (x, expected) in [(7, 0), (12, 1), (12, 0), (36, 2), (29, 0), (19, -1), (-11, -3)] {
            XCTAssertEqual(drag.move(to: CGPoint(x: x, y: 0)), expected)
        }
    }

    func testEarlySlideCannotMoveCursorEvenIfItReturnsToStart() {
        var drag = CursorDrag(at: .zero)
        XCTAssertEqual(drag.move(to: CGPoint(x: 0, y: -30)), 0)
        XCTAssertEqual(drag.move(to: .zero), 0)
        XCTAssertFalse(drag.beginHold())
        XCTAssertFalse(drag.isMoving)
        XCTAssertEqual(drag.move(to: CGPoint(x: -100, y: 0)), 0)
    }
}
