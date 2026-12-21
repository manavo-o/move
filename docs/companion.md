# Connect an AI client to Move

[Back to Move](../README.md)

The Rust companion runs on your Mac over standard input and output. The iPhone controls access to your journal. Use a trusted client because it may share results with its model provider.

## Set up once

Build with a recent stable Rust toolchain from the repository root. Use the updated iPhone app for the new tools.

```sh
cargo build --release --locked --manifest-path Companion/Cargo.toml
Companion/target/release/move-mcp --config
```

Merge the printed `move` entry into your client's MCP configuration. It includes the absolute path and `--live`. Replace any old Python entry and restart the client. Keep the executable at that path. Clients with separate fields can use the printed command and argument directly.

The server includes the [Move journal skill](../Companion/skills/move-journal/SKILL.md) in its initialization instructions. Clients with skill discovery can also install the `move-journal` folder.

## Pair for each live session

1. Connect both devices to the same Wi-Fi network with IPv4. Open **Today → Settings → MCP Companion** on iPhone.
2. Sharing starts read-only. Enable **Allow Journal Changes** before starting to permit edits and permanent deletions. Tap **Start Sharing** and keep the screen open.
3. Run `Companion/target/release/move-mcp --pair` on your Mac. Paste the code at the hidden prompt. Keep it out of chat and configuration files. The companion verifies the connection before replacing the session file in `~/.move`.
4. Ask “What did I lift in my last workout?” or “How has my squat changed since January?”

Stop sharing, leave the screen or background Move to end access. Pair again after restarting sharing. The server picks up a new pairing on its next call.

## Live tools

| Task | Tools |
| --- | --- |
| Review training | `training_totals`, `search_exercises`, `exercise_progress`, `search_catalog` |
| Read sessions and templates | `latest_workout`, `list_workouts`, `list_routines`, `get_workout` |
| Manage history | `create_workout`, `update_workout`, `delete_workout` |
| Manage routines | `create_routine`, `update_routine`, `delete_routine` |
| Review and change training settings | `get_plan`, `update_plan` |

For example, ask “Save a routine called Lower with three sets of 6–8 squats at 60 kg and schedule it for Tuesday.” For completed workouts include the date, start and end times, and actual sets. The tools use kilograms and seconds for planks. Each record supports 80 exercises and 50 sets per exercise within a 64 KiB encrypted request.

Updates preserve omitted fields. Supplying exercises replaces the entire list. Supplying a schedule replaces the week, with Sunday as day 1. Deleting a routine clears its scheduled days and keeps completed sessions. Changes affect Move’s journal. They do not edit Apple Health records. The current active workout is readable through `get_plan`. If a write loses its connection, verify the result in Move before trying again.

## Use an exported summary

In Settings choose **Export Exercise Summary** and transfer the JSON file to your computer. Replace `--live` with its absolute path. Restart after replacing the file. The offline tools are `search_exercises` and `training_totals`. Append `--drafts` and an existing directory as separate arguments to enable `propose_routine`. Open drafts through **Today → Import → Choose Routine File**.

## Verify the companion

Run the following from the repository root. Cargo builds the server and a separate Rust client that checks JSON-RPC messages over standard input and output.

```sh
cargo test --locked -p move-mcp
```

The offline test checks summary queries and draft files in a temporary folder. On macOS, the live test uses Xcode to compile a Swift server on localhost. Cargo tests reuse the fixture binary when its source files, Swift target information and macOS SDK version match. Each run creates a new journal and pairing in a temporary home directory. To run only this test, use `cargo test --locked -p move-mcp --test live`.
