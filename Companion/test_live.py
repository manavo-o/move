import asyncio
import base64
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

import live

ROOT = Path(__file__).resolve().parents[1]


def check_replay(code):
    host, port, key = live.parse_code(code)
    with socket.create_connection((host, port), timeout=5) as peer:
        challenge = live.receive(peer, 32)
        nonce = os.urandom(12)
        body = nonce + AESGCM(key).encrypt(nonce, b'{"method":"list_routines"}', b"Move1 request" + challenge)
        frame = len(body).to_bytes(4) + body
        peer.sendall(frame)
        assert live.receive(peer, 4)
    with socket.create_connection((host, port), timeout=5) as peer:
        assert live.receive(peer, 32) != challenge
        peer.sendall(frame)
        assert peer.recv(1) == b""


async def test(home):
    binary = home / "fixture"
    sources = ["Database", "Store", "Catalog", "ExerciseIndex", "CompanionAPI", "CompanionSession"]
    subprocess.run(["swiftc", *(ROOT / f"Move/{name}.swift" for name in sources),
                    ROOT / "Companion/Tests/main.swift", "-o", binary], check=True)
    process = await asyncio.create_subprocess_exec(binary, home / "journal", stdout=asyncio.subprocess.PIPE)
    try:
        code = (await asyncio.wait_for(process.stdout.readline(), 10)).decode().strip()
        check_replay(code)
        config = home / ".move/session"
        with patch.object(live, "PAIRING", config), patch("getpass.getpass", return_value=code):
            live.pair()
        assert config.stat().st_mode & 0o777 == 0o600
        bad_code = code.rsplit(":", 1)[0] + ":" + base64.b64encode(os.urandom(32)).decode()
        with patch.object(live, "PAIRING", config), patch("getpass.getpass", return_value=bad_code):
            try:
                live.pair()
            except ValueError:
                pass
            else:
                raise AssertionError("Accepted an invalid key")
        assert config.read_text() == code
        params = StdioServerParameters(command=sys.executable, env={"HOME": str(home)},
                                       args=[str(ROOT / "Companion/server.py"), "--live"])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            assert len((await client.list_tools()).tools) == 7
            catalog = await client.call_tool("search_catalog", {"query": "rdl"})
            assert catalog.structuredContent["exercises"][0] == "Romanian Deadlift"
            totals = await client.call_tool("training_totals", {})
            assert totals.structuredContent == {"exercises": 1, "sets": 1}
            found = await client.call_tool("search_exercises", {"query": "squ"})
            assert found.structuredContent["exercises"][0]["exercise"] == "Squat"
            assert (await client.call_tool("search_exercises", {"offset": -1})).isError
            result = await client.call_tool("list_workouts", {"query": "Squat"})
            assert result.structuredContent, result
            row, = result.structuredContent["workouts"]
            assert row["sets"] == 1
            page = await client.call_tool("list_workouts", {"after": row["id"]})
            assert page.structuredContent["workouts"] == []
            lift = {"name": "rdl", "kg": 62.5, "reps": 8, "maxReps": 12, "sets": 3}
            args = {"name": "Test", "exercises": [lift]}
            result = await client.call_tool("create_routine", args)
            assert not result.isError, result
            assert (await client.call_tool("create_routine", args)).isError
            routines = await client.call_tool("list_routines", {})
            assert routines.structuredContent["routines"][-1] == result.structuredContent
            details = await client.call_tool("get_workout", {"id": result.structuredContent["id"]})
            assert details.structuredContent["exercises"][0]["name"] == "Romanian Deadlift"
            sets = details.structuredContent["exercises"][0]["sets"]
            assert len(sets) == 3 and all(s["weight"] == 62.5 for s in sets)
            assert all(s["target"] == {"lower": 8, "upper": 12} for s in sets)
            lift["maxReps"] = 7
            assert (await client.call_tool("create_routine", {"name": "Bad", "exercises": [lift]})).isError
            config.unlink()
            assert (await client.call_tool("list_routines", {})).isError
    finally:
        if process.returncode is None:
            process.terminate()
        await process.wait()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        asyncio.run(test(Path(temp)))
