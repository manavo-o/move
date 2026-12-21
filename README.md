# Move

Move is a strength training log for iPhone. Plan a routine, see what you lifted last time, and check off sets as you go. Move times the rest between sets and stops the countdown when you finish an exercise.

Your journal lives on your phone. You can log workouts and review progress offline without creating an account.

[Download the latest release](https://github.com/manavo-o/move/releases/latest) · [Build with Xcode](#run-move) · [Import a training log](docs/imports.md) · [Connect an AI client](#connect-an-ai-client-with-mcp) · [Report an issue](https://github.com/manavo-o/move/issues)

<p align="center">
  <img src="docs/images/today.png" alt="Today showing the next routine, weekly goal and saved routines" width="30%">
  <img src="docs/images/workout.png" alt="A squat set checked off with pause, extend and skip controls for the rest timer" width="30%">
  <img src="docs/images/progress.png" alt="Progress showing a squat result and the muscles trained" width="30%">
</p>

*Today, a workout in progress, and Progress on an iPhone simulator with sample data. A new journal starts empty.*

## Run Move

Move targets **iPhone on iOS 27.0 or later**. The project includes the app and the MoveRest extension. The quickest way to try both is to open the checked-in project on a Mac. This release was built with Xcode 27.2.

```sh
git clone https://github.com/manavo-o/move.git
cd move
open Move.xcodeproj
```

Select the **Move** scheme, choose an iPhone simulator running iOS 27 and press **⌘R**. You don’t need XcodeGen or the Rust companion to run the app.

For a physical iPhone, select your development team for **Move** and **MoveRest**. If the bundle IDs are unavailable, choose a unique app ID and use the same ID with `.Rest` appended for the extension. The app target uses HealthKit. See [device setup and testing](docs/development.md).

The IPA on the [latest release page](https://github.com/manavo-o/move/releases/latest) is **unsigned**. Both the app and its extension need signing before installation. Building with Xcode handles signing when you select your team.

## Try a workout

On **Today**, tap **Import** and paste this three-exercise routine. You can also start with **Empty Workout** and add exercises as you train.

```text
Squat 3x8
Bench Press 3x8-12
Plank 3x45
```

1. Tap **Review Routine**, name it and choose **Start Workout**.
2. Enter your squat weight and check the first set. A blank rep field accepts the fixed target of eight. For bench press, enter the actual number you did. Planks use seconds.
3. Move between fields with the keyboard arrows. Tap **Done** or anywhere outside a field to dismiss the keyboard. Use the down arrow at the top to minimize the session and **Resume** to return.
4. Tap **Finish** to review the completed set count. **Finish Workout** saves only checked sets. **Keep Working Out** returns to the session.

## After your first session

| If you want to… | In Move |
| --- | --- |
| Train on a schedule | Hold **Weekly Goal** on Today and choose **Edit Schedule**. |
| Repeat a workout or correct a set | Open a session in **History** and choose **Repeat Workout** or **Edit**. |
| Compare lifts over time | In **Progress**, choose an exercise, metric and date range. The muscle map counts sets by primary muscle group. |
| Bring in past workouts | Use **History → Import History** for Strong, Hevy, tables, JSON or dated notes. [See supported formats](docs/imports.md). |

[Workout guide](docs/workouts.md) covers targets, exercise swaps, timers and Apple Health.

## Connect an AI client with MCP

Move’s optional Rust companion gives an MCP client on your Mac access to your iPhone journal over Wi-Fi. It starts **read-only**. Ask “What did I lift on my last leg day?” or “How has my bench press changed since June?” The companion includes a [skill for AI clients](Companion/skills/move-journal/SKILL.md) with examples for logging sets and reading progress.

1. On an Apple silicon Mac, download the companion ZIP from the [latest release](https://github.com/manavo-o/move/releases/latest), extract it into a permanent folder and open Terminal there. The binary is ad hoc signed and unnotarized. You can also [build it from source](docs/companion.md#set-up-once) with Cargo.
2. Run `./move-mcp --config`. Add the printed `move` entry to your client’s MCP configuration and restart the client. If you used the Python companion, replace its old entry.
3. On the same Wi-Fi network, open **Today → Settings → MCP Companion** on iPhone. Choose your access level, then tap **Start Sharing**.
4. Run `./move-mcp --pair` on the Mac and paste the code at the hidden prompt. Keep the code out of chat. Leave the sharing screen open while you work.

**Allow Journal Changes** lets a trusted client add, edit and permanently delete completed workouts and routines. It can also change your schedule, weekly goal, rest timer and display units. Try “Save a routine called Lower with three sets of 6–8 squats at 60 kg and schedule it for Tuesday.”

Leaving the screen or putting Move in the background ends sharing. Pair again for each session. A client may send results to its model provider. For offline summaries and routine drafts, see the [companion guide and tool list](docs/companion.md).

## Your data

Move stores the journal locally in SQLite. Before deleting the app or changing phones, use **History → Export History → Save to Files**. The JSON Lines export contains completed workouts. It excludes routines, settings and the active session. [Back up or restore history](docs/imports.md#back-up-and-restore).

- **Apple Health** is optional. Move requests write access to save new strength workouts with start and end times. It does not read your Health data.
- **Apple Intelligence** can interpret free-form logs on supported devices. Structured routine text and table imports work without it.
- **MCP companion** lets an AI client review progress, log workouts, manage routines and schedule training during a temporary sharing session. [Set up the companion](docs/companion.md) to review access and permissions.

## Development

See the [development guide](docs/development.md) for the source layout, tests, signing and release checks. If you find a bug, [open an issue](https://github.com/manavo-o/move/issues/new) with your Move build, iOS version and steps to reproduce it. Remove private workout details and pairing codes before sharing screenshots or logs.
