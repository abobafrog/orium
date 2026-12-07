#!/usr/bin/env python3
"""Bounded manual localhost diagnostic page, not a project or production service."""
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
import uuid

identifier = uuid.uuid4().hex[:12]


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(3)

    def do_GET(self):
        if self.path not in ('/', '/healthz'):
            self.send_error(404)
            return
        timestamp = datetime.now(timezone.utc).isoformat(timespec='seconds')
        body = ('<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
                '<title>Zvyaz localhost</title><h1>Localhost вашего Mac</h1>'
                '<p>Настоящий HTTP-ответ с 127.0.0.1:8000 через SSH-туннель.</p>'
                '<p>Проверочный код: <strong>'+identifier+'</strong></p><p>Время ответа UTC: '+timestamp+'</p>').encode()
        self.send_response(200)
        self.send_header('Content-Type','text/html; charset=utf-8')
        self.send_header('Content-Length',str(len(body)))
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Security-Policy',"default-src 'none'; frame-ancestors 'none'")
        self.end_headers();self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == '__main__':
    # Single client at a time; no directory traversal, files, threads or proxy.
    server = HTTPServer(('127.0.0.1',8000),Handler)
    print('Localhost diagnostic on 127.0.0.1:8000; code '+identifier,flush=True)
    try:server.serve_forever()
    finally:server.server_close()
