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

From the repository root, run `cargo test --locked` to test the companion, journal transport, comment checker and signing updater. The [live companion test](companion.md#verify-the-companion) requires macOS and Xcode. The iOS app and UI tests run separately in Xcode.

Before committing, run `python3 Scripts/check_no_comments.py`. This compatibility launcher runs the Rust checker. To use it directly, run `cargo run --locked --release --bin check-no-comments`. Append `--` and file or directory paths to check a subset.

## Release and renewal

1. Update `MARKETING_VERSION` and increment `CURRENT_PROJECT_VERSION` in the project specification. Regenerate the project and verify both targets have the same version.
2. Build the Release configuration for iOS. For a public unsigned IPA, build with `CODE_SIGNING_ALLOWED=NO` and put `Move.app` under `Payload/` at the root of the ZIP archive. Include the nested MoveRest extension. Verify both bundle versions and exclude personal signing profiles, symbols and debug paths.
3. Tag the tested commit and publish the IPA with its SHA-256 checksum. State the signing requirement in the release notes.

### Personal signing jobs

The [Rust updater](../Scripts/src/bin/refresh-move/main.rs) works with an existing signing Mac, paired device, developer-installed copy of Move and saved installation receipt. Cloning this repository or downloading an IPA does not set them up.

Build with `cargo build --release --locked -p move-tools`. Copy `Companion/target/release/refresh-move` to a stable location outside the build directory before pointing a scheduled job at it. The command accepts the following arguments.

```sh
refresh-move DEVICE TEAM REPO [--profile NAME] [--verify-only]
```

Use the paired device identifier, development team and absolute repository path. By default the updater uses `~/Library/Application Support/MoveSigning`. A named profile selects a subdirectory with its own receipts, saved sources and build. Both layouts share a lock. Use `--verify-only` to check the local signed app, extension and receipt without contacting the phone, installing software or renewing profiles.

The updater reads committed releases from local `main`, compares version and build numbers, and checks the installed version before and after deployment. It renews when either profile has three days or less remaining. A verified staged build can wait for the phone to reconnect. If the device disconnects during final verification, the next run reconciles the pending receipt with the phone before deciding whether to install. Run `cargo test --locked -p move-tools --bin refresh-move` to exercise the decision logic with isolated test data.
