#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""News's fake world: publishers' feeds served from this Mac (`docs/news.md`).

A small HTTP server, reached by the guest as 10.0.2.2 as `run_tiles.py`'s
is, serving the invented publications' feeds in all four formats - The
Harbour Light in RSS 2.0, Meridian Post in Atom, Circuit Weekly in JSON
Feed, Science Letters in RSS 1.0 - and slow feeds for counting how many are
asked for at once. Each answers with an `ETag` and a `Last-Modified`, and a
request that names them gets 304 and no body. It can be told to add an
item, to fail, or to be slow, and it logs every request: its path, its
status, how many bytes of body went, and which conditional headers came, so
a suite can say what was asked and what was not.

    /feeds/<name>       a feed
    /moved/<name>       301 to /feeds/<name>

`ignore_etag` (`--ignore-etag`) is the control of N2: the whole feed every
time, whatever the request said.

Used by `tools/run_news.py`; run alone, `python3 tools/newspeer.py [--port
N] [--ignore-etag]` serves until stopped, for looking at by hand.
"""

import email.utils
import hashlib
import http.server
import json
import sys
import threading
import time

BASE_TIME = int(time.time())     # the items are of today, whatever day the suite runs


def rfc822(t):
    return email.utils.formatdate(t, usegmt=True)


def rfc3339(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


class Feed:
    def __init__(self, name, kind, title, items, delay=0.0):
        self.name, self.kind, self.title = name, kind, title
        self.items = list(items)        # (id, title, summary, when), newest first
        self.delay = delay
        self.fail = False
        self.changed = BASE_TIME

    def add(self, title, summary="Added by the suite."):
        n = len(self.items) + 1
        self.items.insert(0, ("%s-%d" % (self.name, n), title, summary,
                              BASE_TIME + 3600 * n))
        self.changed += 60

    def body(self, base):
        home = "%s/%s/" % (base, self.name)

        if self.kind == "rss":
            out = ['<?xml version="1.0" encoding="UTF-8"?>\n<rss version="2.0" '
                   'xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>',
                   "<title>%s</title><link>%s</link><description>Invented.</description>"
                   % (esc(self.title), home)]
            for (i, t, s, w) in self.items:
                out.append("<item><guid isPermaLink=\"false\">%s</guid><title>%s</title>"
                           "<link>%s%s</link><description>%s</description><pubDate>%s</pubDate>"
                           "<dc:creator>Nora Lindqvist</dc:creator>"
                           "<enclosure url=\"%s/pictures/%s.jpg\" type=\"image/jpeg\"/></item>"
                           % (i, esc(t), home, i, esc(s), rfc822(w), base, i))
            out.append("</channel></rss>\n")
        elif self.kind == "atom":
            out = ['<?xml version="1.0" encoding="UTF-8"?>\n<feed xmlns="http://www.w3.org/2005/Atom">',
                   '<title>%s</title><link rel="alternate" href="%s"/><id>%s</id><updated>%s</updated>'
                   % (esc(self.title), home, home, rfc3339(self.changed))]
            for (i, t, s, w) in self.items:
                out.append('<entry><id>tag:%s</id><title type="text">%s</title>'
                           '<link rel="alternate" href="%s%s"/><published>%s</published>'
                           '<summary type="html">%s</summary></entry>'
                           % (i, esc(t), home, i, rfc3339(w), esc("<p>" + s + "</p>")))
            out.append("</feed>\n")
        elif self.kind == "rdf":
            out = ['<?xml version="1.0"?>\n<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
                   'xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">',
                   '<channel rdf:about="%s"><title>%s</title><link>%s</link><description>Invented.'
                   '</description></channel>' % (home, esc(self.title), home)]
            for (i, t, s, w) in self.items:
                out.append('<item rdf:about="%s%s"><title>%s</title><link>%s%s</link>'
                           '<description>%s</description><dc:date>%s</dc:date></item>'
                           % (home, i, esc(t), home, i, esc(s), rfc3339(w)))
            out.append("</rdf:RDF>\n")
        else:
            out = [json.dumps({
                "version": "https://jsonfeed.org/version/1.1", "title": self.title,
                "home_page_url": home,
                "items": [{"id": i, "url": home + i, "title": t, "summary": s,
                           "date_published": rfc3339(w)} for (i, t, s, w) in self.items]})]

        return "".join(out).encode()

    def content_type(self):
        return {"rss": "application/rss+xml", "atom": "application/atom+xml",
                "rdf": "application/rdf+xml"}.get(self.kind, "application/feed+json")


def publications(slow=6, delay=1.5):
    """The invented world: four publications in four formats, and `slow`
    feeds that take `delay` seconds each, so that how many are asked for at
    once shows."""
    def items(prefix, titles):
        return [("%s-%d" % (prefix, n), t, "About " + t.lower() + ".", BASE_TIME - 3600 * n)
                for n, t in enumerate(titles, 1)]

    feeds = {
        "harbour.xml": Feed("harbour.xml", "rss", "The Harbour Light",
                            items("harbour.xml", ["The north quay opens", "Lorries collide on the coast road",
                                                  "Fish and chips up 12%"])),
        "meridian.atom": Feed("meridian.atom", "atom", "Meridian Post",
                              items("meridian.atom", ["La rambla tendrá ciclovía",
                                                      "Alerta amarilla por lluvias"])),
        "circuit.json": Feed("circuit.json", "json", "Circuit Weekly",
                             items("circuit.json", ["A store for assistants", "Why 2 < 3 matters"])),
        "science.rdf": Feed("science.rdf", "rdf", "Science Letters",
                            items("science.rdf", ["Coral that grows back", "A proof checked by machine"])),
    }

    for n in range(1, slow + 1):
        name = "slow%d.xml" % n
        feeds[name] = Feed(name, "rss", "Slow Gazette %d" % n,
                           items(name, ["Slow story %d" % n]), delay=delay)

    return feeds


class Peer:
    def __init__(self, ignore_etag=False, slow=6, delay=1.5):
        self.feeds = publications(slow, delay)
        self.ignore_etag = ignore_etag
        self.log = []                   # dicts, one per request
        self.lock = threading.Lock()
        self.active = 0
        self.most_at_once = 0
        self.httpd = None

    def tag(self, feed, body):
        return '"%s"' % hashlib.sha1(body).hexdigest()[:16]

    def handler(peer):
        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def answer(self, status, body=b"", headers=()):
                self.send_response(status)
                for k, v in headers:
                    self.send_header(k, v)
                if status != 304:
                    self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                if status != 304 and body:
                    self.wfile.write(body)
                return len(body) if status != 304 else 0

            def do_GET(self):
                with peer.lock:
                    peer.active += 1
                    peer.most_at_once = max(peer.most_at_once, peer.active)

                entry = {"path": self.path, "at": time.time(),
                         "inm": self.headers.get("If-None-Match"),
                         "ims": self.headers.get("If-Modified-Since"),
                         "agent": self.headers.get("User-Agent")}
                try:
                    entry["status"], entry["bytes"] = self.serve()
                finally:
                    with peer.lock:
                        peer.active -= 1
                        entry["done"] = time.time()
                        peer.log.append(entry)

            def serve(self):
                path = self.path.split("?", 1)[0]

                if path.startswith("/moved/"):
                    return 301, self.answer(301, b"", [("Location", "/feeds/" + path[7:])])

                if not path.startswith("/feeds/") or path[7:] not in peer.feeds:
                    return 404, self.answer(404, b"no such feed")

                feed = peer.feeds[path[7:]]

                if feed.delay:
                    time.sleep(feed.delay)

                if feed.fail:
                    return 500, self.answer(500, b"the publisher is down")

                host = self.headers.get("Host", "10.0.2.2")
                body = feed.body("http://" + host)
                etag = peer.tag(feed, body)
                modified = rfc822(feed.changed)
                headers = [("ETag", etag), ("Last-Modified", modified),
                           ("Content-Type", feed.content_type())]

                if not peer.ignore_etag and (self.headers.get("If-None-Match") == etag or (
                        self.headers.get("If-None-Match") is None
                        and self.headers.get("If-Modified-Since") == modified)):
                    return 304, self.answer(304, b"", headers)

                return 200, self.answer(200, body, headers)

        return Handler

    def start(self, port=0):
        self.httpd = http.server.ThreadingHTTPServer(("0.0.0.0", port), self.handler())
        self.httpd.daemon_threads = True
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        return self.httpd.server_address[1]

    def stop(self):
        if self.httpd:
            self.httpd.shutdown()

    def since(self, mark):
        with self.lock:
            return list(self.log[mark:])

    def mark(self):
        with self.lock:
            self.most_at_once = 0
            return len(self.log)


def main():
    port = 8085
    if "--port" in sys.argv:
        port = int(sys.argv[sys.argv.index("--port") + 1])
    peer = Peer(ignore_etag="--ignore-etag" in sys.argv)
    print("newspeer: serving %s on port %d" % (", ".join(sorted(peer.feeds)), peer.start(port)))
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        peer.stop()


if __name__ == "__main__":
    main()
