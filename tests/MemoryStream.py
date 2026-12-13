"""Serve one test file to the panel probe over loopback, with HTTP byte ranges."""
import http.server
import os
import pathlib
import re
import subprocess
import sys
import threading

source = pathlib.Path(sys.argv[2]).resolve()
length = source.stat().st_size


class Clip(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != "/clip.mp4":
            return self.send_error(404)
        part = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        begin = int(part[1]) if part else 0
        end = min(int(part[2]) + 1, length) if part and part[2] else length
        if begin >= end:
            return self.send_error(416)
        self.send_response(206 if part else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        if part:
            self.send_header("Content-Range", f"bytes {begin}-{end-1}/{length}")
        self.send_header("Content-Length", str(end - begin))
        self.end_headers()
        try:
            with source.open("rb") as handle:
                self.connection.sendfile(handle, begin, end - begin)
        except (BrokenPipeError, ConnectionResetError):
            pass  # mpv closes the current range when seeking or stopping.


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Clip) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    os.environ["PILI_MEMORY_STREAM"] = f"http://127.0.0.1:{server.server_port}/clip.mp4"
    try:
        sys.exit(subprocess.call([sys.argv[1], "--memory", str(source), *sys.argv[3:]]))
    finally:
        server.shutdown()
