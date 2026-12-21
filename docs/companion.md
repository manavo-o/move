# Connect an MCP client

[Back to Move](../README.md)

The optional Python companion runs over standard input and output. Choose a live connection for individual workouts and routines, or use an exported summary for aggregate queries. A client may share results with its model provider. Use a client you trust.

## Set up on a Mac

Run these commands from the repository root.

```sh
python3.13 -m venv .venv
.venv/bin/python -m pip install -r Companion/requirements.txt
```

## Pair with an iPhone

1. Connect both devices to the same Wi-Fi network. Move needs an IPv4 address.
2. Open **Today → Settings → MCP Companion**. Leave **Allow Creating Routines** off for read-only access. Tap **Start Sharing** and keep this screen open.
3. Run `.venv/bin/python Companion/server.py --pair` in Terminal and enter the pairing code at the prompt. Anyone who can reach the phone and has the code can access the data you allowed. Keep the code out of chat and configuration files.
4. In your MCP client, configure a stdio server. Replace both paths below with absolute paths to your checkout.

```json
{
  "mcpServers": {
    "move": {
      "command": "/path/to/move/.venv/bin/python",
      "args": ["/path/to/move/Companion/server.py", "--live"]
    }
  }
}
```

Try asking which exercises you did in your last workout. The live server can list workouts and routines, retrieve a workout, search the catalog and summarize training. With creation enabled, `create_routine` saves directly to the phone. Check Today before retrying a write after a connection failure.

Tap **Stop Sharing**, leave the screen or background Move to end the session. Pair again when you start another session.

## Use an exported summary

In Move’s Settings, choose **Export Exercise Summary** and transfer the JSON file to your computer. Replace `--live` in the configuration with the file’s absolute path. Restart the server after replacing the file.

The offline server exposes `search_exercises` and `training_totals`. To let it write routine drafts, append `--drafts` and an existing directory path to the arguments. Open a generated file with **Today → Import → Choose Routine File** and review it before saving.

## Verify the companion

```sh
.venv/bin/python Companion/test_server.py
.venv/bin/python Companion/test_live.py
```

The live test uses a local Swift test server and requires Xcode.
