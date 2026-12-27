"""Run the SDK contract against a temporary loopback TLS endpoint."""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import ssl
import struct
import subprocess
import threading


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        assert self.headers["Authorization"] == "Bearer fixture"
        if self.path.endswith("/realtime"):
            assert self.request_version == "HTTP/1.1"
            assert "Content-Length" not in self.headers
            assert self.headers["Transfer-Encoding"] == "chunked"
            assert self.headers["Content-Type"] == "application/octet-stream"
            assert self.headers["X-Voice-Model"] == "termft-1.7b"
            assert "X-Voice-Language" not in self.headers
            prompt = base64.b64decode(self.headers["X-Voice-Prompt"], validate=True).decode()
            if prompt == "cancel":
                Path(".build/started").touch()
                while True:
                    chunk = self.rfile.readline()
                    if not chunk:
                        Path(".build/disconnected").touch()
                        return
                    size = int(chunk, 16)
                    if not size:
                        return
                    self.rfile.read(size + 2)
            if prompt == "finish":
                self.rfile.read(5)
                Path(".build/finishing").touch()
                self.connection.settimeout(2)
                if not self.rfile.read(1):
                    Path(".build/aborted").touch()
                return
            if prompt == "redirect":
                assert self.rfile.read(5) == b"0\r\n\r\n"
                self.send_response(307)
                self.send_header("Location", "/other")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            assert prompt == "词" * 341
            pcm = bytearray()
            while True:
                chunk = self.rfile.readline()
                if not chunk:
                    return
                size = int(chunk, 16)
                if not size:
                    break
                pcm.extend(self.rfile.read(size))
                assert self.rfile.read(2) == b"\r\n"
                if len(pcm) == 640:
                    Path(".build/first").touch()
            assert pcm == struct.pack("<h", 32767) * 320 + struct.pack("<h", -32767)
        else:
            assert self.path == "/v1/audio/transcriptions"
            body = self.rfile.read(int(self.headers["Content-Length"]))
            assert self.headers["Content-Type"].startswith("multipart/form-data; boundary=")
            assert b'name="model"\r\n\r\ntermft-1.7b\r\n' in body
            assert b'name="language"\r\n\r\nen\r\n' in body
            assert b'name="prompt"\r\n\r\nfixture\r\n' in body
            assert b'name="file"' in body and b"RIFF" in body
        result = '{"text":"定稿"}'.encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(result)))
        self.end_headers()
        self.wfile.write(result)


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(".build/server.pem", ".build/server.key")
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    for marker in ("first", "started", "disconnected", "finishing", "aborted"):
        Path(".build/" + marker).unlink(missing_ok=True)
    subprocess.run([".build/contract", str(server.server_port)], check=True, timeout=15)
