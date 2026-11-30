#!/usr/bin/env python3
"""Print the RFB security types a noVNC endpoint offers, space-separated.

Usage: rfb_security_types.py HOST PORT [PATH]

Opens the websocket noVNC uses (websockify, default path /websockify), reads
the VNC server's protocol version, answers it, and prints the security types
offered (1 = None, 2 = VNC password). Standard library only. Exits 1 when the
endpoint refuses the websocket upgrade or does not speak RFB, 3 when it timed
out or broke off after the upgrade (no answer either way). Reads the handshake
only: it never authenticates and never opens a desktop session.
"""
import base64
import os
import socket
import struct
import sys

TIMEOUT = 5
MAX_FRAME = 65536


def recv_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError("connection closed")
        data += chunk
    return data


class WebSocket:
    """Just enough RFC 6455 to exchange a few binary frames."""

    def __init__(self, host, port, path):
        self.sock = socket.create_connection((host, port), timeout=TIMEOUT)
        key = base64.b64encode(os.urandom(16)).decode()
        request = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n"
            "Sec-WebSocket-Protocol: binary\r\n"
            "\r\n"
        )
        self.sock.sendall(request.encode())
        head = b""
        while b"\r\n\r\n" not in head:
            head += recv_exact(self.sock, 1)
            if len(head) > 8192:
                raise ValueError("response header too long")
        status = head.split(b"\r\n", 1)[0]
        if b" 101 " not in status + b" ":
            raise ValueError(f"no websocket upgrade: {status!r}")
        self.buffer = b""

    def _frame(self):
        b1, b2 = recv_exact(self.sock, 2)
        length = b2 & 0x7F
        if length == 126:
            length = struct.unpack(">H", recv_exact(self.sock, 2))[0]
        elif length == 127:
            length = struct.unpack(">Q", recv_exact(self.sock, 8))[0]
        if length > MAX_FRAME:
            raise ValueError("frame too long")  # the handshake needs a few bytes
        mask = recv_exact(self.sock, 4) if b2 & 0x80 else None
        payload = recv_exact(self.sock, length)
        if mask:
            payload = bytes(c ^ mask[i % 4] for i, c in enumerate(payload))
        opcode = b1 & 0x0F
        if opcode == 0x8:
            raise EOFError("websocket closed")
        if opcode == 0x1:  # text frame: old websockify base64 mode
            payload = base64.b64decode(payload)
        return payload if opcode in (0x0, 0x1, 0x2) else b""

    def read(self, n):
        while len(self.buffer) < n:
            self.buffer += self._frame()
            if len(self.buffer) > MAX_FRAME:
                raise ValueError("too much data")
        data, self.buffer = self.buffer[:n], self.buffer[n:]
        return data

    def send(self, payload):
        mask = os.urandom(4)
        masked = bytes(c ^ mask[i % 4] for i, c in enumerate(payload))
        header = bytes([0x82, 0x80 | len(payload)])  # short frames only
        self.sock.sendall(header + mask + masked)


def main():
    if len(sys.argv) < 3:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    host, port = sys.argv[1], int(sys.argv[2])
    path = sys.argv[3] if len(sys.argv) > 3 else "/websockify"
    try:
        ws = WebSocket(host, port, path)
    except socket.timeout:
        return 3
    except (OSError, ValueError, EOFError):
        return 1
    # Upgraded: from here a timeout or a broken exchange says nothing about
    # whether the desktop asks for a password.
    try:
        version = ws.read(12)
        if not version.startswith(b"RFB "):
            return 1
        minor = int(version[8:11])
        if minor < 7:
            # RFB 3.3: the server picks the type and sends it as a u32.
            ws.send(b"RFB 003.003\n")
            types = [struct.unpack(">I", ws.read(4))[0]]
        else:
            ws.send(b"RFB 003.007\n" if minor == 7 else b"RFB 003.008\n")
            count = ws.read(1)[0]
            if count == 0:
                return 1
            types = list(ws.read(count))
        print(" ".join(str(t) for t in types))
        return 0
    except (OSError, ValueError, EOFError):
        return 3


if __name__ == "__main__":
    sys.exit(main())
