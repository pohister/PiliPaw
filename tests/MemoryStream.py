"""Serve one test file to the panel probe over loopback, with HTTP byte ranges."""
import http.server
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import threading
import time

source = pathlib.Path(sys.argv[2]).resolve()
length = source.stat().st_size
target = pathlib.Path(sys.argv[1]).resolve()
options = sys.argv[3:]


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


def launch(stream=None):
    args = ["--memory", str(source), *options]
    if target.suffix != ".app":
        if stream:
            os.environ["PILI_MEMORY_STREAM"] = stream
        return subprocess.call([str(target), *args])

    # Launch Services reads LSEnvironment before the allocator is initialized.
    # Directly invoking Contents/MacOS/... would miss the app's allocator policy.
    with tempfile.TemporaryDirectory() as folder:
        log = pathlib.Path(folder) / "stdout"
        errors = pathlib.Path(folder) / "stderr"
        log.touch()
        errors.touch()
        command = ["open", "-n", "-g", "-W", "--stdout", str(log), "--stderr", str(errors)]
        if stream:
            command.extend(["--env", "PILI_MEMORY_STREAM=" + stream])
        with subprocess.Popen([*command, str(target), "--args", *args, "--heap"]) as app:
            with log.open() as output:
                probe_pid = None
                while app.poll() is None:
                    line = output.readline()
                    if not line:
                        time.sleep(0.2)
                        continue
                    print(line, end="", flush=True)
                    if line.startswith("Memory probe PID "):
                        probe_pid = int(line.split()[-1])
                    if line.startswith("closed ") and probe_pid:
                        vm = subprocess.check_output(["vmmap", "-summary", str(probe_pid)], text=True)
                        for row in vm.splitlines():
                            if row.startswith(("Physical footprint:", "IOSurface ", "Malloc Small ", "MALLOC ZONE", "DefaultMallocZone")):
                                print(row)
                print(output.read(), end="")
        print(errors.read_text(), end="", file=sys.stderr)
        # open -W reports the launch status, not the exit code of the app.
        rounds = 3 if "--repeat-memory" in options else 1
        return app.returncode or int(log.read_text().count("closed-10s MiB footprint") != rounds)


if "--local" in options or "--4k-online" in options:
    sys.exit(launch())

with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Clip) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        sys.exit(launch(f"http://127.0.0.1:{server.server_port}/clip.mp4"))
    finally:
        server.shutdown()
