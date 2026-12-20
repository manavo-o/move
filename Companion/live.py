import atexit
import base64
import getpass
import ipaddress
import json
import os
from pathlib import Path
import random
import socket
import tempfile
import threading
import time

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

PAIRING = Path.home() / ".move" / "session"
CONNECT_TIMEOUT = 3.0
TOTAL_TIMEOUT = 8.0
MAX_CONCURRENCY = 4
MAX_REQUEST_FRAME = 65536
MAX_RESPONSE_FRAME = 2_000_028
MAX_REQUESTS_PER_CONN = 1_000_000
READY_BYTE = 0x00
BUSY_BYTE = 0x01
WRITE_METHODS = frozenset({"create_routine"})
BUSY_RETRIES = 2
MISSING_PAIRING_ERROR = "Start sharing in Move and run server.py --pair first."
UNREACHABLE_ERROR = "Cannot verify Move. Check Wi-Fi and pair again. Check routines before retrying a write."
BUSY_ERROR = "Move is busy handling other requests. Try again."


class CompanionBusyError(OSError):
    pass


class _Connection:
    __slots__ = ("sock", "challenge", "seq", "version", "host", "port", "key")

    def __init__(self, sock: socket.socket, challenge: bytes, version: tuple[str, int, int, int] | None, host: str, port: int, key: bytes):
        self.sock = sock
        self.challenge = challenge
        self.seq = 0
        self.version = version
        self.host = host
        self.port = port
        self.key = key

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass


_cache_lock = threading.Lock()
_cached_version: tuple[str, int, int, int] | None = None
_cached_config: tuple[str, int, bytes, AESGCM] | None = None
_pool_lock = threading.Lock()
_pool: list[_Connection] = []
_pool_version: tuple[str, int, int, int] | None = None
_concurrency = threading.BoundedSemaphore(MAX_CONCURRENCY)


def close_pool() -> None:
    with _pool_lock:
        conns = _pool[:]
        _pool.clear()
    for conn in conns:
        conn.close()


atexit.register(close_pool)


def parse_code(code: str) -> tuple[str, int, bytes]:
    try:
        host, port, secret = code.strip().split(":")
        address = ipaddress.IPv4Address(host)
        key = base64.b64decode(secret, validate=True)
        if len(key) == 32 and 0 < int(port) <= 65535:
            return str(address), int(port), key
    except ValueError:
        pass
    raise ValueError("Invalid Move pairing code.")


def pairing_version() -> tuple[str, int, int, int]:
    try:
        stat = PAIRING.stat()
    except OSError as exc:
        raise ValueError(MISSING_PAIRING_ERROR) from exc
    return (str(PAIRING), stat.st_ino, stat.st_mtime_ns, stat.st_size)


def _load_config() -> tuple[tuple[str, int, int, int], str, int, bytes, AESGCM]:
    global _cached_version, _cached_config, _pool_version
    version = pairing_version()
    stale: list[_Connection] = []
    with _cache_lock:
        if _cached_version == version and _cached_config is not None:
            return (version, *_cached_config)
        try:
            code = PAIRING.read_text()
        except OSError as exc:
            raise ValueError(MISSING_PAIRING_ERROR) from exc
        host, port, key = parse_code(code)
        cipher = AESGCM(key)
        _cached_version = version
        _cached_config = (host, port, key, cipher)
        with _pool_lock:
            _pool_version = version
            kept: list[_Connection] = []
            for conn in _pool:
                if conn.version != version:
                    stale.append(conn)
                else:
                    kept.append(conn)
            _pool[:] = kept
    for conn in stale:
        conn.close()
    return (version, host, port, key, cipher)


def _remaining(deadline: float) -> float:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("Move request timed out")
    return remaining


def receive_into(peer: socket.socket, target: bytearray | memoryview, deadline: float | None = None) -> None:
    view = memoryview(target)
    offset = 0
    total = len(view)
    while offset < total:
        if deadline is not None:
            peer.settimeout(_remaining(deadline))
        chunk = peer.recv_into(view[offset:])
        if chunk == 0:
            raise ConnectionError("Disconnected")
        offset += chunk


def receive(peer: socket.socket, size: int, deadline: float | None = None) -> bytes:
    buf = bytearray(size)
    receive_into(peer, buf, deadline)
    return bytes(buf)


def _open(
    version: tuple[str, int, int, int] | None,
    host: str,
    port: int,
    key: bytes,
    deadline: float,
) -> _Connection:
    peer = socket.create_connection((host, port), timeout=min(CONNECT_TIMEOUT, _remaining(deadline)))
    try:
        peer.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        status = receive(peer, 1, deadline)[0]
        if status == BUSY_BYTE:
            raise CompanionBusyError("Move is busy")
        if status != READY_BYTE:
            raise ConnectionError("Unexpected handshake status")
        challenge = receive(peer, 32, deadline)
        return _Connection(peer, challenge, version, host, port, key)
    except BaseException:
        try:
            peer.close()
        except OSError:
            pass
        raise


def _transact(conn: _Connection, cipher: AESGCM, payload: bytes, deadline: float) -> dict:
    seq_bytes = conn.seq.to_bytes(8, "big")
    nonce = os.urandom(12)
    ciphertext = cipher.encrypt(nonce, payload, b"Move1 request" + conn.challenge + seq_bytes)
    body = nonce + ciphertext
    frame = len(body).to_bytes(4, "big") + body
    conn.sock.settimeout(_remaining(deadline))
    conn.sock.sendall(frame)
    size_buf = bytearray(4)
    receive_into(conn.sock, size_buf, deadline)
    size = int.from_bytes(size_buf, "big")
    if not 28 <= size <= MAX_RESPONSE_FRAME:
        raise ConnectionError("Invalid response length")
    reply = bytearray(size)
    receive_into(conn.sock, reply, deadline)
    aad = b"Move1 response" + conn.challenge + seq_bytes + ciphertext[-16:]
    plaintext = cipher.decrypt(bytes(reply[:12]), memoryview(reply)[12:], aad)
    conn.seq += 1
    return json.loads(plaintext)


def _take_pooled(version: tuple[str, int, int, int], host: str, port: int, key: bytes) -> _Connection | None:
    stale: list[_Connection] = []
    chosen: _Connection | None = None
    with _pool_lock:
        while _pool:
            conn = _pool.pop()
            if (
                conn.version == version
                and conn.host == host
                and conn.port == port
                and conn.key == key
                and conn.seq < MAX_REQUESTS_PER_CONN
            ):
                chosen = conn
                break
            stale.append(conn)
    for conn in stale:
        conn.close()
    return chosen


def _return_pooled(conn: _Connection) -> None:
    if conn.seq >= MAX_REQUESTS_PER_CONN:
        conn.close()
        return
    with _pool_lock:
        if conn.version == _pool_version and len(_pool) < MAX_CONCURRENCY:
            _pool.append(conn)
            return
    conn.close()


def _run_exchange(
    version: tuple[str, int, int, int] | None,
    host: str,
    port: int,
    key: bytes,
    cipher: AESGCM,
    request: dict,
    use_pool: bool,
) -> dict:
    payload = json.dumps(request, ensure_ascii=False, allow_nan=False).encode()
    if len(payload) + 28 > MAX_REQUEST_FRAME:
        raise ValueError("Request exceeds 64 KiB")
    idempotent = request.get("method") not in WRITE_METHODS
    deadline = time.monotonic() + TOTAL_TIMEOUT
    reused_retry_used = False
    busy_attempt = 0
    while True:
        conn = _take_pooled(version, host, port, key) if use_pool and version is not None else None
        reused = conn is not None
        if conn is None:
            try:
                conn = _open(version, host, port, key, deadline)
            except CompanionBusyError as exc:
                if idempotent and busy_attempt < BUSY_RETRIES:
                    budget = deadline - time.monotonic() - 0.05
                    if budget > 0:
                        delay = min(0.05 * (2**busy_attempt) + random.uniform(0.0, 0.04), budget)
                        time.sleep(delay)
                        busy_attempt += 1
                        continue
                raise ValueError(BUSY_ERROR) from exc
            except OSError as exc:
                raise ValueError(UNREACHABLE_ERROR) from exc
        try:
            result = _transact(conn, cipher, payload, deadline)
        except TimeoutError as exc:
            conn.close()
            raise ValueError(UNREACHABLE_ERROR) from exc
        except (OSError, InvalidTag, ValueError) as exc:
            conn.close()
            if reused and idempotent and not reused_retry_used and time.monotonic() < deadline:
                reused_retry_used = True
                continue
            raise ValueError(UNREACHABLE_ERROR) from exc
        if use_pool and version is not None:
            _return_pooled(conn)
        else:
            conn.close()
        if "error" in result:
            raise ValueError(result["error"])
        return result


def pair() -> None:
    global _cached_version, _cached_config, _pool_version
    code = getpass.getpass("Paste the code from Move (hidden): ").strip()
    exchange(code, {"method": "list_routines"})
    PAIRING.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=PAIRING.parent) as folder:
        pending = Path(folder) / "session"
        pending.touch(mode=0o600)
        pending.write_text(code)
        os.replace(pending, PAIRING)
    with _cache_lock:
        _cached_version = None
        _cached_config = None
        with _pool_lock:
            _pool_version = None
            conns = _pool[:]
            _pool.clear()
    for conn in conns:
        conn.close()
    print("Connected to Move. Keep the MCP Companion screen open.")


def exchange(code: str, request: dict) -> dict:
    host, port, key = parse_code(code)
    cipher = AESGCM(key)
    return _run_exchange(None, host, port, key, cipher, request, use_pool=False)


def call(method: str, **params) -> dict:
    version, host, port, key, cipher = _load_config()
    with _concurrency:
        return _run_exchange(version, host, port, key, cipher, {"method": method, **params}, use_pool=True)
