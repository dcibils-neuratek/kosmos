#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
# The package server, started if nothing is listening on its port.
#
#   bash tools/packages_up.sh [port]      47701 by default
#
# `make netboot` runs this, so a machine booted from this Mac finds the
# packages it asks for (`docs/packages.md` P6). On 27 November 2026 the
# M700 booted while nothing served them, asked once, and kept a JetSki made
# for other protocols for the whole boot. Left running in the background,
# its words in build/packages-serve.log; no password, a port above 1024.

port="${1:-47701}"

if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "packages: already served on port $port"
    exit 0
fi

mkdir -p build
nohup python3 tools/packages_serve.py "$port" >build/packages-serve.log 2>&1 &
sleep 1

if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "packages: serving build/packages on port $port (pid $!), log in build/packages-serve.log"
else
    echo "packages: the server did not start - build/packages-serve.log says:"
    cat build/packages-serve.log
    exit 1
fi
