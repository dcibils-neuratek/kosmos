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
# The tutorials the book links to, where a running Kosmos shows them.
rsync -a docs/ide-tutorial/ "$out/ide/"
rsync -a docs/cafesa3d-tutorial/ "$out/cafesa3d/"
# The phone mockup, as one file at /phone/.
python3 tools/mobilebundle.py
mkdir -p "$out/phone"
cp build/mobile/kosmos-phone.html "$out/phone/index.html"
touch "$out/.nojekyll"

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

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"
git push -q --force "$url" gh-pages
# Pages built nothing on its own after its source was switched to this
# branch (1 December 2026), so a build is asked for every time.
gh api -X POST repos/dcibils-neuratek/kosmos/pages/builds --silent || true
echo "site_publish: pushed $(du -sh . | cut -f1) to gh-pages"
