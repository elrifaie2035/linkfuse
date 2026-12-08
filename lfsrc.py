#!/usr/bin/env python3
# Endless data source for lfportcap.sh. Run on the VPS while testing, then Ctrl+C.
#   python3 /root/lfsrc.py
import http.server, socketserver
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.end_headers()
        b = bytes(65536)
        try:
            while True:
                self.wfile.write(b)
        except Exception:
            pass
    def log_message(self, *a):
        pass
class S(socketserver.ThreadingMixIn, socketserver.TCPServer):
    daemon_threads = True
    allow_reuse_address = True
print("serving on port 8099 - Ctrl+C to stop", flush=True)
S(("", 8099), H).serve_forever()
