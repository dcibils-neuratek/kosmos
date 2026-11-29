#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The whole Kosmos Book as one page, laid out for print.

    python3 tools/book_print.py            # writes build/book-print.html
    python3 tools/book_print.py --trim 7x10 # another trim size, in inches (6x9, as the cover, by default)

Open build/book-print.html in Chrome (it needs to be served, so the images and
fonts load - `python3 -m http.server` in the repository is enough), wait
for the pages to appear, and Print -> Save as PDF with margins "None" and
background graphics on. The result is a PDF a print-on-demand service can
take: one trim size, mirrored margins with the binding side wider, every
chapter on a right-hand page, page numbers on the outer corners, the
chapter's name at the top of each page, and a contents with page numbers.

`node tools/book_pdf.mjs` makes the PDF without a window: it serves the
repository, draws the front and the back of docs/bookcover.html into
build/cover-front.png and cover-back.png (the first and last pages), has
Chrome lay the book out, waits for Paged.js to say it has
finished (`window.bookPages`), and prints it to build/kosmos-book.pdf.

Paged.js does the layout, in the browser: Chrome alone cannot start a
chapter on a right-hand page or put page numbers in a contents. It is
loaded from unpkg, pinned.

Diego, 29 November 2026: "i want to have a print ready html", "so i can
print as pdf the entire book", "and i also plan to send it to print as a
real book".
"""

import argparse
import html
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "book")
PAGEDJS = "https://unpkg.com/pagedjs@0.4.3/dist/paged.polyfill.js"


def read(rel):
    with open(os.path.join(ROOT, rel), encoding="utf-8") as f:
        return f.read()


def links(rel):
    """The .html pages a page links to, in order, resolved from the book's root."""
    base = os.path.dirname(rel)
    out = []
    for href in re.findall(r'href="([^"#:]+\.html)', read(rel)):
        p = os.path.normpath(os.path.join(base, href))
        if not p.startswith("..") and p not in out:
            out.append(p)
    return out


def order():
    """The contents' order, with each kit after the kits' index."""
    pages = []
    for p in links("index.html"):
        if p in pages or not os.path.exists(os.path.join(ROOT, p)):
            continue
        pages.append(p)
        if p == "kits/index.html":
            for k in links("kits/index.html"):
                if k.startswith("kits/") and k not in pages:
                    pages.append(k)
    return pages


def slug(rel):
    return "p-" + re.sub(r"[^a-z0-9]+", "-", rel[:-5].lower()).strip("-")


def body(text):
    m = re.search(r"<body[^>]*>(.*)</body>", text, re.S)
    return m.group(1) if m else text


def section(rel, known):
    """One page's body, its ids made unique and its links made internal."""
    s = slug(rel)
    base = os.path.dirname(rel)
    b = body(read(rel))
    b = re.sub(r'<nav class="trail[^"]*">.*?</nav>', "", b, flags=re.S)
    b = re.sub(r'\bid="([^"]+)"', lambda m: f'id="{s}--{m.group(1)}"', b)

    def href(m):
        target = m.group(1)
        if re.match(r"[a-z]+:", target):
            return m.group(0)
        path, _, frag = target.partition("#")
        if not path:
            return f'href="#{s}--{frag}"'
        p = os.path.normpath(os.path.join(base, path))
        if p in known:
            return f'href="#{slug(p)}--{frag}"' if frag else f'href="#{slug(p)}"'
        if p.endswith(".html"):          # outside the book: the IDE's pages
            return 'href="#" data-outside="' + html.escape(p) + '"'
        return f'href="../book/{p}"'

    b = re.sub(r'href="([^"]*)"', href, b)
    b = re.sub(r'src="([^":]+)"',
               lambda m: f'src="../book/{os.path.normpath(os.path.join(base, m.group(1)))}"', b)
    part = rel.split("/")[0] if "/" in rel else ""
    return f'<section class="chapter {part}" id="{s}">\n{b}\n</section>\n'


def title_of(rel):
    m = re.search(r"<h1[^>]*>(.*?)</h1>", read(rel), re.S)
    return re.sub(r"<[^>]+>", "", m.group(1)).strip() if m else rel


def groups(pages):
    """The front page's own parts, each with the pages it lists, kits included."""
    b = read("index.html")
    out = []
    for m in re.finditer(r"<h2>(.*?)</h2>(.*?)(?=<h2>|</div>\s*</body>|$)", b, re.S):
        title = re.sub(r"<[^>]+>", "", m.group(1)).strip()
        listed = [os.path.normpath(h) for h in re.findall(r'href="([^"#:]+\.html)', m.group(2))]
        mine = []
        for p in listed:
            if p in pages and p not in mine:
                mine.append(p)
                if p == "kits/index.html":
                    mine += [k for k in pages if k.startswith("kits/") and k != p]
        if mine:
            out.append((title, mine))
    return out


def contents(pages):
    out = []
    for title, mine in groups(pages):
        out.append(f"<h2>{html.escape(title)}</h2><ol>")
        for p in mine:
            out.append(f'<li><a href="#{slug(p)}">{html.escape(title_of(p))}</a></li>')
        out.append("</ol>")
    return "\n".join(out)


def cover():
    b = body(read("index.html"))
    head = re.search(r'<header class="cover-head">.*?</header>', b, re.S).group(0)
    intro = re.search(r'<div class="intro">.*?</div>', b, re.S)
    return head, (intro.group(0) if intro else "")


def css(trim):
    w, h = trim
    return f"""
@page {{ size: {w}in {h}in; margin: 0.7in 0.6in 0.75in 0.8in;
  @bottom-right {{ content: counter(page); font: 9pt var(--title); color: #737d90; }}
  @top-right {{ content: string(chapter); font: 8.5pt var(--title); color: #737d90;
                letter-spacing: .04em; }} }}
@page :left {{ margin: 0.7in 0.8in 0.75in 0.6in;
  @bottom-left {{ content: counter(page); font: 9pt var(--title); color: #737d90; }}
  @bottom-right {{ content: none; }}
  @top-left {{ content: string(part); font: 8.5pt var(--title); color: #737d90;
               letter-spacing: .04em; }}
  @top-right {{ content: none; }} }}
@page front {{ @bottom-right {{ content: none; }} @top-right {{ content: none; }}
               @bottom-left {{ content: none; }} @top-left {{ content: none; }} }}
@page :blank {{ @bottom-right {{ content: none; }} @top-right {{ content: none; }}
                @bottom-left {{ content: none; }} @top-left {{ content: none; }} }}

/* A book's type scale. The screen stylesheet sizes in pixels for a reading
   width of 78rem; on a 6 x 9 in page that came out at 16 pt for a lead and
   20 pt for a section, and the book at 906 pages. The root is 9.5 pt so that
   every rem-based margin shrinks with the text. */
html {{ background: #fff; font-size: 9.5pt; }}
body {{ width: auto; max-width: none; margin: 0; padding: 0; border-radius: 0;
       box-shadow: none; font-size: 9.5pt; line-height: 1.42; background: #fff; }}
h1 {{ font-size: 17pt; margin: 0 0 .6rem; }}
h2 {{ font-size: 12.5pt; margin: 1.6rem 0 .5rem; padding-top: .7rem; }}
h3 {{ font-size: 10.5pt; margin: 1.2rem 0 .35rem; }}
h4 {{ font-size: 9.5pt; margin: 1rem 0 .3rem; }}
p.lead {{ font-size: 11pt; line-height: 1.4; }}
p.part {{ font-size: 7.5pt; }}
p, ul, ol, dl, table, pre {{ margin-bottom: .8em; }}
dl dt {{ font-size: 8.8pt; }}
th {{ font-size: 7.5pt; }}
figure {{ margin: 1.2rem 0 1.3rem; }}
figcaption, p.caption {{ font-size: 7.8pt; line-height: 1.4; }}
p.signature {{ font-size: 11pt; }}
a {{ color: inherit; background: none; }}
a[data-outside] {{ color: inherit; }}

.front {{ page: front; break-after: right; }}
@page cover {{ margin: 0; @bottom-right {{ content: none; }} @top-right {{ content: none; }}
               @bottom-left {{ content: none; }} @top-left {{ content: none; }} }}
.cover-page {{ page: cover; width: {w}in; height: {h}in; margin: 0; overflow: hidden; }}
.cover-page img {{ display: block; width: {w}in; height: {h}in; margin: 0; border-radius: 0; }}
.front-cover {{ break-after: right; }}
.back-cover {{ break-before: left; }}
.title-page {{ height: 8in; display: flex; flex-direction: column; justify-content: center; }}
.title-page .mark {{ width: 1.1in; height: 1.1in; margin-bottom: .4in; }}
.title-page h1 {{ font-size: 30pt; line-height: 1.1; margin: .1in 0 .25in; }}
.title-page .by {{ font-family: var(--title); font-size: 13pt; color: var(--ink-soft); margin-top: .5in; }}
.toc {{ page: front; break-before: right; }}
.toc h1 {{ font-size: 20pt; }}
.toc h2 {{ font-size: 11pt; margin: 1.1em 0 .3em; break-after: avoid; }}
.toc ol {{ list-style: none; padding: 0; margin: 0; }}
.toc li {{ display: flex; font-size: 10pt; line-height: 1.6; }}
.toc li a {{ flex: 1; display: flex; }}
.toc li a::after {{ content: target-counter(attr(href url), page); margin-left: auto;
                    padding-left: .6em; font-variant-numeric: tabular-nums; }}

section.chapter {{ break-before: right; }}
section.chapter h1 {{ string-set: chapter content(text); font-size: 17pt; line-height: 1.15; }}
section.chapter .part {{ string-set: part content(text); }}
h2, h3, h4 {{ break-after: avoid; }}
p, li {{ orphans: 3; widows: 3; }}
figure, .note, p.why {{ break-inside: avoid; }}
pre {{ font-size: 7.6pt; line-height: 1.4; white-space: pre-wrap; overflow: visible; }}
pre code {{ white-space: pre-wrap; }}
figure.diagram > .frame {{ overflow: visible; }}
figure.diagram svg {{ min-width: 0; }}
figure img {{ max-width: 100%; height: auto; }}
.shots {{ grid-template-columns: 1fr 1fr; gap: 0.12in 0.14in; }}
.shots figure.shot {{ margin: 0; }}
.shots-note {{ font-size: 7.4pt; }}
table {{ display: table; table-layout: fixed; width: 100%; overflow: visible; font-size: 8pt; }}
th, td {{ overflow-wrap: anywhere; padding-right: .6em; }}
code, kbd {{ overflow-wrap: anywhere; }}
dl, pre {{ overflow: visible; }}
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--trim", default="6x9", help="trim size in inches, WxH")
    ap.add_argument("--out", default=os.path.join(ROOT, "..", "build", "book-print.html"))
    a = ap.parse_args()
    trim = tuple(float(x) for x in a.trim.lower().split("x"))

    pages = order()
    known = set(pages)
    head, intro = cover()
    mark = re.search(r"<svg.*?</svg>", head, re.S).group(0)
    parts = [
        '<div class="cover-page front-cover"><img src="cover-front.png" alt="The front cover"></div>',
        '<div class="front title-page">', mark,
        '<p class="part">The Kosmos Book</p>',
        "<h1>The Kosmos Operating System</h1>",
        re.search(r'<p class="lead">.*?</p>', head, re.S).group(0),
        '<p class="by">Diego Cibils</p>', "</div>",
        '<div class="front">', intro, "</div>",
        '<div class="toc"><h1>Contents</h1>', contents(pages), "</div>",
    ]
    for p in pages:
        parts.append(section(p, known))
    parts.append('<div class="cover-page back-cover"><img src="cover-back.png" alt="The back cover"></div>')

    doc = f"""<!DOCTYPE html>
<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
<!-- Generated by tools/book_print.py; do not edit. -->
<html lang="en">
<head>
<meta charset="utf-8">
<title>The Kosmos Book - for print</title>
<link rel="stylesheet" href="../book/book.css">
<style>{css(trim)}</style>
<script>window.PagedConfig = {{ after: (flow) => {{ window.bookPages = flow.total; }} }};</script>
<script src="{PAGEDJS}"></script>
</head>
<body class="print">
{''.join(parts)}
</body>
</html>
"""
    with open(a.out, "w", encoding="utf-8") as f:
        f.write(doc)
    print(f"{a.out}: {len(pages)} pages of the book, trim {a.trim} in")


if __name__ == "__main__":
    sys.exit(main())
