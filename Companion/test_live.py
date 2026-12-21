import asyncio
import base64
import json
import os
import select
from pathlib import Path
import socket
import subprocess
import tempfile
import time

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


ROOT = Path(__file__).resolve().parents[1]
SERVER = ROOT / "Companion/target/release/move-mcp"


def receive(peer, size):
    data = bytearray()
    while len(data) < size:
        chunk = peer.recv(size - len(data))
        if not chunk:
            raise ConnectionError()
        data.extend(chunk)
    return bytes(data)


def parse_code(code):
    host, port, secret = code.split(":")
    return host, int(port), base64.b64decode(secret)


def check_replay(code):
    host, port, key = parse_code(code)
    cipher = AESGCM(key)
    with socket.create_connection((host, port), timeout=5) as peer:
        assert receive(peer, 1) == b"\x00"
        challenge = receive(peer, 32)
        nonce = os.urandom(12)
        ct = cipher.encrypt(nonce, b'{"method":"list_routines"}', b"Move1 request" + challenge + (0).to_bytes(8, "big"))
        body = nonce + ct
        frame = len(body).to_bytes(4, "big") + body
        peer.sendall(frame)
        size = int.from_bytes(receive(peer, 4), "big")
        reply = receive(peer, size)
        aad = b"Move1 response" + challenge + (0).to_bytes(8, "big") + ct[-16:]
        assert "routines" in json.loads(cipher.decrypt(reply[:12], reply[12:], aad))
        peer.sendall(frame)
        assert peer.recv(1) == b""
    with socket.create_connection((host, port), timeout=5) as peer:
        assert receive(peer, 1) == b"\x00"
        assert receive(peer, 32) != challenge
        peer.sendall(frame)
        assert peer.recv(1) == b""


def check_busy_and_recovery(code):
    host, port, _ = parse_code(code)
    held = []
    try:
        for _ in range(8):
            conn = socket.create_connection((host, port), timeout=5)
            assert receive(conn, 1) == b"\x00"
            assert len(receive(conn, 32)) == 32
            held.append(conn)
        with socket.create_connection((host, port), timeout=5) as overflow:
            assert overflow.recv(1) == b"\x01"
            assert overflow.recv(1) == b""
    finally:
        for conn in held:
            conn.close()
    time.sleep(0.05)


def pair(home, code):
    with subprocess.Popen(
        ["script", "-q", "/dev/null", SERVER, "--pair"],
        env=dict(os.environ, HOME=str(home)), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
    ) as process:
        try:
            assert select.select([process.stdout], [], [], 5)[0]
            assert b"hidden" in os.read(process.stdout.fileno(), 1024)
            output, _ = process.communicate(code.encode() + b"\n", timeout=12)
            assert code.encode() not in output
            return process.returncode == 0
        finally:
            if process.poll() is None:
                process.kill()


async def test(home):
    binary = home / "fixture"
    sources = ["Database", "Store", "Catalog", "ExerciseIndex", "CompanionAPI", "CompanionSession"]
    subprocess.run(["swiftc", *(ROOT / f"Move/{name}.swift" for name in sources),
                    ROOT / "Companion/Tests/main.swift", "-o", binary], check=True)
    process = await asyncio.create_subprocess_exec(binary, home / "journal", stdout=asyncio.subprocess.PIPE)
    try:
        code = (await asyncio.wait_for(process.stdout.readline(), 10)).decode().strip()
        check_replay(code)
        check_busy_and_recovery(code)
        config = home / ".move/session"
        assert pair(home, code)
        assert config.stat().st_mode & 0o777 == 0o600
        wrong = code.rsplit(":", 1)[0] + ":" + base64.b64encode(os.urandom(32)).decode()
        assert not pair(home, wrong)
        assert config.read_text() == code
        params = StdioServerParameters(command=str(SERVER),
                                       env={"HOME": str(home)}, args=["--live"])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            assert len((await client.list_tools()).tools) == 16
            catalog = await client.call_tool("search_catalog", {"query": "rdl"})
            assert catalog.structuredContent["exercises"][0] == "Romanian Deadlift"
            page0 = await client.call_tool("search_catalog", {"query": "", "offset": 0})
            page1 = await client.call_tool("search_catalog", {"query": "", "offset": 25})
            assert len(page0.structuredContent["exercises"]) == 25
            assert page0.structuredContent["exercises"] != page1.structuredContent["exercises"]
            assert (await client.call_tool("search_catalog", {"offset": -1})).isError
            totals = await client.call_tool("training_totals", {})
            assert totals.structuredContent == {"exercises": 1, "sets": 1}
            found = await client.call_tool("search_exercises", {"query": "squ"})
            assert found.structuredContent["exercises"][0]["exercise"] == "Squat"
            paged_ex = await client.call_tool("search_exercises", {"after": "Squat"})
            assert paged_ex.structuredContent["exercises"] == []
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
            routine_id = details.structuredContent["id"]
            async def call(method, **args):
                response = await client.call_tool(method, args)
                assert not response.isError, response
                return response.structuredContent

            await call("update_routine", id=routine_id, name="Renamed")
            assert (await call("get_workout", id=routine_id))["name"] == "Renamed"
            await call("update_plan", schedule={"2": routine_id}, goal=5, unit="kg", rest=45)
            plan = await call("get_plan")
            assert plan["schedule"] == {"2": routine_id} and plan["goal"] == 5 and plan["rest"] == 45
            await call("delete_routine", id=routine_id)
            assert (await call("get_plan"))["schedule"] == {}
            assert (await client.call_tool("delete_routine", {"id": routine_id})).isError
            exercises = [{"name": "Squat", "entries": [{"kg": 20, "reps": 10}, {"kg": 60, "reps": 8, "sets": 2}]}]
            workout = await call("create_workout", name="Legs", started="2025-01-01T10:00:00-06:00",
                                 ended="2025-01-01T11:00:00-06:00", exercises=exercises)
            wid = workout["id"]
            assert (await call("latest_workout", query="Legs"))["id"] == wid
            progress = await call("exercise_progress", name="Squat", metric="kg")
            assert progress["points"][0]["value"] == 60
            responses = await asyncio.gather(*(call("training_totals") for _ in range(12)))
            assert all(r["sets"] == 4 for r in responses)
            assert (await call("training_totals"))["sets"] == 4
            assert (await client.call_tool("update_workout", {"id": wid, "ended": "2024-01-01T00:00:00Z"})).isError
            saved = await call("get_workout", id=wid)
            assert [s["weight"] for s in saved["exercises"][0]["sets"]] == [20, 60, 60]
            await call("update_workout", id=wid, name="Push", exercises=[{"name": "Bench", "kg": 10, "reps": 8}])
            assert (await call("training_totals"))["sets"] == 2
            assert (await call("list_workouts", query="Push"))["workouts"][0]["id"] == wid
            await call("delete_workout", id=wid)
            assert (await call("training_totals")) == {"sets": 1, "exercises": 1}
            assert (await client.call_tool("get_workout", {"id": wid})).isError
            assert (await client.call_tool("list_routines", {"method": "delete_workout"})).isError
            config.unlink()
            assert (await client.call_tool("list_routines", {})).isError
            assert (await client.call_tool("search_catalog", {"query": "rdl"})).isError
    finally:
        if process.returncode is None:
            process.terminate()
        await process.wait()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        asyncio.run(test(Path(temp)))
