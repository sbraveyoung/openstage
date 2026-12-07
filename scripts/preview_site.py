#!/usr/bin/env python3
"""Zero-dependency HTTP static preview server with HTTP byte-range (206) support for site/."""

from __future__ import annotations

import argparse
import os
import posixpath
import re
import sys
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote

RANGE_RE = re.compile(r"^bytes=(\d*)-(\d*)$")

CUSTOM_MIME_TYPES = {
    ".mp4": "video/mp4",
    ".m4v": "video/mp4",
    ".webm": "video/webm",
    ".svg": "image/svg+xml",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".webp": "image/webp",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".mjs": "application/javascript; charset=utf-8",
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
    ".txt": "text/plain; charset=utf-8",
    ".json": "application/json; charset=utf-8",
}


class RangeHTTPRequestHandler(SimpleHTTPRequestHandler):
    """HTTP/1.1 static handler supporting Accept-Ranges, 206 Partial Content, 416, and HEAD."""

    protocol_version = "HTTP/1.1"
    extensions_map = {
        **SimpleHTTPRequestHandler.extensions_map,
        **CUSTOM_MIME_TYPES,
    }

    def guess_type(self, path: str) -> str:
        _, ext = posixpath.splitext(path.lower())
        if ext in CUSTOM_MIME_TYPES:
            return CUSTOM_MIME_TYPES[ext]
        return super().guess_type(path)

    def end_headers(self) -> None:
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
        self.send_header("Pragma", "no-cache")
        self.send_header("Expires", "0")
        super().end_headers()

    def _parse_range_header(self, range_header: str, file_size: int) -> tuple[int, int] | None:
        raw = range_header.strip()
        match = RANGE_RE.match(raw)
        if not match:
            return None
        start_str, end_str = match.group(1), match.group(2)
        if not start_str and not end_str:
            return None
        if file_size <= 0:
            return None

        if start_str == "":
            # Suffix byte-range: bytes=-N
            suffix_len = int(end_str)
            if suffix_len <= 0:
                return None
            start = max(0, file_size - suffix_len)
            end = file_size - 1
            return (start, end)

        start = int(start_str)
        if start >= file_size:
            return None
        if end_str == "":
            end = file_size - 1
        else:
            end = min(int(end_str), file_size - 1)
            if end < start:
                return None
        return (start, end)

    def _send_file(self, send_body: bool) -> None:
        raw_path = self.path.split("?", 1)[0].split("#", 1)[0]
        if raw_path == "/favicon.ico":
            self.send_response(HTTPStatus.NO_CONTENT)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        path = self.translate_path(self.path)
        if os.path.isdir(path):
            parts = self.path.split("?", 1)[0].split("#", 1)[0]
            if not parts.endswith("/"):
                self.send_response(HTTPStatus.MOVED_PERMANENTLY)
                self.send_header("Location", parts + "/")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            for index in ("index.html", "index.htm"):
                candidate = os.path.join(path, index)
                if os.path.isfile(candidate):
                    path = candidate
                    break
            else:
                if send_body:
                    listing = self.list_directory(path)
                    if listing:
                        try:
                            self.copyfile(listing, self.wfile)
                        finally:
                            listing.close()
                else:
                    self.send_response(HTTPStatus.OK)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                return

        if not os.path.isfile(path):
            self.send_error(HTTPStatus.NOT_FOUND, "File not found")
            return

        try:
            f = open(path, "rb")
        except OSError:
            self.send_error(HTTPStatus.NOT_FOUND, "File not found")
            return

        try:
            fs = os.fstat(f.fileno())
            file_size = fs.st_size
            ctype = self.guess_type(path)
            range_header = self.headers.get("Range")

            if range_header is not None:
                parsed = self._parse_range_header(range_header, file_size)
                if parsed is None:
                    self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                    self.send_header("Content-Range", f"bytes */{file_size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return

                start, end = parsed
                length = end - start + 1
                self.send_response(HTTPStatus.PARTIAL_CONTENT)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
                self.send_header("Content-Length", str(length))
                self.send_header("Last-Modified", self.date_time_string(fs.st_mtime))
                self.end_headers()

                if send_body:
                    f.seek(start)
                    remaining = length
                    buf_size = 64 * 1024
                    while remaining > 0:
                        chunk = f.read(min(buf_size, remaining))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        remaining -= len(chunk)
                return

            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(file_size))
            self.send_header("Last-Modified", self.date_time_string(fs.st_mtime))
            self.end_headers()
            if send_body:
                self.copyfile(f, self.wfile)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            f.close()

    def do_GET(self) -> None:
        self._send_file(send_body=True)

    def do_HEAD(self) -> None:
        self._send_file(send_body=False)

    def translate_path(self, path: str) -> str:
        path = path.split("?", 1)[0].split("#", 1)[0]
        path = posixpath.normpath(unquote(path))
        words = [w for w in path.split("/") if w and w not in (".", "..")]
        target = os.fspath(self.directory)
        for word in words:
            if os.path.dirname(word) or word in (os.curdir, os.pardir):
                continue
            target = os.path.join(target, word)
        return target


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    default_dir = os.path.abspath(
        os.path.join(os.path.dirname(__file__), os.pardir, "site")
    )
    parser = argparse.ArgumentParser(description="OpenStage static site preview server (Range-capable)")
    parser.add_argument("--bind", default="127.0.0.1", help="Bind address (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=4173, help="TCP port (default: 4173)")
    parser.add_argument("--directory", default=default_dir, help="Directory to serve (default: site/)")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    directory = os.path.abspath(args.directory)
    if not os.path.isdir(directory):
        print(f"Error: directory does not exist: {directory}", file=sys.stderr)
        return 1

    class BoundHandler(RangeHTTPRequestHandler):
        def __init__(self, *h_args, **h_kwargs):
            super().__init__(*h_args, directory=directory, **h_kwargs)

    ThreadingHTTPServer.allow_reuse_address = True
    server = ThreadingHTTPServer((args.bind, args.port), BoundHandler)
    print(f"Serving {directory} on http://{args.bind}:{args.port}/ (Accept-Ranges: bytes)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
