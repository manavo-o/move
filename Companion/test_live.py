import asyncio
import base64
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

import live

ROOT = Path(__file__).resolve().parents[1]


def check_replay(code):
    host, port, key = live.parse_code(code)
    cipher = AESGCM(key)
    with socket.create_connection((host, port), timeout=5) as peer:
        assert live.receive(peer, 1) == b"\x00"
        challenge = live.receive(peer, 32)
        nonce = os.urandom(12)
        ct = cipher.encrypt(nonce, b'{"method":"list_routines"}', b"Move1 request" + challenge + (0).to_bytes(8, "big"))
        body = nonce + ct
        frame = len(body).to_bytes(4, "big") + body
        peer.sendall(frame)
        size = int.from_bytes(live.receive(peer, 4), "big")
        reply = live.receive(peer, size)
        aad = b"Move1 response" + challenge + (0).to_bytes(8, "big") + ct[-16:]
        assert "routines" in json.loads(cipher.decrypt(reply[:12], reply[12:], aad))
        peer.sendall(frame)
        assert peer.recv(1) == b""
    with socket.create_connection((host, port), timeout=5) as peer:
        assert live.receive(peer, 1) == b"\x00"
        assert live.receive(peer, 32) != challenge
        peer.sendall(frame)
        assert peer.recv(1) == b""


def check_busy_and_recovery(code):
    host, port, _ = live.parse_code(code)
    held = []
    try:
        for _ in range(8):
            conn = socket.create_connection((host, port), timeout=5)
            assert live.receive(conn, 1) == b"\x00"
            assert len(live.receive(conn, 32)) == 32
            held.append(conn)
        with socket.create_connection((host, port), timeout=5) as overflow:
            assert overflow.recv(1) == b"\x01"
            assert overflow.recv(1) == b""
    finally:
        for conn in held:
            conn.close()
    time.sleep(0.05)
    assert "routines" in live.exchange(code, {"method": "list_routines"})


def test_keepalive_retry_deadline():
    key = os.urandom(32)
    cipher = AESGCM(key)
    state = {"accepts": 0, "requests": 0, "mode": "normal", "busy_left": 0, "drop_after_recv": False}
    stop_event = threading.Event()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(32)
    srv.settimeout(0.1)
    port = srv.getsockname()[1]

    def handle(conn):
        with conn:
            conn.settimeout(3.0)
            if state["busy_left"] > 0:
                state["busy_left"] -= 1
                conn.sendall(b"\x01")
                return
            challenge = os.urandom(32)
            try:
                conn.sendall(b"\x00" + challenge)
                seq = 0
                while True:
                    hdr = live.receive(conn, 4)
                    size = int.from_bytes(hdr, "big")
                    body = live.receive(conn, size)
                    ct = body[12:]
                    aad = b"Move1 request" + challenge + seq.to_bytes(8, "big")
                    req = json.loads(cipher.decrypt(body[:12], ct, aad))
                    state["requests"] += 1
                    if state["mode"] == "drop_on_reused" and seq > 0:
                        return
                    if state["mode"] == "drop_after_write" and req.get("method") == "create_routine":
                        return
                    raw = json.dumps({"ok": req.get("method")}).encode()
                    rnonce = os.urandom(12)
                    raad = b"Move1 response" + challenge + seq.to_bytes(8, "big") + ct[-16:]
                    rbody = rnonce + cipher.encrypt(rnonce, raw, raad)
                    frame = len(rbody).to_bytes(4, "big") + rbody
                    if state["mode"] == "trickle":
                        conn.sendall(frame[:4])
                        for i in range(4, min(len(frame), 12)):
                            time.sleep(0.18)
                            conn.sendall(frame[i : i + 1])
                        conn.sendall(frame[12:])
                        return
                    conn.sendall(frame)
                    seq += 1
            except OSError:
                return

    def loop():
        while not stop_event.is_set():
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            state["accepts"] += 1
            threading.Thread(target=handle, args=(conn,), daemon=True).start()

    thread = threading.Thread(target=loop, daemon=True)
    thread.start()
    code = f"127.0.0.1:{port}:{base64.b64encode(key).decode()}"
    try:
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "session"
            config.write_text(code)
            live.close_pool()
            with patch.object(live, "PAIRING", config):
                for _ in range(10):
                    assert live.call("training_totals") == {"ok": "training_totals"}
                assert state["accepts"] == 1 and state["requests"] == 10

                state["mode"] = "drop_on_reused"
                assert live.call("training_totals") == {"ok": "training_totals"}
                assert state["accepts"] == 2

                state["mode"] = "normal"
                assert live.call("training_totals") == {"ok": "training_totals"}
                before_write_reqs = state["requests"]
                state["mode"] = "drop_after_write"
                try:
                    live.call("create_routine", name="NoRetry", exercises=[])
                except ValueError:
                    pass
                else:
                    raise AssertionError("Expected write failure without retry")
                assert state["requests"] == before_write_reqs + 1

                state["mode"] = "normal"
                state["busy_left"] = 1
                live.close_pool()
                assert live.call("training_totals") == {"ok": "training_totals"}

                state["mode"] = "trickle"
                live.close_pool()
                with patch.object(live, "TOTAL_TIMEOUT", 0.35), patch.object(live, "CONNECT_TIMEOUT", 0.35):
                    t0 = time.monotonic()
                    try:
                        live.call("training_totals")
                    except ValueError:
                        pass
                    else:
                        raise AssertionError("Expected wall-clock timeout")
                    assert time.monotonic() - t0 < 0.75
            live.close_pool()
    finally:
        stop_event.set()
        srv.close()
        thread.join(timeout=1.0)


def test_concurrent_pool_and_stale_eviction():
    key = os.urandom(32)
    cipher = AESGCM(key)
    lock = threading.Lock()
    state = {"accepts": 0, "closed": 0}
    stop_event = threading.Event()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(32)
    srv.settimeout(0.1)
    port = srv.getsockname()[1]

    def handle(conn):
        try:
            with conn:
                conn.settimeout(3.0)
                challenge = os.urandom(32)
                conn.sendall(b"\x00" + challenge)
                seq = 0
                while True:
                    hdr = live.receive(conn, 4)
                    size = int.from_bytes(hdr, "big")
                    body = live.receive(conn, size)
                    ct = body[12:]
                    aad = b"Move1 request" + challenge + seq.to_bytes(8, "big")
                    req = json.loads(cipher.decrypt(body[:12], ct, aad))
                    time.sleep(0.05)
                    raw = json.dumps({"ok": req.get("method")}).encode()
                    rnonce = os.urandom(12)
                    raad = b"Move1 response" + challenge + seq.to_bytes(8, "big") + ct[-16:]
                    rbody = rnonce + cipher.encrypt(rnonce, raw, raad)
                    conn.sendall(len(rbody).to_bytes(4, "big") + rbody)
                    seq += 1
        except OSError:
            pass
        finally:
            with lock:
                state["closed"] += 1

    def loop():
        while not stop_event.is_set():
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            with lock:
                state["accepts"] += 1
            threading.Thread(target=handle, args=(conn,), daemon=True).start()

    thread = threading.Thread(target=loop, daemon=True)
    thread.start()
    code = f"127.0.0.1:{port}:{base64.b64encode(key).decode()}"
    try:
        with tempfile.TemporaryDirectory() as tmp:
            config1 = Path(tmp) / "session1"
            config2 = Path(tmp) / "session2"
            config1.write_text(code)
            config2.write_text(code)
            live.close_pool()

            def run_burst():
                barrier = threading.Barrier(live.MAX_CONCURRENCY)
                errors = []

                def worker():
                    try:
                        barrier.wait()
                        assert live.call("training_totals") == {"ok": "training_totals"}
                    except BaseException as exc:
                        errors.append(exc)

                workers = [threading.Thread(target=worker) for _ in range(live.MAX_CONCURRENCY)]
                for worker_thread in workers:
                    worker_thread.start()
                for worker_thread in workers:
                    worker_thread.join()
                assert not errors, errors

            with patch.object(live, "PAIRING", config1):
                run_burst()
                accepts_after_first = state["accepts"]
                assert 1 <= accepts_after_first <= live.MAX_CONCURRENCY
                assert len(live._pool) == accepts_after_first
                run_burst()
                assert state["accepts"] == accepts_after_first

            with patch.object(live, "PAIRING", config2):
                assert live.call("training_totals") == {"ok": "training_totals"}
                deadline = time.monotonic() + 1.0
                while state["closed"] < accepts_after_first and time.monotonic() < deadline:
                    time.sleep(0.01)
                assert state["closed"] == accepts_after_first
                assert state["accepts"] == accepts_after_first + 1
                assert len(live._pool) == 1
            live.close_pool()
    finally:
        stop_event.set()
        srv.close()
        thread.join(timeout=1.0)


async def test(home):
    test_keepalive_retry_deadline()
    test_concurrent_pool_and_stale_eviction()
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
