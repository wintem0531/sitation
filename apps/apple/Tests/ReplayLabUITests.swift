import XCTest

@MainActor
final class ReplayLabUITests: XCTestCase {
    func testRecordReplayAndRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let record = app.buttons["replay.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 15))
        record.tap()
        let result = app.staticTexts["replay.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertEqual(result.label, "执行完成，已记录")

        let replay = app.buttons["replay.run"]
        if !replay.isHittable { app.swipeUp() }
        replay.tap()
        let matched = NSPredicate(format: "label == %@", "重放一致 · 3/3")
        expectation(for: matched, evaluatedWith: result)
        waitForExpectations(timeout: 10)
        let runID = app.staticTexts["replay.runID"].label
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["replay.output"].label.contains("状态：已完成"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "replay-matched"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.terminate()
        app.launch()
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertEqual(result.label, "重放一致 · 3/3")
        XCTAssertEqual(app.staticTexts["replay.runID"].label, runID)
        if !replay.isHittable { app.swipeUp() }
        replay.tap()
        let newRun = NSPredicate(format: "label != %@", runID)
        expectation(for: newRun, evaluatedWith: app.staticTexts["replay.runID"])
        waitForExpectations(timeout: 10)
        XCTAssertEqual(result.label, "重放一致 · 3/3")
    }
}
