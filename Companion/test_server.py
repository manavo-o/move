import asyncio
import base64
import json
import os
import socket
import sys
import tempfile
import threading
import time
from pathlib import Path

import anyio
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

import live
import server


async def test_snapshot_and_catalog():
    entries = [
        ("Alpha Row", ("alpha row", "ar")),
        ("Bench Press", ("bench press", "bp", "flat bench")),
        ("Romanian Deadlift", ("romanian deadlift", "rdl")),
    ]
    assert server.search_catalog_entries(entries, "rdl", 0) == ["Romanian Deadlift"]
    assert server.search_catalog_entries(entries, "flat", 0) == ["Bench Press"]
    assert server.search_catalog_entries(entries, "row alpha", 0) == ["Alpha Row"]
    assert server.search_catalog_entries(entries, "", 1) == ["Bench Press", "Romanian Deadlift"]

    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "summary.json"
        rows = [
            {"exercise": f"Lift {i:02d}", "sets": 4, "sessions": 2, "bestKg": 80, "bestReps": 12}
            for i in range(60)
        ]
        rows.append({"exercise": "Squat", "sets": 4, "sessions": 2, "bestKg": 80, "bestReps": 12})
        path.write_text(json.dumps(rows))
        params = StdioServerParameters(command=sys.executable, args=[str(Path(__file__).with_name("server.py")), str(path)])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            assert len((await client.list_tools()).tools) == 2
            result = await client.call_tool("search_exercises", {"query": "squ"})
            assert not result.isError and "Squat" in result.content[0].text
            page0 = await client.call_tool("search_exercises", {"query": "", "offset": 0})
            page1 = await client.call_tool("search_exercises", {"query": "", "offset": 25})
            page2 = await client.call_tool("search_exercises", {"query": "", "offset": 50})
            assert len(page0.structuredContent["result"]) == 25
            assert len(page1.structuredContent["result"]) == 25
            assert len(page2.structuredContent["result"]) == 11
            assert (await client.call_tool("search_exercises", {"offset": -1})).isError
            totals = await client.call_tool("training_totals", {})
            assert totals.structuredContent == {"exercises": 61, "sets": 244}
        params.args.extend(["--drafts", temp])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            lift = {"name": "Squat", "sets": 3, "reps": 8, "kg": 62.5}
            result = await client.call_tool("propose_routine", {"exercises": [lift]})
            assert not result.isError, result
            drafts = list(Path(temp).glob("*.txt"))
            assert len(drafts) == 1 and drafts[0].read_text() == "Squat 3x8 @ 62.500 kg\n"
            result = await client.call_tool("propose_routine", {"exercises": [dict(lift, maxReps=12)]})
            assert not result.isError, result
            drafts = list(Path(temp).glob("*.txt"))
            assert any(file.read_text() == "Squat 3x8-12 @ 62.500 kg\n" for file in drafts)
            for bad in [[], [dict(lift, maxReps=7)], [dict(lift, name="A\nB")], [dict(lift, kg=-1)], [lift] * 81]:
                assert (await client.call_tool("propose_routine", {"exercises": bad})).isError
            assert list(Path(temp).glob("*.txt")) == drafts


async def test_live_nonblocking_and_catalog_cache():
    key = os.urandom(32)
    cipher = AESGCM(key)
    counts = {"accepts": 0, "catalog": 0}
    stop_event = threading.Event()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(16)
    srv.settimeout(0.1)
    port = srv.getsockname()[1]
    catalog = [{"name": f"Exercise {i:03d}", "terms": [f"exercise {i:03d}"]} for i in range(60)]

    def handle(conn):
        with conn:
            conn.settimeout(3.0)
            challenge = os.urandom(32)
            try:
                conn.sendall(b"\x00" + challenge)
                seq = 0
                while True:
                    hdr = live.receive(conn, 4)
                    size = int.from_bytes(hdr, "big")
                    body = live.receive(conn, size)
                    ct = body[12:]
                    req = json.loads(cipher.decrypt(body[:12], ct, b"Move1 request" + challenge + seq.to_bytes(8, "big")))
                    method = req.get("method")
                    if method == "get_catalog":
                        counts["catalog"] += 1
                        payload = {"entries": catalog}
                    elif method == "training_totals":
                        time.sleep(0.5)
                        payload = {"exercises": 1, "sets": 2}
                    else:
                        payload = {"error": "unknown"}
                    raw = json.dumps(payload).encode()
                    rnonce = os.urandom(12)
                    raad = b"Move1 response" + challenge + seq.to_bytes(8, "big") + ct[-16:]
                    rbody = rnonce + cipher.encrypt(rnonce, raw, raad)
                    conn.sendall(len(rbody).to_bytes(4, "big") + rbody)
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
            counts["accepts"] += 1
            threading.Thread(target=handle, args=(conn,), daemon=True).start()

    thread = threading.Thread(target=loop, daemon=True)
    thread.start()
    code = f"127.0.0.1:{port}:{base64.b64encode(key).decode()}"
    try:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            cfg = home / ".move" / "session"
            cfg.parent.mkdir()
            cfg.write_text(code)
            params = StdioServerParameters(
                command=sys.executable,
                env={"HOME": str(home)},
                args=[str(Path(__file__).with_name("server.py")), "--live"],
            )
            async with stdio_client(params) as streams, ClientSession(*streams) as client:
                await client.initialize()
                for offset in (0, 25, 50):
                    res = await client.call_tool("search_catalog", {"query": "", "offset": offset})
                    assert not res.isError
                res = await client.call_tool("search_catalog", {"query": "059"})
                assert res.structuredContent["exercises"] == ["Exercise 059"]
                assert counts["catalog"] == 1
                assert counts["accepts"] == 1

                ping_ms = None

                async def slow():
                    r = await client.call_tool("training_totals", {})
                    assert not r.isError

                async def ping():
                    nonlocal ping_ms
                    await anyio.sleep(0.05)
                    t0 = time.monotonic()
                    await client.send_ping()
                    ping_ms = (time.monotonic() - t0) * 1000

                async with anyio.create_task_group() as tg:
                    tg.start_soon(slow)
                    tg.start_soon(ping)
                assert ping_ms is not None and ping_ms < 200
                assert counts["accepts"] == 1

                cfg.unlink()
                assert (await client.call_tool("search_catalog", {"query": "001"})).isError
    finally:
        stop_event.set()
        srv.close()
        thread.join(timeout=1.0)


async def test():
    await test_snapshot_and_catalog()
    await test_live_nonblocking_and_catalog_cache()


if __name__ == "__main__":
    asyncio.run(test())
