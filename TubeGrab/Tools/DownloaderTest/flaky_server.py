# Local HTTP server that mimics googlevideo "range=" requests and randomly fails (503s, dropped connections).
import http.server, socketserver, random, sys, os
from urllib.parse import urlparse, parse_qs
DATA = open(sys.argv[1], 'rb').read()
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_GET(self):
        q = parse_qs(urlparse(self.path).query)
        start, end = 0, len(DATA) - 1
        if 'range' in q:
            a, b = q['range'][0].split('-'); start = int(a); end = min(int(b), len(DATA) - 1)
        elif self.headers.get('Range'):
            a = self.headers['Range'].split('=')[1].split('-')[0]; start = int(a)
        r = random.random()
        if r < 0.10:
            self.send_response(503); self.send_header('Content-Length', '0'); self.end_headers(); return
        body = DATA[start:end + 1]
        self.send_response(200)
        self.send_header('Content-Type', 'video/mp4')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if r < 0.30:  # drop the connection half way
            self.wfile.write(body[:len(body)//3]); self.wfile.flush()
            self.close_connection = True
            try: self.connection.shutdown(2)
            except Exception: pass
            return
        self.wfile.write(body)
class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
S(('127.0.0.1', 8765), H).serve_forever()
