#!/usr/bin/env python3
"""Tiny local HTTP mock server for offline Perch benchmarks (serves mock_gql.json & REST pulls/stacks)."""
import http.server
import json
import os
import sys

support_dir = sys.argv[1]
gql_data = open(os.path.join(support_dir, "mock_gql.json"), "rb").read()
nums = [int(x) for x in open(os.path.join(support_dir, "mock_nums.txt")).read().split() if x.strip()]
pulls_data = json.dumps([{"number": n, "user": {"login": "benchuser"}} for n in nums]).encode("utf-8")

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def do_GET(self):
        etag = 'W/"bench-etag"'
        if self.headers.get("If-None-Match") == etag:
            self.send_response(304)
            self.send_header("ETag", etag)
            self.end_headers()
            return
        if "/stacks" in self.path:
            body = b"[]"
        elif "/pulls" in self.path:
            body = pulls_data
        else:
            body = b"[]"
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("ETag", etag)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        _ = self.rfile.read(length)
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(gql_data)))
        self.end_headers()
        self.wfile.write(gql_data)

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
