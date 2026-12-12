# Move interface review

The baseline device is an iPhone 17 Pro simulator in portrait on iOS 27. The UI tests use temporary journals. Run the Move scheme’s tests in Xcode and open the attachments for captures at normal and accessibility text sizes.

| Area | Finding | Change |
| --- | --- | --- |
| Today | The artwork competes with larger titles and the start button. | Give larger text the whole card. Keep the equipment image at regular sizes and increase button type. |
| Routines and History | A full swipe could erase a routine or completed session. | Reveal Delete, then ask for confirmation. Cancel preserves the row. |
| Workout | Plain numbers looked like static text. Set and exercise controls had inconsistent target sizes. | Use inset numeric fields and 44-point targets. At accessibility sizes arrange each set vertically with unit labels and visible completion actions. |
| Rest | At larger sizes the timer and buttons competed for one line. | Stack the timer above controls at accessibility sizes. Keep it within the bottom safe area. |
| Live Activity | A stale compact timer could look active. Long exercise names had little horizontal space on the Lock Screen. | Show completion in compact and minimal states, remove stale controls, and separate exercise text and controls vertically. |
| Progress | Labels and counts shared a narrow column beside the body map. | Stack the map above the group list from XXL onward. |
| Import | A multi-year export could enter a single-routine parser. | Separate draft review from history import. Give history a cancellable background reader, explicit units for unlabeled CSV, and duplicate checks. |

## Checks that need a device or external data

- Check the compact and expanded Dynamic Island, a second concurrent Live Activity, Lock Screen controls, expiration while suspended, haptics and always-on display on a physical device.
- Compare a real export against its original tracker before relying on it. The tests use synthetic tables, JSON arrays and JSON Lines. Notes, distances and effort ratings are outside Move’s current workout model.
- Verify free-form extraction with Apple Intelligence enabled. Test the system Files provider with a shared folder and an offline phone. The MCP integration test uses a temporary local directory.

## Editor follow-up

The iPhone 18 Pro review reproduced a serious input issue. Tapping before a default zero could turn 135 into 1,350. Fresh sets now open with blank weight and rep fields. Tapping an existing value selects its digits. The regression test sets an 8–12 rep target, logs 135 × 12, finishes the workout and reopens the routine. It verifies the previous result is visible while the new weight field remains empty. Invalid sets get an inline explanation. Unchecked sets no longer block finishing a valid workout.

The same review observed clipped text in the expanded Island and a timer that continued counting down immediately after an extension tap. The revised widget insets the text and displays the exercise. Extension now consults the running activity’s state. A screenshot alone cannot establish which process handled a tap.

## Simulator coverage

Three Gemini Hydrogen reviews ran on temporary copies. The provider reported Gemini 4 Hydrogen High. The reviewers used separate simulator models and disposable journals.

- **iPhone 17 Pro Max** covered Today, routines, sheet presentation, settings, text import and large text. The original Import target was 19 points tall and the numeric fields were 22 points tall. Their new layouts reserve at least 44 points. Settings opens at full height for accessibility sizes.
- **iPhone 18 Pro** covered editing, search, numeric keyboards, swipe dismissal, set deletion, rest, minimizing, finishing and discarding. One temporary UI test stopped when Add Set had scrolled offscreen. The maintained custom exercise test covers adding a set and removing the exercise.
- **iPhone 18 Pro Max** covered empty and populated screens, 45-row pagination, repeating, chart filters, scrubbing, muscle selection and history deletion. The reviewer exercised the scrub gesture without asserting an exact selected value.
- **iPhone 17 Pro** is the regression target. Workout details now show long titles in a wrapping row and omit zero weight on bodyweight sets. Selecting a muscle brings results into view. History search reads beyond the visible page and matches workouts and exercises. The database test covers 55 search results and treats a percent sign literally.

The repeat-workout regression originally tapped the covered list button twice. The confirmation now has the distinct label Discard. The test waits for the editor to close, then checks that Repeat Workout is enabled again. The suite also waits for sheet dismissal before switching tabs.

## Verification on December 11, 2026

The complete Move scheme passed 11 journal tests and 10 interface tests on iPhone 17 Pro, iOS 27. The companion integration test passed in both read-only and opt-in draft modes. The 10,000-record import uses synthetic data. A second test cancels mid-file and checks that no history or exercise totals remain.

The compact Island showed the timer glyph and countdown. The expanded view showed Rest, the exercise name, the countdown and both controls inside the curved edges. The first screenshot after tapping +30s preceded delivery of the intent. Simulator logs showed Move invoking ExtendRest. The strengthened regression waits for the original 90-second timer to rise above its prior range after returning to the app. It passed on the iPhone 17 Pro simulator.

Outstanding verification includes completing a Files export, testing a live shared folder, and exercising all hardware-only states listed above. A screenshot of one simulator state cannot establish complete coverage of all system controls.
