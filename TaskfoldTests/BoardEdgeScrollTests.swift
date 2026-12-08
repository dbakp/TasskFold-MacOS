import XCTest
@testable import BoardEdgeScrollModel

/// The speed ramp of the board's drag edge auto-scroll.
final class BoardEdgeScrollTests: XCTestCase {
    private let width: CGFloat = 1000
    func testNoScrollInTheMiddleOrOutsideTheBoard() {
        for x: CGFloat in [200, 500, 800, -1, 1001] { XCTAssertEqual(BoardEdgeScroll.velocity(pointerX: x, viewportWidth: width), 0, "x=\(x)") }
        XCTAssertEqual(BoardEdgeScroll.velocity(pointerX: 10, viewportWidth: 0), 0)
    }
    func testLeftEdgeScrollsLeftAndRightEdgeScrollsRight() {
        XCTAssertEqual(BoardEdgeScroll.velocity(pointerX: 0, viewportWidth: width), -BoardEdgeScroll.maxSpeed)
        XCTAssertEqual(BoardEdgeScroll.velocity(pointerX: width, viewportWidth: width), BoardEdgeScroll.maxSpeed)
    }
    func testSpeedGrowsTowardTheEdge() {
        let zone = BoardEdgeScroll.zoneWidth
        XCTAssertEqual(BoardEdgeScroll.velocity(pointerX: zone, viewportWidth: width), 0)
        let far = BoardEdgeScroll.velocity(pointerX: zone * 0.75, viewportWidth: width), near = BoardEdgeScroll.velocity(pointerX: zone * 0.25, viewportWidth: width)
        XCTAssertLessThan(near, far); XCTAssertLessThan(far, 0)
        let farRight = BoardEdgeScroll.velocity(pointerX: width - zone * 0.75, viewportWidth: width), nearRight = BoardEdgeScroll.velocity(pointerX: width - zone * 0.25, viewportWidth: width)
        XCTAssertGreaterThan(nearRight, farRight); XCTAssertGreaterThan(farRight, 0)
    }
    func testNarrowBoardKeepsADeadCentre() {
        XCTAssertEqual(BoardEdgeScroll.velocity(pointerX: 150, viewportWidth: 300), 0)
    }
    func testOffsetStaysInsideTheContent() {
        XCTAssertEqual(BoardEdgeScroll.offset(10, adding: -50, contentWidth: 3000, viewportWidth: 1000), 0)
        XCTAssertEqual(BoardEdgeScroll.offset(1900, adding: 500, contentWidth: 3000, viewportWidth: 1000), 2000)
        XCTAssertEqual(BoardEdgeScroll.offset(0, adding: 50, contentWidth: 500, viewportWidth: 1000), 0)
    }
}
