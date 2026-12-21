# Building and testing Move

[Back to Move](../README.md)

## Project layout

| Path | Responsibility |
| --- | --- |
| [Move/MoveApp.swift](../Move/MoveApp.swift) | App entry point, tabs, Today, scheduling and settings |
| [Move/Editor.swift](../Move/Editor.swift) | Routine editor, live set entry, rest controls and finish sheet |
| [Move/Store.swift](../Move/Store.swift) and [Move/Database.swift](../Move/Database.swift) | Workout state, local persistence and queries |
| [Move/History.swift](../Move/History.swift) | History, workout details and progress charts |
| [Shared](../Shared) and [Rest](../Rest) | Timer state and the WidgetKit extension |
| [Companion](../Companion) | Optional Rust MCP server and its tests |

## Device setup

Open the checked-in project and select the **Move** scheme. For a device build, configure **Signing & Capabilities** for both the app and extension. Use the same team, unique bundle identifiers and an app profile with the HealthKit capability. Keep the extension identifier prefixed by the app identifier. Changing the app identifier creates a separate installation with its own journal.

The [project specification](../project.yml) defines the deployment target, bundle IDs, capabilities and version. If you change these in Xcode, also update the specification before regenerating. Run `xcodegen generate` with XcodeGen 2.49.1 from the repository root and review the generated changes.

## Tests

Choose **Product → Test** in Xcode, or substitute an installed simulator ID in this command.

```sh
xcodebuild -showdestinations -scheme Move
xcodebuild test -scheme Move -destination "platform=iOS Simulator,id=YOUR_SIMULATOR_ID" \
  -parallel-testing-enabled NO -only-testing:MoveTests -only-testing:MoveUITests/Flow
```

The [UI tests](../UITests/Flow.swift) use a separate journal. In a Debug build, the launch arguments `-testJournal` followed by a fresh UUID load sample routines. Add `-emptyJournal YES` to test first launch. Normal launches do not seed those routines.

Check alarm sound and Live Activity controls on a locked iPhone. Use a device with Apple Intelligence available to test notes extraction. Test Apple Health separately with permission allowed and denied.

Before committing, run `python3 Scripts/check_no_comments.py`. For companion changes, run the [companion checks](companion.md#verify-the-companion).

## Release and renewal

1. Update `MARKETING_VERSION` and increment `CURRENT_PROJECT_VERSION` in the project specification. Regenerate the project and verify both targets have the same version.
2. Build the Release configuration for iOS. For a public unsigned IPA, build with `CODE_SIGNING_ALLOWED=NO` and put `Move.app` under `Payload/` at the root of the ZIP archive. Include the nested MoveRest extension. Verify both bundle versions and exclude personal signing profiles, symbols and debug paths.
3. Tag the tested commit and publish the IPA with its SHA-256 checksum. State the signing requirement in the release notes.

### Personal signing jobs

[Scripts/refresh_move.py](../Scripts/refresh_move.py) supports an existing signing Mac with a paired device, a developer-installed copy of Move, saved installation state and a scheduled job. These are local prerequisites. Cloning this repository or downloading an IPA does not set them up.

The script reads committed releases from local `main`. It compares the version and build number with the saved installation, verifies the app and extension, and checks the installed version again after deployment. It attempts renewal when the earlier profile expiration is within three days. The Mac must be able to sign and reach the phone. Run `python3 -m unittest Scripts.test_refresh_move` to test the decision logic without installing anything.
