# Move

Open Move.xcodeproj in Xcode 27.2 and run the Move scheme on an iPhone with iOS 27. The project includes a WidgetKit extension for rest intervals. Select your development team on the app and extension targets for physical devices. The checked-in project is generated from project.yml using XcodeGen 2.49.1.

## Using Move

- New installs start with an empty journal. Tap **Empty Workout** to add exercises as you go, **New Routine** to plan ahead, or **Import** to bring in a routine. Updating Move keeps your saved routines, schedule, and history.
- Once you have routines, start the featured routine or tap **+** for an empty workout. Tap a routine to customize its sets, add exercises, or start it. Swipe left on a routine or history entry, tap Delete, then confirm.
- Hold **Up Next**, **In Progress**, **Weekly Goal**, or a routine and choose **Edit Schedule**. Pick a routine for each training day, then save. Dots mark scheduled days. Leave every day on Rest to restore automatic suggestions.
- In a routine, tap the icon beside the name or choose **••• → Change Icon** for an exercise. Pick a symbol or choose **Reset Icon**, then tap **Save**. Exercise icons apply to that routine and its future workouts.
- Removing an exercise or deleting its final set asks for confirmation.
- Search by exercise, word fragment, or alias such as RDL. Tap a suggestion or press Search to accept the first result. Unmatched names can be added as custom exercises.
- In a routine, tap a set’s target to choose a fixed count or a range. **Apply to All Sets** updates the entire exercise. New strength exercises start at 8–12 reps. Existing counts stay fixed until changed. Plank targets use seconds.
- In a routine, open the exercise’s **••• → Edit Name** menu. **Same exercise** keeps previous sets, units and the original Progress chart. **New exercise** keeps set targets and loads the most recent sets for the selected exercise across all routines. Adding or swapping an exercise also loads its history automatically. Switching back or choosing **••• → Revert Exercise** restores the earlier history. Progress still shows all sessions for that movement. Move suggests a choice for known names and aliases and uses on-device Apple Intelligence for ambiguous edits when available. You can always choose manually. Tap **Apply**, then **Save** or **Start Workout**. Other routines and past workout names stay unchanged.
- In a workout, shared targets appear beside the exercise name. Mixed targets appear by set. Previous shows the matching set from your last session with that lift across routines. Tap the last workout to review all its sets.
- Weight and actual reps start blank, including when repeating a workout or adding a set. Leave weight blank for bodyweight. For a fixed target, checking an empty rep field accepts the target. For a range, enter the reps you did, even if outside the target. Resuming a workout preserves entered values.
- Check off completed sets. Minimize a session to resume it later. Finishing saves only checked sets.
- During a workout, use an exercise’s **••• → Swap Exercise**. Completed sets stay with the original movement. Unchecked sets keep their targets and clear entered weight and results. Use **••• → Revert Exercise** to move unchecked sets back. The saved routine stays unchanged. Search by name or alias to choose a replacement with the same units. The catalog works offline. On supported devices Apple Intelligence can highlight one alternative from the shortlist.
- In History, open a workout and tap **Edit** to correct its title, weights, reps or seconds, add or remove sets, or add or remove exercises. Save updates Progress and previous results. Cancel discards the draft. Dates and the session ID stay fixed. An older backup with different results for that ID will conflict during import.
- Use the arrows above the keyboard to move between weight, reps and seconds in a workout or History. Tap **Done** or tap outside the field to dismiss the keyboard.
- Completing the last unchecked set of each exercise ends any running rest timer. Allow alarms so iOS can ring even when your phone is locked. Pause, resume, add 30 seconds or skip from Move or the Live Activity. When the timer rings, choose Stop or Repeat. Without alarm access, a crossed-out bell marks a silent countdown with optional foreground haptics.
- After finishing, tap **View recap** above the tabs to review the saved sets, duration and volume. The same workout stays available in **History**.
- Move opens in dark mode. Turn on **Use System Appearance** in Settings to follow your iPhone’s appearance outside Today.
- Tap the gear to change weekly frequency, display units, rest duration, and workout haptics. The goal counts completed workouts in the local calendar week.
- Import one line per exercise, such as `Bench Press 3x8 @ 100 lb`. The structured parser works offline. Free-form notes use Foundation Models when available. Review all extracted values before saving.
- History lets you search across workout and exercise names and repeat a workout. Progress shows best set weight or repetitions per session and primary muscle group totals across all logged workouts.

## Apple Health

Enable **Save to Apple Health** in Settings and allow Move to write workouts. Move sends only newly finished, positive-duration strength sessions and their start and end times. It requests no read access, estimates no calories, and skips imports and older history. Minimized time counts toward duration.

Move saves locally first. Pending exports survive a restart and retry when the app becomes active or another workout finishes. You can also retry in Settings. Turning the switch off clears pending exports. Editing sets or deleting a workout in Move leaves the Apple Health copy alone. To remove it, use Health.

For device builds, enable HealthKit for the app’s signing identifier and use a matching provisioning profile. Verify authorization, denial, retry and a single exported workout in Health on an iPhone.

## Saving and restoring workout history

In History, tap the up-arrow export button, check the completed workout count, then choose **Save to Files**. The JSON Lines file contains all completed workouts, even when search is active. It includes dates, workout IDs, exercise names and sets in kilograms. Store it somewhere private. Routines, preferences and the active workout are excluded.

To restore, use **History → Import History → Choose History File**. Existing identical workouts are skipped. Move preserves fractional seconds in optional `startedReferenceSeconds` and `endedReferenceSeconds` fields measured from January 1, 2001 UTC. Older files with only ISO 8601 dates still work. Export stops if a workout exceeds the import limits below.

## Importing from other trackers

For one routine, use Today → Import. Paste text or choose a UTF-8 text file up to 32 KiB and 80 lines. Examples include `Squat 3x8–12`, `Squat: 3 sets of 8 reps at 60,5 kg`, `Bench Press 100 lbs x 8 x 3` (weight × reps × sets), and `Plank 3×45`. Review the result and name the routine before saving.

For completed workouts, open **History → Import History**, select the units for unlabeled weights, then choose a reading mode. Each mode prepares a private preview. Open **Review workouts** to inspect sets and dates. **Import Workouts** merges the preview in one transaction. Discarding it leaves History untouched.

- **Table or JSON** works offline. Use Strong or Hevy CSV, another UTF-8 table, Move JSON Lines, or a JSON array. JSON objects can be Move workouts or flat set rows with consistent keys. Comma, tab, semicolon and pipe separators are supported, including quoted notes. Keep rows for each session together.
- **Map Columns** handles tables with unfamiliar headers. Choose each field once. Date, exercise and either reps or seconds are required. A row represents one set unless you map a set count. A unit column accepts kg, lb or lbs. Automatic mode recognizes unit-labeled weight columns. Export proprietary spreadsheets to CSV first.
- **Notes** uses on-device Apple Intelligence on supported devices. Choose a dated UTF-8 log, PDF or image. Move reads PDFs one page at a time and uses Vision for images and scanned pages. Each model request gets a small group of lines and brief context from the previous group. Failed batches are split and retried. Each nonempty line has to be assigned to sets, headings or unparsed text. **Save Unparsed Lines** exports the last category before you leave the preview. Check the results carefully. OCR and model extraction can miss or misread values. Text entries are limited to 1,800 UTF-8 bytes per line.

Example table

```csv
Date,Workout,Exercise,Sets,Reps,Weight,Unit
2025-01-01 09:00,Morning,Squat,3,8,65.5,kg
2025-01-01 09:00,Morning,Row,2,10,35,lb
```

Example Move workout

```json
{"id":"FD920AE9-FC8E-4BFC-8CD7-EC5F50611390","name":"Morning","started":"2025-01-01T09:00:00Z","ended":"2025-01-01T10:00:00Z","exercises":[{"name":"Squat","sets":[{"kg":65.5,"reps":8}]}]}
```

Prefer ISO dates. Local times use the phone’s time zone. Slash dates use month/day/year. Durations accept `1h 2m` or `01:02:00`. Missing names become Workout, missing times default to midnight, and omitted weights and durations default to zero. Table sessions use the literal start date/time and title for identity, with a separate namespace for Hevy. Include a time or distinct title for multiple sessions in one day. A changed name or date format can produce a new session. Matching workouts are skipped. Conflicting IDs stop the entire import.

History tracks strength sets and timers. Seconds substitute for missing or zero reps and display as seconds for plank names. Select **Keep Original File** to retain the complete source privately, including fields such as notes, RPE, distances and set types. Find it under **Original files** in Import History to share it or swipe to delete the copy. Original files are separate from the history export.

There is no whole-file model context limit. The structured importer reads 64 KiB chunks, limits individual records to 256 KiB, and supports up to 80 exercises per workout and 50 sets per exercise. Keep Move open and allow disk space for a temporary source copy, preview database, converted notes and the journal transaction. Stopping or failing rolls back the changes. Retrying starts at the beginning.

## Storage and verification

Move stores its SQLite database in Application Support/journal.json.sqlite. The original JSON journal, when present, is imported in one transaction and left untouched. State includes routines, settings and the active workout. Finishing atomically saves a session and its per-exercise records while clearing the active workout. Weights are stored in kilograms. Deleting the app removes its local data.

History searches the SQLite session and lift tables in the background and uses 40-row cursor pages. The workout body is decoded on demand. Indexed, per-exercise time series are read on a separate connection with cancellation and a consistent snapshot. A streaming minimum/maximum reduction keeps up to 262 chart samples, including endpoints. Scrubbing selects the nearest displayed point. Narrow the period for finer resolution. Rendering cost is bounded, while reading all time remains linear in the matching sessions. The large-history test inserts 10,000 synthetic workouts into a temporary database and checks pagination, peak retention, order, endpoints, export and deletion.

The app opts into ProMotion refresh rates. iOS schedules the display. AlarmKit manages rest timers and the system alert. SwiftUI renders the countdown. Workout haptics distinguish completing a set, finishing all sets for a lift and saving a workout.

Run Product > Test to exercise persistence, weekly boundaries, import parsing, and the simulator logging flow. Test the on-device model with Apple Intelligence enabled. Check the system alarm sound, Stop and Repeat on a locked iPhone with alarms and Live Activities enabled.

### Performance checks

Run the optimized storage and search benchmark on a Mac from the project root.

```sh
build=$(mktemp -d)
swiftc -O Move/{Catalog,ExerciseIndex,Store,Database}.swift Scripts/Benchmark.swift -o "$build/benchmark"
"$build/benchmark"
```

Compare several runs on the same idle machine. Reopening a warm journal excludes UI launch. Edit submission measures the caller’s time during a burst. The benchmark times the remaining writes separately and checks the last edit after reopening. Move coalesces consecutive journal changes on a serial queue. A read or transaction closes the current batch. Finishing a workout saves history and journal state together before dismissal. Leaving the active scene requests background time for pending saves. An abrupt process kill can lose changes still in flight.

Run `bash Scripts/ImportBenchmark/run.sh` with Xcode and Rust installed to compare the Swift and Rust CSV scanners. Both optimized executables use the app’s import and SQLite code. Each run imports 100,000 quoted CSV rows into a fresh database and verifies 10,000 sessions. Fixture creation and verification are outside the timed interval. The script builds the Rust library in a temporary directory. The iOS app has no Rust dependency.

For simulator profiling, set `id` to a booted simulator UDID and run each measurement on an idle machine. The launch test measures repeated process launches with warm system caches. Use Instruments’ App Launch template on a freshly booted phone for cold launch.

```sh
xcodebuild test -scheme Move -destination "platform=iOS Simulator,id=$id" -parallel-testing-enabled NO -only-testing:MoveUITests/Performance SWIFT_OPTIMIZATION_LEVEL=-O
frames="$(xcrun simctl get_app_container "$id" com.movejournal.Move data)/tmp/workout-frames.json"
python3 - "$frames" <<'PY'
import json, statistics, sys
with open(sys.argv[1]) as stream:
    intervals = sorted(json.load(stream))
print("Display link intervals in ms", len(intervals), statistics.median(intervals), intervals[int(len(intervals)*0.95)], max(intervals))
print("Intervals over 1.5 times the 120 Hz budget", sum(value > 12.5 for value in intervals))
PY
```

The debug-only display link samples the workout sheet from presentation to minimization, including idle time, set completion, undo, rest and scrolling. Its callbacks measure scheduling cadence. Confirm actual presentation hitches with Animation Hitches on a physical ProMotion iPhone at 120 Hz, where one frame has 8.33 ms. At 60 Hz the expected interval is 16.67 ms.

## Live iPhone access over MCP

Use a trusted Mac on the same IPv4 Wi-Fi network as your iPhone. The Python companion runs over stdio. Move opens a listener only during a sharing session.

1. On the Mac, from the project root, run the following setup once.

   ```sh
   python3.13 -m venv .venv
   .venv/bin/python -m pip install -r Companion/requirements.txt
   ```

2. In Move, open Today → Settings → MCP Companion. Enable **Allow Creating Routines** for write access, then tap **Start Sharing**. Allow local network access if asked. Keep this screen open.
3. Run `.venv/bin/python Companion/server.py --pair` in Terminal. Paste the pairing code at the hidden prompt using Universal Clipboard or enter it from Show Code. Treat the whole code as a password. Keep it out of chats and MCP arguments.
4. Configure your MCP client with the following entry, replacing both paths with absolute paths on your Mac.

   ```json
   {
     "mcpServers": {
       "move": {
         "command": "/absolute/path/Move/.venv/bin/python",
         "args": ["/absolute/path/Move/Companion/server.py", "--live"]
       }
     }
   }
   ```

Try asking for your last squat workout, or ask to save a routine called Friday with three sets of eight squats at 60 kg. Use `list_routines`, `list_workouts` and `get_workout` for saved routines and completed sessions. `search_catalog` finds built-in names and aliases. `search_exercises` returns completed exercise summaries and `training_totals` counts distinct movements and sets. Both searches accept a query and a zero-based offset for pages of 25.

For `create_routine` and offline `propose_routine`, use `{"name":"Squat","sets":3,"kg":60,"reps":8,"maxReps":12}` for 8–12 reps. Omit `maxReps` for fixed counts. Planks use seconds. Known aliases resolve to catalog names. `get_workout` returns ranges in each set’s `target` with `lower` and `upper` bounds. Creation saves immediately. Duplicate routine names are rejected. The companion cannot delete, overwrite, start or finish workouts. Check the list before retrying an interrupted write.

Tap Stop Sharing, leave this screen or background Move to revoke access. Each start generates a fresh key. Repeat step 3 for each session. The companion rereads `~/.move/session` (owner-only permissions) on every call. The key protects requests and responses with AES-GCM and a fresh challenge per connection. Anyone with the code and network access can use the current permissions. Your MCP client may send workout data to its model provider. Guest Wi-Fi isolation or a firewall can block pairing.

Run `.venv/bin/python Companion/test_live.py` on macOS with Xcode to test MCP over loopback against a temporary Swift journal. For device testing, confirm the Requests counter increases, a created routine appears in Today after leaving sharing, and subsequent requests fail until paired again.

## Offline desktop MCP companion

In Settings, choose Export Exercise Summary and transfer the resulting JSON file to a trusted computer. The summary contains exercise names (including custom names), set counts, session counts per lift, maximum weights in kg and maximum reps or seconds. It omits dates, individual sessions and routines. This file is a summary and cannot restore a journal.

Use a Python 3.13 virtual environment and the official MCP Python SDK. From the project root run

```sh
python3.13 -m venv .venv
.venv/bin/python -m pip install -r Companion/requirements.txt
.venv/bin/python Companion/test_server.py
```

Configure a trusted MCP client with the absolute path to .venv/bin/python as its command. Pass two arguments, the absolute paths to Companion/server.py and the exported JSON. The server reads the file once and provides search_exercises and training_totals over stdio. It has no network listener. The default configuration is read-only.

To let an agent propose workouts, append `--drafts` and the absolute path of an existing folder visible in Files, such as a dedicated iCloud Drive folder. This enables `propose_routine`. It creates a uniquely named UTF-8 text file in that folder. On iPhone, open Today → Import → Choose Routine File, review the exercises, then Save or Start Workout. The folder provider handles file sync. The companion cannot edit the phone database or auto-approve drafts. Summary refreshes remain manual.

The client can share returned values with its model provider. Restart the server with a newer export to refresh the data.

## Artwork

Open Move/AppIcon.icon in Icon Composer to edit the three SVG layers for the grip and plates. The default gradient, dark background and tinted overrides also support system clear renditions. Artwork/Preview.png is the default Icon Composer preview. To regenerate the equipment illustration from the project root, install Pillow and run

```sh
clang++ -std=c++17 -O3 Artwork/render.cpp -o /tmp/move-render
/tmp/move-render | python3 Artwork/export.py
```

The renderer is an offline development tool and is excluded from the iOS targets.

## Personal iPhone renewal

On the signing Mac, two LaunchAgents check their paired iPhones at login and every two hours. `local.movejournal.refresh` checks at 15 minutes past even hours and `local.movejournal.refresh.ganesh` at 30 minutes past. Both install updates and renew signing over Wi-Fi or USB using the Apple account in Xcode. Keep the Mac signed in and bring each iPhone onto the same Wi-Fi regularly. Unlock the phone if deployment needs it. Screen mirroring is optional.

For a release, increase `CURRENT_PROJECT_VERSION` in project.yml, update `MARKETING_VERSION` if needed, run `xcodegen generate`, and commit the generated project and app sources to local `main`. The job builds a newer version from that commit on its next successful check. It ignores uncommitted changes, other branches, and commits with the same version and build. It never pulls remote changes. Keep the existing bundle IDs and signing team.

The job saves the installed release source under `~/Library/Application Support/MoveSigning/Releases` and renews when either profile has three days or less left. It verifies the signed app and rest extension before installing in place. A failed install is retried on later checks. If a new build fails when renewal is due, the job retries with the saved release. It skips removed apps and refuses to downgrade a newer installation.

The first phone stores its files in `~/Library/Application Support/MoveSigning` and the second uses the `Ganesh` subfolder. Check `refresh.log`, `build.log`, and `installed.json` for status and the earliest expiry in UTC. To check immediately, run `launchctl kickstart gui/$(id -u)/local.movejournal.refresh` or `launchctl kickstart gui/$(id -u)/local.movejournal.refresh.ganesh`. The installed copy of Scripts/refresh_move.py runs independently of working-tree edits. Free signing still expires if the Mac cannot sign and reach the phone in time.
