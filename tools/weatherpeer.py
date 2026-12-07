#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A made-up Open-Meteo, and a made-up place finder, on this Mac - for
Weather's suite (`tools/run_weather.py`, `docs/weather.md` W2 to W4).

    peer = weatherpeer.start()        # serving on 0.0.0.0, a free port
    peer.port, peer.asked, peer.mode = "500"

`/v1/forecast?latitude=..&longitude=..` answers in Open-Meteo's exact shape
(`tools/weatherfixtures.py`), made at the hour it is asked so a window shows
hours to come: the city of the south's mild day for latitudes south of the
equator, the northern snow for the rest. `/search?q=..` answers as
Nominatim does (`format=jsonv2`): "paris" finds two places; "montevideo"
three answers that are two places - the city twice, as its node and its
boundary a few kilometres apart, as Nominatim answered on the M700, and
Montevideo in Minnesota; anything else none.

**What it holds the asker to** (`weather.md` 3.9): a latitude or a
longitude with more than two decimals is a place given away more exactly
than a forecast needs, and is kept in `precise` for the suite to fail on.

`delay` holds every forecast back that many seconds, for a window to be
seen waiting. `mode` says how the next forecasts are answered: "ok", "500", "half" (the
first 900 bytes of a good answer, as a connection that dropped) and "stall"
(nothing, for twenty seconds).
"""

import http.server
import json
import os
import sys
import threading
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import weatherfixtures                                  # noqa: E402

# Nominatim's shape, jsonv2; made up.
PARIS = [
    {"place_id": 11, "lat": "48.8588897", "lon": "2.3200410", "category": "boundary",
     "type": "administrative", "place_rank": 15, "addresstype": "city", "name": "Paris",
     "display_name": "Paris, Ile-de-France, France"},
    {"place_id": 12, "lat": "33.6617962", "lon": "-95.5555130", "category": "place",
     "type": "town", "place_rank": 16, "addresstype": "town", "name": "Paris",
     "display_name": "Paris, Texas, United States"},
]

# The same place answered twice, and a place of the same name elsewhere:
# Weather lists two (`weather.found`).
MONTEVIDEO = [
    {"place_id": 21, "lat": "-34.9058916", "lon": "-56.1913095", "category": "place",
     "type": "city", "place_rank": 16, "addresstype": "city", "name": "Montevideo",
     "display_name": "Montevideo, Uruguay"},
    {"place_id": 22, "lat": "-34.8335", "lon": "-56.1674", "category": "boundary",
     "type": "administrative", "place_rank": 12, "addresstype": "city", "name": "Montevideo",
     "display_name": "Montevideo, Uruguay"},
    {"place_id": 23, "lat": "44.9480", "lon": "-95.7231", "category": "place",
     "type": "town", "place_rank": 16, "addresstype": "town", "name": "Montevideo",
     "display_name": "Montevideo, Minnesota, United States"},
]

SEARCHES = {"paris": PARIS, "montevideo": MONTEVIDEO}


class Peer:
    def __init__(self):
        self.asked, self.precise, self.agents = [], [], []
        self.mode = "ok"
        self.delay = 0              # seconds every forecast is held back
        self.httpd = None
        self.port = 0

    def shutdown(self):
        if self.httpd:
            self.httpd.shutdown()


def start():
    peer = Peer()

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def send(self, code, body, kind="application/json"):
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            url = urllib.parse.urlparse(self.path)
            q = urllib.parse.parse_qs(url.query)
            peer.asked.append(self.path)
            peer.agents.append(self.headers.get("User-Agent", ""))

            if url.path == "/search":
                words = (q.get("q") or [""])[0].lower()
                return self.send(200, json.dumps(SEARCHES.get(words, [])).encode())

            if url.path != "/v1/forecast":
                return self.send(404, b"", "text/plain")

            lat, lon = (q.get("latitude") or [""])[0], (q.get("longitude") or [""])[0]

            for v in (lat, lon):
                if "." in v and len(v.split(".")[1]) > 2:
                    peer.precise.append(self.path)

            if peer.delay:
                time.sleep(peer.delay)

            if peer.mode == "500":
                return self.send(500, b'{"error":true,"reason":"made up"}')

            if peer.mode == "stall":
                time.sleep(20)
                return

            try:
                south = float(lat) < 0
            except ValueError:
                return self.send(400, b'{"error":true,"reason":"no latitude"}')

            base = int(time.time()) // 3600 * 3600
            body = weatherfixtures.text("mild" if south else "snow", base).encode()

            if peer.mode == "half":
                body = body[:900]

            self.send(200, body)

    peer.httpd = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Handler)
    peer.port = peer.httpd.server_address[1]
    threading.Thread(target=peer.httpd.serve_forever, daemon=True).start()
    return peer


if __name__ == "__main__":
    p = start()
    print("weatherpeer: on port %d - Ctrl-C ends it" % p.port)

    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        p.shutdown()
