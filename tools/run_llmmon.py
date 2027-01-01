#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""**The LLM Monitor and `llm`, counting what was asked** (`docs/xavier.md`,
*The LLM Monitor*).

A disk carries the tiny phi-2 (`tools/llm_tiny.py`) in `/Home/Models`, and:

- **before anything is asked**, `llm` says the server is up, with no
  answers, no tokens and nobody who has asked;
- **a question at the prompt** (`xavier`): `llm` names the asker by the
  kernel's name for its process - `xavier` - with one answer, and the tokens
  it read and wrote are the last answer's own;
- **a second question**: two answers, and its totals the sum of the two
  answers' - every token read and written counted once, and the server's
  totals the asker's;
- **the window**: LLM Monitor opens, and its first sample says what `llm`
  said, since both read the same reply;
- **inside, at the prompt** (`llm inside`, `docs/xavier.md`, *The LLM
  Monitor: Inside*): a question's every token recorded, read then written,
  at positions one after another; each written token the one its
  predecessor's likeliest candidate named - the record says what the
  choice saw - and the last one's layers, one a line, as many as the model
  has;
- **inside, in the window** (`wm llmmon:--inside`): the page reads the
  ring `llm inside` filled, its last token the one written last. (The
  window takes the keys once open, so nothing is asked after it.)

Usage: run_llmmon.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
KFS = os.path.join(HERE, "kfs.lua")
MODEL = "tiny-phi2.Q4_0.gguf"

SINCE = re.compile(r"up (\d+) s; (\d+) answers, (\d+) tokens read, (\d+) written, (\d+) refused busy")
LAST = re.compile(r"(\d+) tokens in [\d.]+ s, question (\d+) tokens in")
TOKEN = re.compile(r'^(read|written)\s+(\d+) ("(?:[^"\\]|\\.)*")\s+(alone|\d+ together), [\d.]+ ms, GPU (\d+)%; '
                   r'stream ([\d.]+) to ([\d.]+)(?:; next ("(?:[^"\\]|\\.)*") (\d+)%)?', re.M)
RECORDED = re.compile(r"^(\d+) tokens recorded, (\d+) read and (\d+) written", re.M)
LAYER = re.compile(r"^  +\d+  stream +[\d.]+  fired +\d+ \( *\d+%\)  head +\d+ looks ", re.M)
# And what each layer weighed past the first token (`xavier.md`, *The Story
# page*, S1): up to three, each a word and a share, then the first token's.
WEIGHED = re.compile(r"^  +\d+  stream .*; weighed ((?:(?:itself|\"(?:[^\"\\]|\\.)*\") \d+%(?:, )?){1,3}); first (\d+)%\r?$", re.M)
SHAPE = re.compile(r"^shape: +(\d+) layers", re.M)
INSIDE = re.compile(r"llmmon: inside (\d+) tokens, last at (\d+) (\".*\") (read|written), (\d+) layers")
# And the Story page (`xavier.md`, *The Story page*, S4): the last token's
# guesses, layer by layer, from the server's lens.
STORY = re.compile(r"llmmon: story at (\d+) (\".*\"), (\d+) layers, the top layer's guess (\".*\") at (\d+)%, "
                   r"arriving at layer (\d+)")
NEXTWORD = re.compile(r"llmmon: inside \d+ tokens, .* layers, next (\".*\") at \d+%")
ASKER = re.compile(r"^  (\S+)\s+(?:writing; |loading; )?(\d+) answers, (\d+) read, (\d+) written, "
                   r"(\d+) refused", re.M)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    model = os.path.join(ROOT, "build", "models", MODEL)

    if not os.path.exists(model):
        print("SKIP: no tiny phi-2 in build/models - `make llm-tiny`, docs/xavier.md X3")
        return 0

    work = scratch.directory("llmmon")
    disk = os.path.join(work, "disk.img")

    subprocess.run([LUA, KFS, "create", disk, "32", model + ":/Home/Models/" + MODEL],
                   check=True, capture_output=True, cwd=ROOT)

    import run_writeapp as WA                               # noqa: E402

    fails, checks = [], 0

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what)

    guest = WA.with_disk(image, disk)

    def said(prefix, since, seconds=60):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            at = guest.seen.find(prefix, since)

            if at >= 0 and "\n" in guest.seen[at + len(prefix):]:
                return guest.seen[at + len(prefix):].split("\n", 1)[0].rstrip("\r")

            time.sleep(0.1)

        return None

    def at_prompt(command, seconds=120):
        """What `command` printed, up to the next prompt."""
        mark = len(guest.seen)
        guest.type(command)
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            end = guest.seen.find("kosmos> ", mark + len(command))

            if end >= 0:
                return guest.seen[mark:end]

            time.sleep(0.1)

        return guest.seen[mark:]

    def llm():
        out = at_prompt("llm", 30)
        since = SINCE.search(out)
        last = LAST.search(out)
        askers = {m.group(1): tuple(int(v) for v in m.groups()[1:]) for m in ASKER.finditer(out)}
        return out, since and tuple(int(v) for v in since.groups()), \
            last and (int(last.group(1)), int(last.group(2))), askers

    try:
        guest.wait_for("kosmos> ", "a prompt")
        guest.wait_for("llm: serving /Running/llm", "the LLM server")

        out0, since0, _, askers0 = llm()

        said1 = at_prompt("xavier --tokens 24 what is a kernel", 180)
        out1, since1, last1, askers1 = llm()

        # **The same question from a file** (`xavier --file`, 18.734): a
        # question longer than a command line carries goes this way, and
        # it must be the same question - the same answer, word for word.
        at_prompt('fs.write("/Temporary/q.txt", "what is a kernel\\n")', 30)
        said2 = at_prompt("xavier --tokens 24 --file /Temporary/q.txt", 180)
        out2, since2, last2, askers2 = llm()

        # Inside, at the prompt - before the window, which takes the keys.
        shape = SHAPE.search(at_prompt("xavier --stats", 30))
        inside1 = at_prompt("llm inside --tokens 5 what is a thread", 180)
        inside0 = at_prompt("llm inside", 60)
        _, since3, _, askers3 = llm()

        # The window, on Inside: its sample says what `llm` said, and its
        # page reads the ring `llm inside` filled.
        mark = len(guest.seen)
        guest.type("wm llmmon:--tell --inside --story")
        window = said("wm: window LLM Monitor at ", mark, 120)
        opened = said("llmmon: the LLM server, up ", mark, 60)
        told = said("llmmon: up ", mark, 30)
        deadline = time.monotonic() + 30
        inside_window = []

        while time.monotonic() < deadline:
            guest._read_available()
            inside_window = INSIDE.findall(guest.seen[mark:])
            if inside_window:
                break
            time.sleep(0.2)

        # Then Story, a sample later: the guesses for the token shown.
        deadline = time.monotonic() + 40
        story = []
        while time.monotonic() < deadline:
            guest._read_available()
            story = STORY.findall(guest.seen[mark:])
            if story or "no guesses:" in guest.seen[mark:]:
                break
            time.sleep(0.2)


        # `KEEP_SHOT=file.png` keeps the screen, to be looked at by a person.
        if os.environ.get("KEEP_SHOT"):
            import run_screenshot as R                      # noqa: E402
            time.sleep(3)
            w, h, rgb = R.parse_ppm(guest.screendump())
            with open(os.environ["KEEP_SHOT"], "wb") as f:
                f.write(WA.png(w, h, rgb))
    finally:
        guest.close()

    check(since0 is not None and since0[1:] == (0, 0, 0, 0) and askers0 == {},
          "before a question, llm did not say nothing was asked: %r" % out0[-600:])

    check(since1 and last1 and since1[1] == 1 and since1[3] == last1[0] and since1[2] == last1[1],
          "after one question the server's totals are not its answer's: %r %r" % (since1, last1))
    check(askers1 == {"xavier": (1, last1[1], last1[0], 0)} if last1 else False,
          "after one question the asker is not xavier, with the answer's tokens: %r %r"
          % (askers1, out1[-600:]))

    if since1 and last1 and since2 and last2:
        want = (2, since1[2] + last2[1], since1[3] + last2[0])
        check(since2[1:4] == want,
              "after two questions the totals are not the two answers' sum: %r, %r" % (since2, want))
        check(askers2.get("xavier") == (2, want[1], want[2], 0) and len(askers2) == 1,
              "after two questions xavier's row is not the sum, alone: %r" % askers2)
        check(since2[0] >= since1[0], "the server's time went back: %r %r" % (since1, since2))
    else:
        check(False, "the second question was not counted: %r %r" % (since2, last2))

    def answer_of(said, command):
        """The answer's words: what xavier printed, less its command, the
        model's loading, the closing count, and the system's own lines -
        the server's and the kernel's - that land among them.

        The command's echo is found by what it says, not taken to be the
        first line: a system line can arrive between the mark and the echo,
        and once did (`testing.md` 18.782), leaving the echo in the answer."""
        # **And a system line in the middle of one of the answer's**
        # (0.11.449's gate): the network stack's `net: port 5353 bound ...`
        # landed between "antip" and "bart", and the keyring's first use
        # said so on a line of its own - output nobody holds still while a
        # model streams its tokens. Cut wherever they land, by their own
        # words, so an answer that happens to say "net:" is left alone.
        said = re.sub(r"(?:net: (?:port \d+ bound for|a (?:Home|Public) network;)|firewall: a new network)[^\r\n]*\r?\n", "", said)
        said = re.sub(r"disk: a \w+ took \d+ ms[^\r\n]*\r?\n", "", said)
        said = re.sub(r"mdnsd: listening on [^\r\n]*\r?\n", "", said)
        said = re.sub(r"wifid: waiting for a driver's radio[^\r\n]*\r?\n", "", said)
        said = re.sub(r"keyring: made a key for this machine[^\r\n]*\r?\n", "", said)
        lines = said.replace("\r", "").split("\n")
        echo = next((i for i, l in enumerate(lines) if l.rstrip().endswith(command)), 0)
        kept = [l for l in lines[echo + 1:]
                if l.strip() and not l.startswith(("loading ", "llm: ", "process "))
                and not re.match(r"^\d+ tokens in ", l)
                and not re.search(r" is ready, [\d.]+ [KMG]?B in ", l)]
        # **And an echo broken over two lines** (0.11.414's gate): the
        # command's last words on a line of their own - "kernel", ahead of
        # the answer - which the search above takes for the answer's first
        # line. A first line that is only the end of the command is the echo.
        while kept and kept[0].strip() and command.endswith(" " + kept[0].strip()):
            kept.pop(0)
        return "\n".join(kept).strip()

    a1 = answer_of(said1, "xavier --tokens 24 what is a kernel")
    a2 = answer_of(said2, "xavier --tokens 24 --file /Temporary/q.txt")
    check(a1 != "" and a1 == a2,
          "the question from a file was not answered as on the line: %r against %r" % (a2, a1))

    check(window is not None, "LLM Monitor did not open")
    check(opened is not None, "LLM Monitor did not reach the server")

    if since2 and since3:
        # `llm inside` asked a third, as `llm`.
        lm = askers3.get("llm")
        check(told is not None and lm is not None and re.search(
                  r"model %s, read %d, written %d, answers 3, refused 0; xavier 2/0/%d/%d, llm 1/0/%d/%d$"
                  % (re.escape(MODEL), since3[2], since3[3], since2[2], since2[3], lm[1], lm[2]), told),
              "LLM Monitor's sample is not what llm said: %r against %r %r" % (told, since3, askers3))

    tokens = TOKEN.findall(inside1)
    recorded = RECORDED.search(inside1)
    n_layer = int(shape.group(1)) if shape else None
    kinds = [t[0] for t in tokens]
    written = [t for t in tokens if t[0] == "written"]

    check(recorded and int(recorded.group(1)) == len(tokens) > 0
          and int(recorded.group(3)) == len(written) and 1 <= len(written) <= 5,
          "llm inside did not say each token it recorded: %r" % inside1[-1500:])
    check(kinds == sorted(kinds, key=lambda k: k == "written") and "read" in kinds,
          "llm inside: not the question's tokens read and then the answer's written: %r" % kinds)
    check(all(int(b[1]) == int(a[1]) + 1 for a, b in zip(tokens, tokens[1:])),
          "llm inside: positions are not one after another: %r" % [t[1] for t in tokens])
    check(all(a[7] == b[2] for a, b in zip(tokens, tokens[1:]) if a[7] and b[0] == "written"),
          "llm inside: a written token is not what its predecessor's likeliest candidate named: %r"
          % [(t[2], t[7]) for t in tokens])
    check(n_layer is not None and len(LAYER.findall(inside1)) == n_layer
          and len(LAYER.findall(inside0)) == n_layer,
          "llm inside: not the last token's %r layers a line each: %r" % (n_layer, inside0[-1200:]))
    weighed = WEIGHED.findall(inside0)
    check(len(weighed) == n_layer and all(
              sum(int(x) for x in re.findall(r"(\d+)%", w)) + int(f) <= 100 + 4 for w, f in weighed),
          "llm inside: not every layer's three weighed most past the first token, their shares and "
          "the first token's at most the whole: %r" % (inside0[-1200:]))
    check(bool(inside_window) and inside_window[-1][3] == "written" and int(inside_window[-1][4]) == n_layer
          and written and inside_window[-1][1] == written[-1][1] and inside_window[-1][2] == written[-1][2],
          "the Inside page did not read the ring's last written token, %r: %r"
          % (written[-1][1:3] if written else None, inside_window[-4:]))
    # The Story page: the last token's guesses, every layer, its top one the
    # likeliest next word the ring recorded for it, arriving at a layer.
    nexts = NEXTWORD.findall(guest.seen[mark:])
    check(bool(story) and bool(inside_window) and story[-1][0] == inside_window[-1][1]
          and int(story[-1][2]) == n_layer and nexts and story[-1][3] == nexts[-1]
          and 1 <= int(story[-1][5]) <= n_layer,
          "the Story page did not give the last token's guesses, every layer, its top one the "
          "likeliest next word: %r, %r" % (story[-2:], guest.seen[mark:][-800:]))

    if fails:
        whole = os.environ.get("KEEP_GUEST") or os.path.join(work, "guest.txt")
        with open(whole, "w") as f:
            f.write(guest.seen)
        for f in fails:
            print("FAIL: " + f)
        print("the whole of what the guest said: " + whole)
        print("the guest said:\n" + "\n".join(
            l for l in guest.seen.splitlines()
            if l.startswith(("llm", "  ", "since", "last", "xavier", "wm:", "lua")))[-3000:])
        return 1

    print("PASS: %d checks on the LLM Monitor - nothing asked, then xavier named by the kernel "
          "with each answer's %d and %d tokens written counted once, the window saying "
          "what llm says, and inside: %d tokens' passages at the prompt, each written token its "
          "predecessor's likeliest, and the Inside page given them" % (checks, last1[0], last2[0], len(tokens)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
