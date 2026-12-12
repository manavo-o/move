"""One encrypted request per TCP connection to a foreground Move session."""
import base64
import getpass
import ipaddress
import json
import os
from pathlib import Path
import socket
import tempfile

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

PAIRING = Path.home() / ".move" / "session"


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


def pair() -> None:
    code = getpass.getpass("Paste the code from Move (hidden): ").strip()
    # Check the new session before replacing an existing pairing.
    exchange(code, {"method": "list_routines"})
    PAIRING.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=PAIRING.parent) as folder:
        pending = Path(folder) / "session"
        pending.touch(mode=0o600)
        pending.write_text(code)
        os.replace(pending, PAIRING)
    print("Connected to Move. Keep the MCP Companion screen open.")


def receive(peer: socket.socket, size: int) -> bytes:
    data = bytearray()
    while len(data) < size:
        chunk = peer.recv(size - len(data))
        if not chunk:
            raise ConnectionError("Disconnected")
        data.extend(chunk)
    return bytes(data)


def exchange(code: str, request: dict) -> dict:
    host, port, key = parse_code(code)
    cipher = AESGCM(key)
    payload = json.dumps(request, ensure_ascii=False, allow_nan=False).encode()
    if len(payload) + 28 > 65536:
        raise ValueError("Request exceeds 64 KiB")
    try:
        with socket.create_connection((host, port), timeout=8) as peer:
            challenge = receive(peer, 32)
            nonce = os.urandom(12)
            body = nonce + cipher.encrypt(nonce, payload, b"Move1 request" + challenge)
            peer.sendall(len(body).to_bytes(4) + body)
            size = int.from_bytes(receive(peer, 4))
            if not 28 <= size <= 2_000_028:
                raise ConnectionError("Invalid response length")
            reply = receive(peer, size)
            aad = b"Move1 response" + challenge + body[-16:]
            result = json.loads(cipher.decrypt(reply[:12], reply[12:], aad))
    except (OSError, InvalidTag) as exc:
        raise ValueError("Cannot verify Move. Check Wi-Fi and pair again. Check routines before retrying a write.") from exc
    if "error" in result:
        raise ValueError(result["error"])
    return result


def call(method: str, **params) -> dict:
    try:
        code = PAIRING.read_text()
    except OSError as exc:
        raise ValueError("Start sharing in Move and run server.py --pair first.") from exc
    return exchange(code, {"method": method, **params})
