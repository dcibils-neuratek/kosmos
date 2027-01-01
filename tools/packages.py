#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The packages this build offers, made for a Kosmos machine to install.

    python3 tools/packages.py [home folder]      into build/packages

Diego, 12 October 2026, of pushing Doom, Quake, the SNES and the developer
files to the M700 after every netboot: "perhaps add a program in kosmos that
requests those from the mac as needed?", "where we show all available
packages", "and we can install them on demand", "from the server (which is
the mac now)"; and of what a package is, "a zip file containing an app with
a manifest on what the app is? its files and where are they located?"
(`docs/packages.md`). `tools/packages_serve.py` serves the folder, and
Kosmos's `pkg` and `install` ask it.

**A package is a zip of its folder with `package.txt` inside**: what it is,
the version and the protocols it was built for, where it installs, the
powers it needs, what it depends on, and every file with its size and
SHA-256 - so the machine can refuse a package for other protocols, or a file
that did not arrive whole, before anything installed is touched.

**Written from the application's header, never by hand**: `-- kosmos:
name`, `icon`, `needs`, `kind`, `about` and `depends` are what the
application already says of itself, so the manifest cannot disagree with it.
The developer files have no header, and their facts are here.

**The index**, `index.txt`, is every manifest without its files, a package a
paragraph, so the list is one small request.

**The format** is a line a fact - a key, spaces, the value - which another
machine reads without a parser of any language. A file's line is `file`,
its size, its SHA-256 and its path last, since a path may have spaces in it.
"""

import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import installed as I                                         # noqa: E402
import scratch                                                # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "packages")

ESSENTIALS = "essentials"     # the first of `packages.BUNDLES` in packages.lua

# **A sandbox's image** (`docs/sandboxes.md` S1): Alpine Linux's kernel and
# an initramfs of its userland, made by `tools/alpine.py` from Alpine's
# published files and installed where `sandbox` and the Sandboxes window
# find images.
ALPINE = {
    "name": "alpine", "title": "Alpine Linux", "kind": "sandbox",
    "about": "Alpine Linux 3.24.2 for a sandbox on a PC: Linux 6.18 and Alpine's userland",
    "icon": "sandboxes", "needs": "", "depends": "",
}

DEVELOPER = {
    "name": "developer", "title": "Developer files", "kind": "developer",
    "about": "The runtime and headers New Project builds C programs with",
    "icon": "ide", "needs": "", "depends": "",
}


def stamp():
    """`sys.protostamp` of this tree: what `tools/protostamp.py` computes,
    over the same headers the Makefile gives it."""
    headers = sorted(glob.glob(os.path.join(ROOT, "user/include/*proto.h"))
                     + glob.glob(os.path.join(ROOT, "user/include/*ring.h"))
                     + [os.path.join(ROOT, "kernel/syscall.h")], key=os.path.basename)
    digest = hashlib.sha256()

    for path in headers:
        digest.update(os.path.basename(path).encode() + b"\0")

        with open(path, "rb") as f:
            digest.update(f.read())

    return digest.hexdigest()[:16]


def build_name():
    try:
        return subprocess.run(["git", "describe", "--always", "--dirty"], cwd=ROOT,
                              capture_output=True, text=True).stdout.strip() or "unknown"
    except OSError:
        return "unknown"


def version():
    with open(os.path.join(ROOT, "VERSION")) as f:
        return f.read().strip()


def header(path):
    """The `-- kosmos:` words of an application's opening comment."""
    words = {}

    with open(path, encoding="utf-8") as f:
        for line in f:
            if not line.startswith("--"):
                break

            got = re.match(r"--\s*kosmos:\s*(\w+)\s*(.*)$", line.rstrip("\n"))

            if got:
                key, value = got.group(1), got.group(2).strip()
                words[key] = (words[key] + " " + value).strip() if key in words else value

    return words


def sha256(path):
    digest = hashlib.sha256()

    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)

    return digest.hexdigest()


def facts_text(facts):
    keys = ("name", "title", "kind", "about", "version", "build", "protocols",
            "into", "icon", "section", "needs", "depends", "bytes", "sums")
    return "".join("%-11s %s\n" % (k, facts.get(k, "")) for k in keys)


def app_facts(folder, into):
    """An application's facts, from its program's header - the folder in
    `user/installed/` and where it goes on the machine. A system
    application's kind is `system` (`installed.SYSTEM`): Kosmos's own, read
    as /Kosmos/Apps/<folder>, and brought up to its build at a netboot."""
    # The program is the one named after its folder - `JetSki/jetski.lua`,
    # not `downloads.lua`, the first of its six files, whose header has no
    # facts: read from that one, JetSki was offered by nobody and brought
    # without WebKit (27 November 2026). The first file only for a folder
    # with no file of its name.
    here = os.path.join(I.INSTALLED, folder)
    named = os.path.join(here, folder.lower() + ".lua")
    program = named if os.path.isfile(named) else next(
        (os.path.join(here, f) for f in sorted(os.listdir(here)) if f.endswith(".lua")), None)
    words = header(program) if program else {}
    kind = "system" if folder in I.SYSTEM else words.get("kind", "application")
    return {"version": version(), "build": build_name(), "protocols": stamp(),
            "name": folder.lower(), "title": words.get("name", folder), "kind": kind,
            "about": words.get("about", ""), "into": into, "icon": words.get("icon", ""),
            # Where the Deskbar's menu files it, for an application a person
            # opens - and nothing for anything else (JSC, a test program), so
            # install on request (`docs/packages.md` P6) offers only those.
            "section": words.get("section", "applications") if "application" in words else "",
            "needs": words.get("needs", ""), "depends": words.get("depends", "")}


def webkit_facts():
    """Kosmos's WebKit's facts (`installed.WEBKIT`): no program of its own,
    so no header to read them from. Its folder is its package's."""
    return {"version": version(), "build": build_name(), "protocols": stamp(),
            "name": "webkit", "title": "WebKit", "kind": "system",
            "about": "The web engine JetSki and Mail draw pages with",
            "into": I.WEBKIT, "icon": "app", "needs": "", "depends": ""}


def media_facts():
    """The media family's image's facts (`installed.MEDIA`): no program of
    its own, so no header to read them from."""
    return {"version": version(), "build": build_name(), "protocols": stamp(),
            "name": "media", "title": "Media", "kind": "system",
            "about": "Video, audio and picture decoders, and the Canvas Kit, for Music, Video Player and Kosmos Paint",
            "into": I.MEDIA, "icon": "app", "needs": "", "depends": ""}


def ntfs_facts():
    """The NTFS server's image's facts (`installed.NTFS`): no program, so no
    header to read them from (`ntfsproto.h`)."""
    return {"version": version(), "build": build_name(), "protocols": stamp(),
            "name": "ntfs", "title": "NTFS", "kind": "system",
            "about": "Reads Windows drives formatted as NTFS",
            "into": I.NTFS, "icon": "drive", "needs": "", "depends": ""}


def llm_facts():
    """The LLM server on Vulkan's facts (`installed.LLM`): images only, no
    program, so no header to read them from."""
    return {"version": version(), "build": build_name(), "protocols": stamp(),
            "name": "llm", "title": "LLM on Vulkan", "kind": "system",
            "about": "Runs Xavier's language model on the graphics card",
            "into": I.LLM, "icon": "xavier", "needs": "", "depends": ""}


def manifest(facts, pairs):
    """`package.txt` for `pairs` of (here, path inside): the facts, and a
    line a file. The same text a package carries and a stick's folder does,
    so a machine reads either the same way."""
    files = sorted(pairs, key=lambda p: p[1])
    lines = ["file        %d %s %s\n" % (os.path.getsize(here), sha256(here), inside)
             for here, inside in files]
    facts["bytes"] = sum(os.path.getsize(here) for here, _ in files)
    # **What is inside, as one sum**: `build` is `git describe`, the same
    # for every rebuild of a tree with changes not yet committed, so a
    # machine took a new image for the one it had and kept it (`systemapps`,
    # 15 November 2026). This changes whenever a file does.
    facts["sums"] = hashlib.sha256("".join(lines).encode()).hexdigest()[:16]
    return "# Made by tools/packages.py; a line a fact.\n" + facts_text(facts) + "".join(lines)


def bundles(built):
    """The facts of each bundle, from `packages.BUNDLES` in packages.lua,
    less what is not in `built`."""
    with open(os.path.join(ROOT, "user", "lib", "packages.lua"), encoding="utf-8") as f:
        text = f.read()

    for name, title, about, brings in re.findall(
            r'\{ name = "([\w-]+)", title = "([^"]+)", about = "([^"]+)",\s+brings = "([^"]+)"', text):
        here = [n for n in brings.split() if n in built]

        if here:
            yield {"name": name, "title": title, "kind": "bundle", "about": about,
                   "version": version(), "build": build_name(), "protocols": stamp(),
                   "into": "/Home/System/Bundles/" + name, "depends": " ".join(here)}


def write_index(made, path):
    with open(path, "w", encoding="utf-8") as f:
        f.write("# The packages, a paragraph each; tools/packages.py.\n")

        for facts in made:
            f.write("\n" + facts_text(facts) + "%-11s %s\n" % ("zip", facts["zip"])
                    + "%-11s %s\n" % ("sha256", facts["sha256"]))


def pack_essentials(folder, path):
    """The bundle's packages and their list, in one zip, from `folder`. The
    packages are compressed already, so this only holds them together."""
    listed = os.path.join(folder, ESSENTIALS)

    with open(os.path.join(listed, "index.txt"), encoding="utf-8") as f:
        names = re.findall(r"^name\s+(\S+)", f.read(), re.M)

    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        for name in ("index.txt", "index.sig"):
            if os.path.exists(os.path.join(listed, name)):
                z.write(os.path.join(listed, name), name)

        for name in names:
            z.write(os.path.join(folder, name + ".zip"), name + ".zip")


def make(facts, folder, pairs):
    """One package: `pairs` of (here, path inside), and its manifest, zipped
    under `folder/` so the folder is the zip's one top folder."""
    files = sorted(pairs, key=lambda p: p[1])
    text = manifest(facts, files)
    path = os.path.join(OUT, facts["name"] + ".zip")

    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(folder + "/package.txt", text)

        for here, inside in files:
            z.write(here, folder + "/" + inside)

    facts["zip"] = os.path.getsize(path)
    facts["sha256"] = sha256(path)
    return facts


def build(home, only=None, arch="x86_64"):
    """Makes the packages and their index in `OUT`: all of them, or those
    named in `only`. `home` is a folder of a person's own files to add to
    them, or None."""
    def wanted(name):
        return arch == "x86_64" and (only is None or name in only)

    os.makedirs(OUT, exist_ok=True)

    # **The images from this tree, always**: `installed.py` takes what `make
    # apps` last left in build/, and run on its own this packaged a JetSki
    # from the night before - its runtime's namespace older than the
    # system's, so on the M700 it could not find its own program at
    # /Kosmos/Apps/JetSki (`testing.md` 18.830). Made here, so no way of
    # running this can package an image another tree built.
    subprocess.run(["make", "--no-print-directory"]
                   + (["ARCH=x86_64"] if arch == "x86_64" else []) + ["apps"], cwd=ROOT,
                   check=True, stdout=subprocess.DEVNULL)

    common = {"version": version(), "build": build_name(), "protocols": stamp()}
    apps = {}

    # Each application's files by its folder, wherever it goes: /Home/Apps,
    # or /Home/System/Apps for Kosmos's own. Its `package.txt` is made again
    # by `make`, so the one a stick's folder carries is left out.
    webkit = []
    llm = []
    media = []
    ntfs = []

    for pair in I.pairs(arch, home, optional=True):
        here, guest = pair.split(":", 1)

        if guest.startswith(I.LLM + "/"):
            inside = guest[len(I.LLM) + 1:]

            if inside != "package.txt":
                llm.append((here, inside))
            continue

        if guest.startswith(I.MEDIA + "/"):
            inside = guest[len(I.MEDIA) + 1:]

            if inside != "package.txt":
                media.append((here, inside))
            continue

        if guest.startswith(I.NTFS + "/"):
            inside = guest[len(I.NTFS) + 1:]

            if inside != "package.txt":
                ntfs.append((here, inside))
            continue

        # Kosmos's WebKit: its folder is the package's, with no folder above.
        if guest.startswith(I.WEBKIT + "/"):
            inside = guest[len(I.WEBKIT) + 1:]

            if inside != "package.txt":
                webkit.append((here, inside))
            continue

        for into in (I.APPS, I.SYSTEM_APPS):
            if guest.startswith(into + "/"):
                folder, _, inside = guest[len(into) + 1:].partition("/")

                if inside and inside != "package.txt":
                    apps.setdefault((folder, into + "/" + folder), []).append((here, inside))

    made = []

    def add(facts, folder, pairs):
        if only is None or facts["name"] in only:
            made.append(make(facts, folder, pairs))

    tools = os.path.join(ROOT, "tools")

    # Android's images, in its application's folder (`docs/android.md`):
    # LineageOS 20's system and vendor for a PC.
    if wanted("Android"):
        android = os.path.join(ROOT, "build", "sandboxes", "android-x86_64")
        subprocess.run([sys.executable, os.path.join(tools, "android_image.py"), "--arch", "x86_64",
                        android], check=True, stdout=subprocess.DEVNULL)
        apps[("Android", I.APPS + "/Android")] += [(os.path.join(android, f), f)
                                                  for f in ("system.img", "vendor.img", "fdroid.apk")]
    else:
        apps.pop(("Android", I.APPS + "/Android"), None)

    for folder, into in sorted(apps):
        add(app_facts(folder, into), folder, apps[(folder, into)])

    if webkit:
        add(webkit_facts(), "WebKit", webkit)

    if media:
        add(media_facts(), "Media", media)

    if ntfs:
        add(ntfs_facts(), "NTFS", ntfs)

    if llm:
        add(llm_facts(), "LLM", llm)

    dev = [(p.split(":", 1)[0], p.split(":", 1)[1][len("/Home/Developer/"):])
           for p in I.developer(arch)]
    add(dict(common, into="/Home/Developer", **DEVELOPER), "Developer", dev)

    # For a PC, as every package here is: the M700 runs it (`docs/sandboxes.md`
    # X3), on the kernel built here, which Android needs (`docs/android.md` A4).
    if wanted("alpine"):
        if not os.path.exists(os.path.join(ROOT, "build", "linux", "x86_64", "Image")):
            subprocess.run([sys.executable, os.path.join(tools, "linuxkernel.py"), "--arch", "x86_64"],
                           check=True)

        alpine = os.path.join(ROOT, "build", "sandboxes", "alpine-x86_64")
        subprocess.run([sys.executable, os.path.join(tools, "alpine.py"), "--arch", "x86_64",
                        "--kernel", "kosmos", alpine], check=True, stdout=subprocess.DEVNULL)
        add(dict(common, into="/Home/Sandboxes/Images/alpine", **ALPINE), "alpine",
                         [(os.path.join(alpine, f), f) for f in ("Image", "initramfs", "modloop")])


    # A bundle holds its manifest alone (`docs/packages.md` P8).
    made += [make(facts, facts["title"], []) for facts in bundles({f["name"] for f in made})]
    write_index(made, os.path.join(OUT, "index.txt"))

    # Essentials on their own, for a release to carry beside the system.
    essentials = next((f for f in made if f["name"] == ESSENTIALS), None)

    if essentials:
        os.makedirs(os.path.join(OUT, ESSENTIALS), exist_ok=True)
        inside = [ESSENTIALS] + essentials["depends"].split()
        write_index([f for f in made if f["name"] in inside], os.path.join(OUT, ESSENTIALS, "index.txt"))

    for facts in made:
        print("packages: %-10s %8d KB  %s" % (facts["name"], facts["zip"] // 1024, facts["into"]))

    print("packages: %d in %s, %s %s, protocols %s"
          % (len(made), OUT, common["version"], common["build"], common["protocols"]))

    missing = sorted(set(only or ()) - {facts["name"] for facts in made})

    if missing:
        raise SystemExit("packages: nothing is called " + ", ".join(missing))

    return [facts["name"] for facts in made]


def main():
    global OUT

    # `--essentials ZIP`: the Essentials alone, packed for a stick
    # (`tools/stickupdate.py`).
    if sys.argv[1:2] == ["--essentials"]:
        with open(os.path.join(ROOT, "user", "lib", "packages.lua"), encoding="utf-8") as f:
            only = re.search(r'name = "%s".*?brings = "([^"]+)"' % ESSENTIALS, f.read(), re.S).group(1).split()

        OUT = scratch.directory("essentials-packed")
        build(None, only)
        pack_essentials(OUT, sys.argv[2])
        shutil.rmtree(OUT)
        return 0

    home = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Kosmos/home")
    build(home if os.path.isdir(home) else None)
    return 0


if __name__ == "__main__":
    sys.exit(main())
