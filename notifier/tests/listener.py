"""A local HTTP listener for the notifier tests: listener.py LOG_DIR PORT_FILE

Every request is kept as LOG_DIR/<n>.json (method, path, headers) and
LOG_DIR/<n>.body. The path decides the answer: .../code/<status> gives that
status, .../slow answers after 6 seconds, anything else 200.
A GET is answered 401, as a git remote that wants a password.
"""
import json
import os
import re
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

log, port_file = sys.argv[1:3]
lock = threading.Lock()
count = 0


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global count
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        with lock:
            count += 1
            base = os.path.join(log, "%04d" % count)
            with open(base + ".body", "wb") as f:
                f.write(body)
            headers = {k.lower(): v.encode("latin-1").decode("utf-8", "replace") for k, v in self.headers.items()}
            with open(base + ".tmp", "w") as f:
                json.dump({"method": self.command, "path": self.path, "headers": headers}, f)
            os.rename(base + ".tmp", base + ".json")
        if self.path.endswith("/slow"):
            time.sleep(6)
        m = re.search(r"/code/(\d+)$", self.path)
        self.send_response(int(m.group(1)) if m else 200)
        if m and m.group(1) == "302":
            self.send_header("Location", "/redirected")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):  # git's first request: it wants a password
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="test"')
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


class Server(ThreadingHTTPServer):
    def server_bind(self):  # HTTPServer's own looks up its host name, which can hang on macOS
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


server = Server(("127.0.0.1", 0), Handler)
server.daemon_threads = True
server.handle_error = lambda *a: None
with open(port_file + ".tmp", "w") as f:
    f.write(str(server.server_address[1]))
os.rename(port_file + ".tmp", port_file)
server.serve_forever()
