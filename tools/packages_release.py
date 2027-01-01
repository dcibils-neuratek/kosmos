#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The packages released for everyone, with their index signed.

    python3 tools/packages_release.py --new-key           makes the signing key, once
    python3 tools/packages_release.py [--arch aarch64] doom jsc ...    makes those packages, and signs

The files go to build/packages-release, and the `gh` command that puts them
on GitHub is printed for a person to run. The release is named after the
processor and the protocols, which is the address `packages.lua` asks.

The key is kept outside the repository, in ~/.config/kosmos/packages.key or
where KOSMOS_PACKAGES_KEY says. Its public half goes in `packages.KEY` in
`user/lib/packages.lua`, and nothing is made when the two disagree.

No package takes a file from ~/Kosmos/home: a person's games and pictures
stay out of what is released.
"""

import os
import re
import secrets
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import packages as P                                          # noqa: E402

KEY = os.environ.get("KOSMOS_PACKAGES_KEY", os.path.expanduser("~/.config/kosmos/packages.key"))
SIGNFILE = os.path.join(P.ROOT, "build", "host", "signfile")
LIBRARY = os.path.join(P.ROOT, "user", "lib", "packages.lua")


def signfile(*args):
    subprocess.run(["make", "--no-print-directory", "build/host/signfile"], cwd=P.ROOT, check=True,
                   stdout=subprocess.DEVNULL)
    return subprocess.run([SIGNFILE, *args], check=True, capture_output=True, text=True).stdout.strip()


def new_key():
    if os.path.exists(KEY):
        print("There is a key at %s already. It is left as it is." % KEY)
        return 1

    os.makedirs(os.path.dirname(KEY), exist_ok=True)

    with os.fdopen(os.open(KEY, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
        f.write(secrets.token_hex(32) + "\n")

    print("The key is at %s. Keep a copy somewhere safe, and never in the repository." % KEY)
    print('Put this in user/lib/packages.lua:\n\n    packages.KEY = "%s"' % signfile("public", KEY))
    return 0


def known_key():
    """The public half Kosmos carries."""
    with open(LIBRARY) as f:
        return re.search(r'^packages\.KEY = "(\w*)"', f.read(), re.M).group(1)


def main():
    names, arch = sys.argv[1:], "x86_64"

    if names[:1] == ["--arch"] and names[1:2] in (["x86_64"], ["aarch64"]):
        arch, names = names[1], names[2:]

    if names == ["--new-key"]:
        return new_key()

    if not names:
        print(__doc__)
        return 2

    if not os.path.exists(KEY):
        print("No key at %s: run this with --new-key first." % KEY)
        return 1

    if known_key() != signfile("public", KEY):
        print("packages.KEY in user/lib/packages.lua is not this key's public half.")
        return 1

    P.OUT = os.path.join(P.ROOT, "build", "packages-release", arch)
    names = P.build(None, names, arch)

    # Essentials travel with a release too, under a list of their own.
    for folder in (P.OUT, os.path.join(P.OUT, P.ESSENTIALS)):
        index = os.path.join(folder, "index.txt")

        if os.path.exists(index):
            with open(index + ".new", "w") as f:
                f.write(signfile("sign", KEY, index) + "\n")
            os.replace(index + ".new", os.path.join(folder, "index.sig"))

    print("\nTo put them on GitHub:\n\n    gh release create packages-%s-%s --latest=false "
          "--title 'Packages for Kosmos %s' --notes 'Packages installed from the Packages window.' "
          "%s" % (arch, P.stamp(), P.version(),
                  " ".join("build/packages-release/" + arch + "/" + n
                           for n in ["index.txt", "index.sig"] + [m + ".zip" for m in names])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
