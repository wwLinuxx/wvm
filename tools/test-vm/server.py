#!/usr/bin/env python3
"""server.py SCRIPTS RESULTS PORT_FILE : on a free port of 127.0.0.1, which it writes to PORT_FILE, serves SCRIPTS to the test VM
and saves what they POST in RESULTS."""
import functools, http.server, os, sys, time

SCRIPTS, OUT = map(os.path.abspath, sys.argv[1:3])
os.makedirs(OUT, exist_ok=True)


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {'.ps1': 'text/plain; charset=utf-8', '': 'application/octet-stream'}

    def do_GET(self):
        name = os.path.splitext(os.path.basename(self.path))[0]  # tells test-vm.sh that the script was fetched
        open(os.path.join(OUT, f'.asked-{name}'), 'w').close()
        super().do_GET()

    def do_POST(self):
        name = ''.join(c for c in self.path if c.isalnum() or c == '-')[:40] or 'result'
        body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        with open(os.path.join(OUT, f'{name}-{int(time.time() * 1000)}.txt'), 'wb') as f:
            f.write(body)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'ok')

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Handler, directory=SCRIPTS))
with open(sys.argv[3] + '.part', 'w') as f:
    f.write(str(server.server_port))
os.replace(sys.argv[3] + '.part', sys.argv[3])
server.serve_forever()
