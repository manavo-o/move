import XCTest

final class Flow: XCTestCase {
  @MainActor func testRoutineAndExerciseIcons() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    let routine = app.staticTexts["Upper Body"].firstMatch
    XCTAssertTrue(routine.waitForExistence(timeout: 8))
    routine.tap()
    app.buttons["Change Routine Icon"].tap()
    XCTAssertTrue(app.buttons["Dumbbell"].isSelected)
    app.buttons["Flame"].tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    let options = app.buttons["Options for Bench Press"].firstMatch
    options.tap()
    app.buttons["Change Icon"].tap()
    app.buttons["Bolt"].tap()
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Save"].tap()
    XCTAssertTrue(routine.waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    routine.tap()
    app.buttons["Change Routine Icon"].tap()
    XCTAssertTrue(app.buttons["Flame"].isSelected)
    app.buttons["Cancel"].firstMatch.tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    options.tap()
    app.buttons["Change Icon"].tap()
    XCTAssertTrue(app.buttons["Bolt"].isSelected)
    app.buttons["Reset Icon"].tap()
    options.tap()
    app.buttons["Change Icon"].tap()
    XCTAssertFalse(app.buttons["Reset Icon"].isEnabled)
  }

  @MainActor func testFreshInstall() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString, "-emptyJournal", "YES"]
    app.launch()
    XCTAssertTrue(app.buttons["New Routine"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["Import"].exists)
    XCTAssertTrue(app.staticTexts["First workout"].exists)
    capture("First workout")
    XCTAssertFalse(app.staticTexts["Up Next"].exists)
    XCTAssertFalse(app.buttons["Start Workout"].exists)
    for name in ["Full Body", "Upper Body", "Lower Body", "Bodyweight"] {
      XCTAssertFalse(app.staticTexts[name].firstMatch.exists)
    }
    app.buttons["Empty Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Add Exercise"].isHittable)
    capture("Empty workout editor")
    app.buttons["Minimize"].tap()
    XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
  }

  @MainActor func testWorkoutRecap() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Skip"].firstMatch.tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    let recap = app.buttons["View workout recap"]
    XCTAssertTrue(recap.waitForExistence(timeout: 5))
    recap.tap()
    XCTAssertTrue(app.navigationBars["Workout Recap"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Full Body"].exists)
    XCTAssertTrue(app.staticTexts["Squat"].firstMatch.exists)
    XCTAssertFalse(app.buttons["Repeat Workout"].exists)
    capture("Workout recap")
    app.buttons["Done"].tap()
    XCTAssertTrue(app.buttons["Start Workout"].waitForExistence(timeout: 5))
  }

  @MainActor func testWorkoutFieldEdges() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    let weight = app.textFields["Set 1 weight"].firstMatch
    let reps = app.textFields["Set 1 repetitions"].firstMatch
    XCTAssertTrue(weight.waitForExistence(timeout: 5))
    capture("Workout set spacing")
    weight.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
      .withOffset(CGVector(dx: 0, dy: -18)).tap()
    app.typeText("135")
    XCTAssertEqual(weight.value as? String, "135")
    reps.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
      .withOffset(CGVector(dx: 0, dy: 18)).tap()
    app.typeText("9")
    XCTAssertEqual(reps.value as? String, "9")
    XCTAssertEqual(weight.value as? String, "135")
    app.staticTexts["Reps"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].firstMatch.waitForNonExistence(timeout: 3))
  }

  @MainActor func testLogWorkout() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    XCTAssertTrue(app.buttons["Start Workout"].waitForExistence(timeout: 8))
    app.buttons["Start Workout"].tap()
    let complete = app.buttons["Complete set 1"].firstMatch
    XCTAssertTrue(complete.waitForExistence(timeout: 4))
    complete.tap()
    XCTAssertTrue(app.buttons["Skip"].waitForExistence(timeout: 4))
    app.buttons["Skip"].tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.tabBars.buttons["History"].tap()
    XCTAssertTrue(app.staticTexts["Full Body"].waitForExistence(timeout: 4))
    app.buttons["Export History"].tap()
    XCTAssertTrue(app.buttons["Save to Files"].waitForExistence(timeout: 5))
    app.buttons["Save to Files"].tap()
    XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 8))
    if app.buttons["Cancel"].exists {
      app.buttons["Cancel"].tap()
    } else {
      app.navigationBars.firstMatch.swipeDown()
    }
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
    app.tabBars.buttons["Progress"].tap()
    XCTAssertTrue(app.staticTexts["Muscle Groups"].waitForExistence(timeout: 4))
    app.tabBars.buttons["Today"].tap()
    app.staticTexts["Full Body"].firstMatch.tap()
    XCTAssertTrue(app.buttons["previousWorkout"].waitForExistence(timeout: 5))
  }
}

extension Flow {
  @MainActor func testStartFromRoutineAndResume() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.staticTexts["Upper Body"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
    app.buttons["Start Workout"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForExistence(timeout: 6))
    app.buttons["Minimize"].tap()
    XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
  }
}

extension Flow {
  @MainActor func testAutocomplete() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Empty Workout"].tap()
    app.buttons["Add Exercise"].tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("rdl")
    let suggestion = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Romanian Deadlift")
    ).firstMatch
    XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
    suggestion.tap()
    XCTAssertTrue(app.staticTexts["Romanian Deadlift"].waitForExistence(timeout: 5))
  }
}

extension Flow {
  @MainActor func testImportReview() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Import"].firstMatch.tap()
    let notes = app.textViews.firstMatch
    XCTAssertTrue(notes.waitForExistence(timeout: 5))
    notes.tap()
    notes.typeText("Squat 3x8 @ 100 lb")
    app.buttons["Review Routine"].tap()
    XCTAssertTrue(app.staticTexts["Squat"].waitForExistence(timeout: 5))
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["Import"].firstMatch.waitForExistence(timeout: 5))
    app.swipeUp()
    XCTAssertTrue(app.staticTexts["Imported Routine"].firstMatch.waitForExistence(timeout: 5))
  }
}

extension Flow {
  @MainActor private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor func testSwipesAndRest() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    let row = app.staticTexts["Upper Body"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    capture("Today")
    if !row.isHittable { app.swipeUp() }
    row.swipeLeft()
    let delete = app.buttons["Delete"].firstMatch
    XCTAssertTrue(delete.waitForExistence(timeout: 4))
    capture("Routine swipe")
    delete.tap()
    app.alerts.buttons["Cancel"].tap()
    XCTAssertTrue(row.exists)
    if !app.buttons["Start Workout"].isHittable { app.swipeDown() }
    app.buttons["Start Workout"].tap()
    let complete = app.buttons["Complete set 1"].firstMatch
    XCTAssertTrue(complete.waitForExistence(timeout: 5))
    capture("Live workout")
    complete.tap()
    app.buttons["+30s"].firstMatch.tap()
    app.buttons["Pause timer"].tap()
    XCTAssertTrue(app.buttons["Resume timer"].waitForExistence(timeout: 4))
    app.buttons["Resume timer"].tap()
    XCTAssertTrue(app.buttons["Pause timer"].waitForExistence(timeout: 4))
    capture("Extended rest")
    app.buttons["Skip"].firstMatch.tap()
    app.buttons["Undo set 1"].firstMatch.tap()
    XCTAssertFalse(app.buttons["Finish"].isEnabled)
    complete.tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.tabBars.buttons["History"].tap()
    let session = app.staticTexts["Full Body"].firstMatch
    XCTAssertTrue(session.waitForExistence(timeout: 5))
    app.cells.containing(.staticText, identifier: "Full Body").firstMatch.swipeLeft()
    XCTAssertTrue(delete.waitForExistence(timeout: 4))
    capture("History swipe")
    delete.tap()
    app.alerts.buttons["Delete"].tap()
    XCTAssertTrue(app.staticTexts["No Workouts Yet"].waitForExistence(timeout: 5))
    app.buttons["Import History"].tap()
    XCTAssertTrue(app.buttons["Choose History File"].waitForExistence(timeout: 5))
    capture("History import")
    app.buttons["Done"].tap()
  }

  @MainActor func testLargeText() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-testJournal", UUID().uuidString,
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Start Workout"].waitForExistence(timeout: 8))
    capture("Large Today")
    app.buttons["Start Workout"].tap()
    let set = app.buttons["Complete set 1"].firstMatch
    XCTAssertTrue(set.waitForExistence(timeout: 5))
    capture("Large workout")
    set.tap()
    XCTAssertTrue(app.buttons["Skip"].waitForExistence(timeout: 5))
    capture("Large rest")
    app.buttons["Skip"].tap()
    app.buttons["Minimize"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.tabBars.buttons["Progress"].tap()
    XCTAssertTrue(app.staticTexts["Muscle Groups"].waitForExistence(timeout: 5))
    capture("Large Progress")
  }
}

extension Flow {
  @MainActor func testSettingsAndNewRoutine() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Settings"].tap()
    XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
    capture("Settings")
    app.buttons["Increment"].firstMatch.tap()
    app.buttons["Close"].tap()
    XCTAssertTrue(app.staticTexts["0 of 4 workouts"].waitForExistence(timeout: 5))
    app.swipeUp()
    app.buttons["New Routine"].firstMatch.tap()
    XCTAssertFalse(app.buttons["Save"].isEnabled)
    XCTAssertTrue(app.staticTexts["Choose your first exercise"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Add Exercise"].isHittable)
    capture("New routine")
    app.buttons["Add Exercise"].tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("Example Lift")
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Create")).firstMatch.tap()
    app.buttons["Exercise Example Lift"].firstMatch.tap()
    XCTAssertFalse(app.staticTexts["Choose your first exercise"].exists)
    app.buttons["Add Set"].firstMatch.tap()
    capture("Custom exercise")
    app.buttons["Options for Example Lift"].firstMatch.tap()
    app.buttons["Remove Exercise"].firstMatch.tap()
    let removeAlert = app.alerts["Remove exercise?"]
    XCTAssertTrue(removeAlert.buttons["Remove"].waitForExistence(timeout: 4))
    XCTAssertTrue(removeAlert.buttons["Cancel"].exists)
    removeAlert.buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["Options for Example Lift"].firstMatch.waitForExistence(timeout: 4))
    app.buttons["Options for Example Lift"].firstMatch.tap()
    app.buttons["Remove Exercise"].firstMatch.tap()
    XCTAssertTrue(removeAlert.buttons["Remove"].waitForExistence(timeout: 4))
    removeAlert.buttons["Remove"].tap()
    XCTAssertTrue(app.staticTexts["Example Lift"].waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.staticTexts["Choose your first exercise"].waitForExistence(timeout: 4))
    app.buttons["Cancel"].tap()
  }
}

extension Flow {
  @MainActor func testProgressAndRepeat() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Skip"].firstMatch.tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.tabBars.buttons["Progress"].tap()
    let pickers = app.segmentedControls.buttons
    XCTAssertTrue(pickers["Best weight"].waitForExistence(timeout: 6))
    for label in ["Best weight", "Most reps", "1M", "3M", "1Y", "All"] {
      pickers[label].tap()
    }
    XCTAssertTrue(app.staticTexts["One workout in this period. Trends appear after two."].waitForExistence(timeout: 5))
    capture("Strength and periods")
    app.swipeUp()
    pickers["Back"].tap()
    pickers["Front"].tap()
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Legs")).firstMatch.tap()
    capture("Muscle selection")
    app.tabBars.buttons["History"].tap()
    app.staticTexts["Full Body"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Repeat Workout"].waitForExistence(timeout: 5))
    capture("Saved workout details")
    app.buttons["Repeat Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForExistence(timeout: 5))
    app.buttons["Minimize"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Repeat Workout"].isEnabled)
    app.buttons["Open active workout"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForExistence(timeout: 5))
    for _ in 0..<7 {
      if app.buttons["Discard Workout"].firstMatch.exists
        && app.buttons["Discard Workout"].firstMatch.isHittable
      {
        break
      }
      app.swipeUp()
    }
    app.buttons["Discard Workout"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Discard"].waitForExistence(timeout: 5))
    app.buttons["Discard"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Repeat Workout"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Repeat Workout"].isEnabled)
  }
}

extension Flow {
  @MainActor func testTargetPresetsAndCustomBounds() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.staticTexts["Upper Body"].firstMatch.tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    let first = app.buttons["Set 1 target"].firstMatch
    first.tap()
    app.buttons["Range"].tap()
    capture("Range slider")
    let handle = app.descendants(matching: .any)["rangeMinimum"].firstMatch
    let origin = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    origin.press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: -45, dy: 0)))
    XCTAssertNotEqual(app.textFields["Minimum"].value as? String, "8")
    XCTAssertEqual(app.textFields["Maximum"].value as? String, "12")
    app.buttons["5–8"].tap()
    app.switches["Apply All"].tap()
    app.buttons["Apply"].tap()
    XCTAssertEqual(app.buttons["Set 2 target"].firstMatch.value as? String, "5–8 reps")
    first.tap()
    let minimum = app.textFields["Minimum"]
    minimum.tap()
    minimum.typeText("11")
    XCTAssertFalse(app.buttons["Apply"].isEnabled)
    let maximum = app.textFields["Maximum"]
    maximum.tap()
    maximum.typeText("14")
    app.buttons["Apply"].tap()
    XCTAssertEqual(first.value as? String, "11–14 reps")
    first.tap()
    app.buttons["Fixed"].tap()
    app.buttons["10"].tap()
    app.buttons["Apply"].tap()
    XCTAssertEqual(first.value as? String, "10 reps")
    XCTAssertEqual(app.buttons["Set 2 target"].firstMatch.value as? String, "5–8 reps")
  }

  @MainActor func testIndividualRangeAndApplyAll() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.staticTexts["Upper Body"].firstMatch.tap()
    let bench = app.buttons["Exercise Bench Press"].firstMatch
    bench.tap()
    let first = app.buttons["Set 1 target"].firstMatch
    let second = app.buttons["Set 2 target"].firstMatch
    second.tap()
    app.buttons["Range"].tap()
    app.buttons["Apply"].tap()
    XCTAssertEqual(first.value as? String, "8 reps")
    XCTAssertEqual(second.value as? String, "8–12 reps")
    app.steppers["Set 2 target"].buttons["Increment"].tap()
    XCTAssertEqual(second.value as? String, "9–13 reps")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.staticTexts["8, 9–13, 8 reps"].firstMatch.waitForExistence(timeout: 4))
    bench.tap()
    second.tap()
    app.switches["Apply All"].tap()
    app.buttons["Apply"].tap()
    XCTAssertEqual(first.value as? String, "9–13 reps")
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Save"].tap()
    app.staticTexts["Upper Body"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["3 × 9–13 reps"].firstMatch.waitForExistence(timeout: 4))
  }

  @MainActor func testRepRangesAndBlankWeight() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.staticTexts["Upper Body"].firstMatch.tap()
    let bench = app.buttons["Exercise Bench Press"].firstMatch
    XCTAssertTrue(bench.waitForExistence(timeout: 5))
    capture("Routine overview")
    bench.tap()
    let target = app.buttons["Set 1 target"].firstMatch
    XCTAssertTrue(target.waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["Add Set"].firstMatch.isHittable)
    capture("Edit routine")
    XCTAssertFalse(app.textFields["Set 1 weight"].firstMatch.exists)
    target.tap()
    app.buttons["Range"].tap()
    capture("Range editor")
    app.switches["Apply All"].tap()
    app.buttons["Apply"].tap()
    XCTAssertEqual(app.buttons["Set 3 target"].firstMatch.value as? String, "8–12 reps")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.staticTexts["3 × 8–12 reps"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Start Workout"].waitForExistence(timeout: 5))
    capture("Rep target routine")
    app.buttons["Start Workout"].firstMatch.tap()
    let weight = app.textFields["Set 1 weight"].firstMatch
    let reps = app.textFields["Set 1 repetitions"].firstMatch
    XCTAssertTrue(weight.waitForExistence(timeout: 6))
    XCTAssertEqual(weight.value as? String ?? "", "")
    XCTAssertTrue(app.staticTexts["8–12 reps"].firstMatch.exists)
    XCTAssertFalse(app.buttons["Complete set 1"].firstMatch.isEnabled)
    weight.tap()
    weight.typeText("135")
    XCTAssertEqual(weight.value as? String, "135")
    app.buttons["Next"].firstMatch.tap()
    reps.typeText("12")
    XCTAssertEqual(reps.value as? String, "12")
    app.buttons["Previous"].firstMatch.tap()
    app.staticTexts["Reps"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].firstMatch.waitForNonExistence(timeout: 3))
    XCTAssertTrue(app.buttons["Finish"].waitForExistence(timeout: 3))
    XCTAssertEqual(weight.value as? String, "135")
    XCTAssertEqual(reps.value as? String, "12")
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Skip"].tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.staticTexts["Upper Body"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Start Workout"].waitForExistence(timeout: 5))
    app.buttons["Start Workout"].firstMatch.tap()
    XCTAssertTrue(weight.waitForExistence(timeout: 5))
    XCTAssertEqual(weight.value as? String ?? "", "")
    XCTAssertTrue(app.staticTexts["8–12 reps"].firstMatch.exists)
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Set 1 previous 135"))
        .firstMatch.waitForExistence(timeout: 5))
    capture("Previous result and rep target")
  }
}

extension Flow {
  @MainActor func testIslandRest() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launchArguments += ["-testAlarms", "YES"]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allow = system.alerts.buttons["Allow"].firstMatch
    if allow.waitForExistence(timeout: 3) { allow.tap() }
    XCTAssertTrue(app.buttons["Skip"].waitForExistence(timeout: 6))
    XCUIDevice.shared.press(.home)
    let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let timer = home.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "Timer,")
    ).firstMatch
    guard timer.waitForExistence(timeout: 6) else {
      app.activate()
      app.buttons["Skip"].tap()
      throw XCTSkip("Rest Live Activity unavailable")
    }
    capture("Compact Island")
    timer.press(forDuration: 1)
    XCTAssertTrue(home.buttons["+30s"].waitForExistence(timeout: 5))
    capture("Expanded Island")
    home.buttons["+30s"].tap()
    app.activate()
    XCTAssertTrue(app.buttons["Skip"].waitForExistence(timeout: 6))
    let countdown = app.staticTexts["restCountdown"]
    XCTAssertTrue(countdown.waitForExistence(timeout: 5))
    let extended = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label MATCHES %@", "1:[3-5][0-9]"), object: countdown)
    let result = XCTWaiter.wait(for: [extended], timeout: 8)
    capture("After Island extension")
    XCTAssertEqual(result, .completed, "Countdown after +30s: \(countdown.label)")
    app.buttons["Skip"].tap()
  }
}

extension Flow {
  @MainActor func testCompanionStartsWithSharingAndWritesOff() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Settings"].tap()
    let companion = app.buttons["MCP Companion"]
    XCTAssertTrue(companion.waitForExistence(timeout: 5))
    if !companion.isHittable { app.swipeUp() }
    companion.tap()
    XCTAssertTrue(app.buttons["Start Sharing"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.switches["Allow Journal Changes"].firstMatch.value as? String, "0")
  }
}

extension Flow {
  @MainActor func testRoutineRevealAndDismiss() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    let first = app.staticTexts["Full Body"].firstMatch
    let second = app.staticTexts["Upper Body"].firstMatch
    XCTAssertTrue(second.waitForExistence(timeout: 8))
    let title = app.staticTexts["Weekly Goal"].firstMatch
    XCTAssertTrue(title.exists)
    let delete = app.buttons["Delete"].firstMatch
    let origin = second.frame.minY
    let row = app.buttons.containing(.staticText, identifier: "Full Body").firstMatch
    let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -24, dy: 0)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
    XCTAssertFalse(delete.exists)
    XCTAssertFalse(app.buttons["Save"].exists)
    row.swipeLeft()
    XCTAssertTrue(delete.waitForExistence(timeout: 3))
    XCTAssertEqual(second.frame.minY, origin, accuracy: 1)
    capture("First routine revealed")
    row.swipeRight()
    XCTAssertTrue(delete.waitForNonExistence(timeout: 3))
    second.swipeLeft()
    XCTAssertTrue(delete.waitForExistence(timeout: 3))
    app.swipeUp()
    XCTAssertTrue(delete.waitForNonExistence(timeout: 3))
    if !app.buttons["New Routine"].isHittable { app.swipeUp() }
    XCTAssertTrue(app.buttons["New Routine"].isHittable)
    XCTAssertTrue(first.exists)
  }
}

extension Flow {
  @MainActor func testTodayLargestText() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-testJournal", UUID().uuidString,
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    let goal = app.staticTexts["Weekly Goal"]
    XCTAssertTrue(goal.waitForExistence(timeout: 8))
    let count = app.staticTexts["0 of 3 workouts"]
    XCTAssertGreaterThanOrEqual(count.frame.minY, goal.frame.maxY)
    XCTAssertTrue(app.buttons["Start Workout"].exists)
    capture("Today largest text")
    app.swipeUp()
    let routines = app.staticTexts["Routines"].firstMatch
    let importButton = app.buttons["Import"]
    XCTAssertTrue(importButton.isHittable)
    XCTAssertGreaterThanOrEqual(importButton.frame.minY, routines.frame.maxY)
    capture("Routines largest text")
  }
}

extension Flow {
  @MainActor func testEditExerciseName() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.staticTexts["Upper Body"].firstMatch.tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    app.buttons["Options for Bench Press"].firstMatch.tap()
    app.buttons["Edit Name"].tap()
    let field = app.textFields["Exercise name"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Apply"].isEnabled)
    field.typeText(" Test")
    app.buttons["Same exercise"].tap()
    app.buttons["Apply"].tap()
    let renamed = app.buttons["Options for Bench Press Test"].firstMatch
    XCTAssertTrue(renamed.waitForExistence(timeout: 4))
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 4))
    app.staticTexts["Upper Body"].firstMatch.tap()
    app.buttons["Exercise Bench Press Test"].firstMatch.tap()
    XCTAssertTrue(renamed.waitForExistence(timeout: 4))
    renamed.tap()
    app.buttons["Edit Name"].tap()
    field.typeText(" Two")
    app.buttons["New exercise"].tap()
    app.buttons["Apply"].tap()
    XCTAssertTrue(app.buttons["Options for Bench Press Test Two"].waitForExistence(timeout: 4))
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 4))
    app.staticTexts["Upper Body"].firstMatch.tap()
    app.buttons["Exercise Bench Press Test"].firstMatch.tap()
    XCTAssertTrue(renamed.waitForExistence(timeout: 4))
  }
}

extension Flow {
  @MainActor func testSwapAndCorrectHistory() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Skip"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Skip"].firstMatch.waitForNonExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["1 set done"].exists)
    app.buttons["Options for Squat"].firstMatch.tap()
    app.buttons["Swap Exercise"].firstMatch.tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("goblet")
    app.buttons["Goblet Squat"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Options for Goblet Squat"].waitForExistence(timeout: 5))
    app.buttons["Options for Goblet Squat"].firstMatch.tap()
    let revert = app.buttons["Revert Exercise"].firstMatch
    XCTAssertTrue(revert.waitForExistence(timeout: 4))
    revert.tap()
    XCTAssertTrue(app.buttons["Options for Goblet Squat"].waitForNonExistence(timeout: 4))
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.tabBars.buttons["History"].tap()
    app.staticTexts["Full Body"].firstMatch.tap()
    app.buttons["Edit"].firstMatch.tap()
    app.buttons["Add Set"].firstMatch.tap()
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Repeat Workout"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts.matching(identifier: "8 reps").count, 2)
  }
}

extension Flow {
  @MainActor func testHealthExportStartsOffAndNewRoutineIsReachable() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Settings"].tap()
    let toggle = app.switches["Save to Apple Health"].firstMatch
    if !toggle.isHittable { app.swipeUp() }
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "0")
    app.buttons["Close"].tap()
    app.swipeUp()
    app.buttons["New Routine"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Add Exercise"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].tap()
  }
}

extension Flow {
  @MainActor func testWeeklySchedule() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    let goal = app.staticTexts["Weekly Goal"].firstMatch
    XCTAssertTrue(goal.waitForExistence(timeout: 8))
    app.buttons["Weekly Schedule"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Weekly Schedule"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["Weekly Schedule"].waitForNonExistence(timeout: 5))
    goal.press(forDuration: 1.2)
    let editSchedule = app.buttons["Edit Schedule"].firstMatch
    XCTAssertTrue(editSchedule.waitForExistence(timeout: 5))
    editSchedule.tap()
    XCTAssertTrue(app.navigationBars["Weekly Schedule"].waitForExistence(timeout: 5))
    capture("Weekly schedule")
    for day in Calendar.current.standaloneWeekdaySymbols {
      XCTAssertTrue(
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", day)).firstMatch
          .waitForExistence(timeout: 4))
    }
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["Weekly Schedule"].waitForNonExistence(timeout: 4))
    let upNext = app.staticTexts["Up Next"].firstMatch
    XCTAssertTrue(upNext.waitForExistence(timeout: 5))
    upNext.press(forDuration: 1.2)
    XCTAssertTrue(editSchedule.waitForExistence(timeout: 5))
    editSchedule.tap()
    XCTAssertTrue(app.navigationBars["Weekly Schedule"].waitForExistence(timeout: 5))
    let today = Date.now.formatted(.dateTime.weekday(.wide))
    let todayPicker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", today))
      .firstMatch
    XCTAssertTrue(todayPicker.waitForExistence(timeout: 4))
    todayPicker.tap()
    let upperBody = app.buttons["Upper Body"].firstMatch
    XCTAssertTrue(upperBody.waitForExistence(timeout: 4))
    upperBody.tap()
    app.buttons["Save"].tap()
    XCTAssertTrue(app.navigationBars["Weekly Schedule"].waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.staticTexts["Up Next · \(today)"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Upper Body"].firstMatch.exists)
  }
}

final class Performance: XCTestCase {
  @MainActor func testLaunch() {
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    let options = XCTMeasureOptions()
    options.iterationCount = 5
    measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
      app.launch()
    }
  }

  @MainActor func testWorkoutHitches() {
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString, "-measureWorkoutFrames"]
    app.launch()
    app.buttons["Start Workout"].tap()
    XCTAssertTrue(app.buttons["Complete set 1"].firstMatch.waitForExistence(timeout: 5))
    let options = XCTMeasureOptions()
    options.iterationCount = 3
    measure(metrics: [XCTHitchMetric(application: app)], options: options) {
      app.buttons["Complete set 1"].firstMatch.tap()
      app.buttons["Skip"].tap()
      app.buttons["Undo set 1"].firstMatch.tap()
      app.swipeUp()
      app.swipeDown()
    }
    app.buttons["Minimize"].tap()
    XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
  }
}

extension Flow {
  @MainActor func testConfirmHistoryExerciseRemoval() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.tabBars.buttons["History"].tap()
    app.staticTexts["Full Body"].firstMatch.tap()
    app.buttons["Edit"].tap()
    let remove = app.buttons["Remove Squat"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    app.textFields["Set 1 repetitions"].firstMatch.tap()
    app.buttons["Previous"].firstMatch.tap()
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].firstMatch.waitForNonExistence(timeout: 3))
    remove.tap()
    app.buttons["Keep Exercise"].tap()
    XCTAssertTrue(remove.exists)
    XCTAssertTrue(app.buttons["Save"].isEnabled)
    remove.tap()
    app.buttons["Remove Exercise"].tap()
    XCTAssertTrue(remove.waitForNonExistence(timeout: 3))
    XCTAssertFalse(app.buttons["Save"].isEnabled)
    app.buttons["Cancel"].tap()
    app.buttons["Edit"].tap()
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
  }

  @MainActor func testKeepWorkingOutFromBothPrompts() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Skip"].firstMatch.tap()
    let keep = app.buttons["Keep Working Out"]
    app.buttons["Finish"].tap()
    keep.tap()
    XCTAssertTrue(app.buttons["Undo set 1"].firstMatch.exists)
    let discard = app.buttons["Discard Workout"].firstMatch
    for _ in 0..<7 {
      if discard.exists && discard.isHittable { break }
      app.swipeUp()
    }
    discard.tap()
    keep.tap()
    XCTAssertTrue(app.buttons["Finish"].isEnabled)
    app.buttons["Finish"].tap()
    XCTAssertTrue(app.staticTexts["Save 1 completed set?"].waitForExistence(timeout: 3))
  }

  @MainActor func testRestOnlyBetweenSetsOfSameExercise() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    let skip = app.buttons["Skip"].firstMatch
    app.buttons["Complete set 1"].firstMatch.tap()
    XCTAssertTrue(skip.waitForExistence(timeout: 5))
    skip.tap()
    app.buttons["Complete set 2"].firstMatch.tap()
    XCTAssertTrue(skip.waitForExistence(timeout: 5))
    app.buttons["Complete set 3"].firstMatch.tap()
    XCTAssertTrue(skip.waitForNonExistence(timeout: 3))
    XCTAssertFalse(skip.waitForExistence(timeout: 1))
    XCTAssertTrue(app.staticTexts["3 sets done"].exists)
  }

  @MainActor func testLastUncheckedSetEndsRest() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Empty Workout"].tap()
    app.buttons["Add Exercise"].tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("plank")
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Plank")).firstMatch.tap()
    XCTAssertTrue(app.textFields["Set 1 seconds"].firstMatch.waitForExistence(timeout: 5))
    let skip = app.buttons["Skip"].firstMatch
    app.buttons["Complete set 3"].firstMatch.tap()
    XCTAssertTrue(skip.waitForExistence(timeout: 5))
    app.buttons["Complete set 1"].firstMatch.tap()
    XCTAssertTrue(skip.waitForExistence(timeout: 5))
    app.buttons["Complete set 2"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["3 sets done"].waitForExistence(timeout: 5))
    XCTAssertTrue(skip.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["restCountdown"].exists)
    app.buttons["Undo set 3"].firstMatch.tap()
    app.buttons["Complete set 3"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["3 sets done"].waitForExistence(timeout: 5))
    XCTAssertFalse(skip.waitForExistence(timeout: 1))
  }
}

extension Flow {
  @MainActor func testAddedExerciseShowsLastSetsAcrossRoutines() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.buttons["Empty Workout"].tap()
    app.buttons["Add Exercise"].tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("Squat")
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Squat")).firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Set 1 previous 8 reps"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textFields["Set 1 weight"].firstMatch.value as? String ?? "", "")
    XCTAssertTrue(app.staticTexts["0 sets done"].exists)
  }
}

extension Flow {
  @MainActor func testChangedExerciseAutomaticallyUsesMatchingHistory() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Start Workout"].tap()
    app.buttons["Complete set 1"].firstMatch.tap()
    app.buttons["Finish"].tap()
    app.buttons["Finish Workout"].tap()
    XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    app.buttons.containing(.staticText, identifier: "Upper Body").firstMatch.tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    app.buttons["Options for Bench Press"].firstMatch.tap()
    app.buttons["Edit Name"].tap()
    let field = app.textFields["Exercise name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Bench Press".count))
    field.typeText("Squat")
    XCTAssertTrue(app.staticTexts["Previous sets will come from your last workout with Squat."].waitForExistence(timeout: 5))
    app.buttons["Apply"].tap()
    let previous = app.buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS %@", "Set 1 target", "previous 8 reps"))
    XCTAssertTrue(previous.firstMatch.waitForExistence(timeout: 5))
    capture("Routine with previous sets")
  }
}

extension Flow {
  @MainActor func testGymAndTrainingSettings() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.buttons["Settings"].tap()
    for name in ["Rest by Exercise", "Progressive Overload", "Multiple Gyms"] {
      let toggle = app.switches[name].firstMatch
      if !toggle.isHittable { app.swipeUp() }
      if toggle.value as? String != "1" { toggle.switches.firstMatch.tap() }
      XCTAssertEqual(toggle.value as? String, "1")
    }
    capture("Training settings")
    let manage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Manage Gyms'")).firstMatch
    if !manage.isHittable { app.swipeUp() }
    manage.tap()
    for name in ["Home", "Campus"] {
      app.buttons["Add Gym"].tap()
      let field = app.textFields["Gym name"]
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
      field.tap()
      field.typeText(name)
      app.buttons["Save"].firstMatch.tap()
      XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 4))
    }
    app.navigationBars.buttons.firstMatch.tap()
    app.navigationBars["Settings"].buttons["Close"].tap()
    capture("Gym on Today")
    for label in ["Gym, Home", "Choose Routine, Full Body"] {
      let menu = app.buttons[label].firstMatch
      XCTAssertTrue(menu.waitForExistence(timeout: 5))
      XCTAssertEqual(menu.buttons.matching(NSPredicate(format: "label == ''")).count, 0)
    }
    app.buttons["Gym, Home"].tap()
    XCTAssertTrue(app.buttons["Campus"].waitForExistence(timeout: 4))
    capture("Choose gym")
    app.buttons["Campus"].tap()
    XCTAssertTrue(app.buttons["Gym, Campus"].waitForExistence(timeout: 4))
    app.buttons["Choose Routine, Full Body"].tap()
    XCTAssertTrue(app.buttons["Upper Body"].firstMatch.waitForExistence(timeout: 4))
    capture("Choose routine")
    app.buttons["Upper Body"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Choose Routine, Upper Body"].waitForExistence(timeout: 4))
    let row = app.staticTexts["Upper Body"].firstMatch
    if !row.isHittable { app.swipeUp() }
    row.tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    let campus = app.switches["Campus"].firstMatch
    XCTAssertTrue(campus.waitForExistence(timeout: 5))
    capture("Exercise configuration")
    if !campus.isHittable { app.swipeUp() }
    campus.switches.firstMatch.tap()
    XCTAssertEqual(campus.value as? String, "0")
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Start Workout"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Options for Lat Pulldown"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Options for Bench Press"].exists)
  }

  @MainActor func testPauseAndFailure() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString]
    app.launch()
    app.staticTexts["Upper Body"].firstMatch.tap()
    let bench = app.buttons["Exercise Bench Press"].firstMatch
    bench.swipeLeft()
    app.buttons["Pause"].firstMatch.tap()
    let resume = app.buttons["Resume Bench Press"]
    if !resume.isHittable { app.swipeUp() }
    resume.tap()
    if !bench.isHittable { app.swipeDown() }
    bench.tap()
    app.buttons["Set 1 target"].firstMatch.tap()
    app.buttons["Failure"].tap()
    app.switches["Apply All"].tap()
    capture("Failure target")
    app.buttons["Apply"].tap()
    XCTAssertEqual(app.buttons["Set 2 target"].firstMatch.value as? String, "To failure")
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Start Workout"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["To failure"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Complete set 1"].firstMatch.isEnabled)
  }
}

extension Flow {
  @MainActor func testProgressionAfterTwoWorkoutsAndRestOverride() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-testJournal", UUID().uuidString, "-exerciseRest", "YES", "-progressionHints", "YES"]
    app.launch()
    let routine = app.staticTexts["Upper Body"].firstMatch
    routine.tap()
    app.buttons["Exercise Bench Press"].firstMatch.tap()
    app.buttons["Set 1 target"].firstMatch.tap()
    app.buttons["Range"].tap()
    app.buttons["5–8"].tap()
    app.switches["Apply All"].tap()
    app.buttons["Apply"].tap()
    app.descendants(matching: .any)["ExerciseRestTimer"].firstMatch.tap()
    app.buttons["Off"].firstMatch.tap()
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["Save"].tap()
    let hint = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Try a heavier weight'")).firstMatch
    for session in 0...2 {
      XCTAssertTrue(routine.waitForExistence(timeout: 6))
      if !routine.isHittable { app.swipeUp() }
      routine.tap()
      app.buttons["Start Workout"].firstMatch.tap()
      let weight = app.textFields["Set 1 weight"].firstMatch
      XCTAssertTrue(weight.waitForExistence(timeout: 5))
      if session == 2 {
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        capture("Progression suggestion")
        break
      }
      XCTAssertFalse(hint.exists)
      weight.tap()
      for set in 1...3 {
        app.typeText("40")
        app.buttons["Next"].firstMatch.tap()
        app.typeText("8")
        if set < 3 { app.buttons["Next"].firstMatch.tap() }
      }
      app.buttons["Done"].firstMatch.tap()
      for set in 1...3 {
        let complete = app.buttons["Complete set \(set)"].firstMatch
        if !complete.isHittable { app.swipeUp() }
        complete.tap()
        XCTAssertFalse(app.buttons["Skip"].exists)
      }
      app.buttons["Finish"].tap()
      app.buttons["Finish Workout"].tap()
      XCTAssertTrue(app.buttons["Minimize"].waitForNonExistence(timeout: 5))
    }
  }
}
