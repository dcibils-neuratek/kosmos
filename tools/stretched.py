#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Whether a part of the screen at 125% is a picture made at 100% and
stretched, for the suites of windows that draw their own pixels.

The window manager stretches by repeating: at 125% every fourth column is
shown twice, so of the columns five apart there is one set in which each is
the same as the one after it, from top to bottom. A part drawn at the
screen's own size has no such set. Columns of one colour are left out, since
they say nothing.
"""


def stretched(px, width, box):
    """`px` is the screen's pixels, three bytes each and `width` a line, and
    `box` is `(x, y, w, h)`. True, False, or None where there is too little
    drawn to tell."""
    x0, y0, w, h = box
    lines = [px[(y * width + x0) * 3:(y * width + x0 + w) * 3] for y in range(y0, y0 + h)]
    columns = [b"".join(line[x * 3:x * 3 + 3] for line in lines) for x in range(w)]
    blank = [c == c[:3] * h for c in columns]
    sets = []

    for r in range(5):
        pairs = [x for x in range(r, w - 1, 5) if not (blank[x] and blank[x + 1])]
        if len(pairs) >= 10:
            sets.append(sum(columns[x] == columns[x + 1] for x in pairs) / len(pairs))

    if len(sets) < 5:
        return None
    return max(sets) > 0.97 and min(sets) < 0.9


def unpainted(px, width, box):
    """The first line of `box` with a run of 150 black pixels or more, or
    None: a gap between two things drawn at a scale shows the empty buffer."""
    x0, y0, w, h = box
    for y in range(y0, y0 + h):
        if bytes(450) in px[(y * width + x0) * 3:(y * width + x0 + w) * 3]:
            return y - y0
    return None
