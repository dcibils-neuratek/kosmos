#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# The website on GitHub Pages: `website/` with the HTML book copied in as
# `website/README.md` describes, put on the `gh-pages` branch as one commit
# that replaces whatever was there. Pages serves that branch, at
# https://dcibils-neuratek.github.io/kosmos/ - `main` is not touched, so the
# site can go up without a push of the system.
#
#   sh tools/site_publish.sh            build it and push it
#   sh tools/site_publish.sh --dry      build it only, and say where
#
# What it serves is the working tree's website, so it is shown to Diego
# first (`python3 -m http.server 8777 -d website`).

set -e
cd "$(dirname "$0")/.."

out=build/site
rm -rf "$out"
mkdir -p "$out"
rsync -a --exclude README.md website/ "$out/"
rsync -a --delete --exclude '*.md' book/ "$out/book/"
cp run-kosmos-x86.ps1 "$out/"
# The phone mockup, as one file at /phone/.
python3 tools/mobilebundle.py
mkdir -p "$out/phone"
cp build/mobile/kosmos-phone.html "$out/phone/index.html"
touch "$out/.nojekyll"

# `RELEASE=0.12.185 sh tools/site_publish.sh`: the downloads pointed at an
# earlier release than the pages were written for, as the first copy was.
# That release had no stick and no run-kosmos-x86.ps1, so the Windows steps
# fetch the script from the site and the stick's step says it is coming.
if [ -n "$RELEASE" ]; then
    python3 - "$out" "$RELEASE" <<'PY'
import glob, os, re, sys
out, rel = sys.argv[1], sys.argv[2]
# The version the pages were written for, from their own footer.
ver = re.search(r"Written for Kosmos ([0-9.]+)\.", open(os.path.join(out, "index.html")).read()).group(1)
base = "https://github.com/dcibils-neuratek/kosmos/releases/download/v" + ver
stick = base + "/kosmos-usb-" + ver + ".img.gz"
site = "https://dcibils-neuratek.github.io/kosmos/run-kosmos-x86.ps1"
for p in glob.glob(os.path.join(out, "*.html")):
    s = open(p).read()
    s = s.replace('"kosmos-%s-home.img.gz", "run-kosmos-x86.ps1", "SHA256SUMS") { curl.exe -LO "%s/$f" }' % (ver, base),
                  '"kosmos-%s-home.img.gz", "SHA256SUMS") { curl.exe -LO "%s/$f" }; curl.exe -LO %s' % (ver, base, site))
    s = s.replace('"kosmos-%s-home.img.gz", "run-kosmos-x86.ps1", "SHA256SUMS") {\n  curl.exe -LO "%s/$f"\n}' % (ver, base),
                  '"kosmos-%s-home.img.gz", "SHA256SUMS") {\n  curl.exe -LO "%s/$f"\n}\ncurl.exe -LO %s' % (ver, base, site))
    s = s.replace('<p class="step-text"><a class="btn" href="%s">kosmos-usb-%s.img.gz</a></p>' % (stick, ver),
                  '<p class="step-text">The ready-made stick comes with the next release, very soon. Until then, a stick can be <a href="install.html#source">built from the source</a> on a Mac.</p>')
    s = s.replace('<li>Download the stick\'s image, <a href="%s">kosmos-usb-%s.img.gz</a>.</li>' % (stick, ver),
                  '<li>Download the stick\'s image. The ready-made one comes with the next release, very soon; until then, build one from the source, as below.</li>')
    open(p, "w").write(s.replace(ver, rel))
PY
fi

if [ "$1" = "--dry" ]; then
    echo "site_publish: built in $out, not pushed"
    exit 0
fi

url=$(git remote get-url origin)
version=$(cat VERSION)
cd "$out"
git init -q -b gh-pages
git add -A
git -c user.name="$(git -C ../.. log -1 --format=%an)" \
    -c user.email="$(git -C ../.. log -1 --format=%ae)" \
    commit -q -m "The website, written for Kosmos $version

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git push -q --force "$url" gh-pages
# Pages built nothing on its own after its source was switched to this
# branch (1 December 2026), so a build is asked for every time.
gh api -X POST repos/dcibils-neuratek/kosmos/pages/builds --silent || true
echo "site_publish: pushed $(du -sh . | cut -f1) to gh-pages"
