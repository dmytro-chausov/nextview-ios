# Test server: a film (and an HLS copy) that answers 401 unless the session cookie is there. Supports Range.
import os, re, sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
ROOT = sys.argv[2]
class H(SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=ROOT, **k)
    def do_GET(self):
        sys.stderr.write("REQ %s cookie=%s range=%s\n" % (self.path, self.headers.get("Cookie"), self.headers.get("Range")))
        if self.path.startswith("/index.php"):
            html = b"<html><head><meta name=viewport content='width=device-width,initial-scale=1'></head><body style='background:#101018;color:#eee;font-family:-apple-system'><h2 style='padding:40px 20px'>Nextcloud login page (test)</h2><p style='padding:0 20px'>Log in\u2026</p></body></html>"
            self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8"); self.send_header("Content-Length", str(len(html))); self.end_headers(); self.wfile.write(html); return
        if "nvsession=ok" not in (self.headers.get("Cookie") or ""):
            self.send_response(401); self.send_header("Content-Length", "0"); self.end_headers(); return
        path = self.translate_path(self.path.split("?")[0])
        if not os.path.isfile(path): self.send_error(404); return
        size = os.path.getsize(path); rng = self.headers.get("Range"); start, end, code = 0, size - 1, 200
        if rng:
            m = re.match(r"bytes=(\d*)-(\d*)", rng)
            if m:
                if m.group(1): start = int(m.group(1))
                if m.group(2): end = min(int(m.group(2)), size - 1)
                code = 206
        self.send_response(code)
        ct = "application/vnd.apple.mpegurl" if path.endswith(".m3u8") else "video/MP2T" if path.endswith(".ts") else "video/x-matroska"
        self.send_header("Content-Type", ct); self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if code == 206: self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start); left = end - start + 1
            while left > 0:
                b = f.read(min(65536, left))
                if not b: break
                try: self.wfile.write(b)
                except Exception: return
                left -= len(b)
    def log_message(self, *a): pass
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
