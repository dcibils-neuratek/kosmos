#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
# Windows' session inside its sandbox (docs/windows.md W2), run by cage:
# drive C: made the first time, Kosmos's Downloads as D:, and Wine's
# desktop at the size of the sandbox's screen.

# Said on the console too, which the window reads: cage's own output goes
# to a log.
say() { echo "windows: $1"; echo "windows: $1" > /dev/console 2>/dev/null; }

export WINEPREFIX=/root/.wine WINEDEBUG=-all
# No Mono or Gecko asked for at the first run: their dialogs would stop it.
export WINEDLLOVERRIDES="mscoree,mshtml="

if [ ! -d "$WINEPREFIX/drive_c" ]; then
    say "making C:"
    wineboot -i
    wineserver -w
    say "C: made"
fi

ln -sfn /root/Downloads "$WINEPREFIX/dosdevices/d:"

# The desktop with Wine's taskbar and Start menu.
wine reg add 'HKCU\Software\Wine\Explorer\Desktops\Kosmos' /v EnableShell /t REG_DWORD /d 1 /f >/dev/null 2>&1

# The screen's size, from its connector's preferred mode.
mode() {
    for c in /sys/class/drm/card0-*; do
        m=$(head -n 1 "$c/modes" 2>/dev/null)
        [ -n "$m" ] && echo "$m" && return
    done
    echo 1024x768
}

# The agent (docs/windows.md 2.4): each request the window leaves in the
# control folder, a line in a .req file, done and answered beside it in a
# .ans file. "run PATH" starts a program, or an installer by msiexec.
# Copies the window made more than a day ago are taken away first.
agent() {
    c=/kosmos/control
    find "$c" -maxdepth 1 -type f -name '*-*.*' ! -name '*.req' ! -name '*.ans' -mtime +1 -delete 2>/dev/null
    while sleep 1; do
        for req in "$c"/*.req; do
            [ -e "$req" ] || continue
            n=${req%.req}
            line=$(cat "$req")
            rm -f "$req"
            case "$line" in
                "run "*)
                    path=${line#run }
                    if [ ! -f "$path" ]; then
                        answer="failed: $path is not there"
                    else
                        case "$path" in
                            *.msi|*.MSI) wine msiexec /i "$path" >/dev/null 2>&1 & ;;
                            *) (cd "${path%/*}" && wine start /unix "$path") >/dev/null 2>&1 & ;;
                        esac
                        say "running $path"
                        answer=ok
                    fi ;;
                *) answer="failed: not understood: $line" ;;
            esac
            echo "$answer" > "$n.tmp" && mv "$n.tmp" "$n.ans"
        done
    done
}

agent &

# Wine's desktop, at the window's size when it starts. It keeps that size
# when the window changes: starting it again would close the programs on
# it, and asking for it again at a new size does nothing (roadmap).
size=$(mode)
say "desktop $size"
exec wine explorer /desktop=Kosmos,"$size"
