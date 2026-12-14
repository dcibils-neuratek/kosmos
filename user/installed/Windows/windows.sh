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

# The folders given in Windows Settings, a drive each from E:; a letter
# whose folder was taken away goes with it.
for l in e f g h; do
    if [ -d "/kosmos/drives/$l" ]; then
        ln -sfn "/kosmos/drives/$l" "$WINEPREFIX/dosdevices/$l:"
    else
        case "$(readlink "$WINEPREFIX/dosdevices/$l:")" in
            /kosmos/drives/*) rm -f "$WINEPREFIX/dosdevices/$l:" ;;
        esac
    fi
done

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

# The programs installed (docs/windows.md W4): every shortcut in Windows'
# Start menu but uninstallers, with the folder and the icon Wine's menu
# builder takes out of it, asked of it once per shortcut. They are written
# to the control folder only when the menu changed: programs.txt, a line
# each of an ID, a name, the shortcut's path and the program's folder
# between tabs, put in place whole, and each icon as programs/ID.png.
APPS=/root/.local/share/applications/wine/Programs
ICONS=/root/.local/share/icons/hicolor
MENUS="$WINEPREFIX/drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs
$WINEPREFIX/drive_c/users/root/AppData/Roaming/Microsoft/Windows/Start Menu/Programs"
listed=
programs() {
    out=/kosmos/control/programs
    now=$(echo "$MENUS" | while IFS= read -r m; do ls -lR "$m" 2>/dev/null; done | md5sum)
    [ "$now" = "$listed" ] && return
    listed=$now
    mkdir -p "$out"
    echo "$MENUS" | while IFS= read -r m; do
        find "$m" -name '*.lnk' 2>/dev/null | while IFS= read -r lnk; do
            rel=${lnk#$m/}
            name=$(basename "$rel" .lnk)
            case "$name" in Uninstall*) continue ;; esac
            desktop="$APPS/${rel%.lnk}.desktop"
            [ -f "$desktop" ] || wine winemenubuilder -w "$(winepath -w "$lnk")" >/dev/null 2>&1
            id=$(echo "${rel%.lnk}" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-//; s/-$//')
            dir=$(sed -n 's/^Path=//p' "$desktop" 2>/dev/null | head -n 1)
            # The menu builder writes no Path= for some shortcuts; the
            # target's own folder is the first file path in the .lnk.
            [ -n "$dir" ] || dir=$(tr -c 'A-Za-z0-9:\\ ._()+,&-' '\n' < "$lnk" | grep -m 1 -E '^[A-Za-z]:\\[^\\]' | sed 's/\\[^\\]*$//; s/^\(.:\)$/\1\\/')
            printf '%s\t%s\t%s\t%s\n' "$id" "$name" "$lnk" "$dir"
            icon=$(sed -n 's/^Icon=//p' "$desktop" 2>/dev/null | head -n 1)
            for size in 48x48 256x256 64x64 32x32; do
                [ -n "$icon" ] && [ -f "$ICONS/$size/apps/$icon.png" ] &&
                    cp "$ICONS/$size/apps/$icon.png" "$out/$id.png" && break
            done
        done
    done > "$out.tmp" || return
    # The shared folder refuses a rename over a file, so the old list goes
    # first; while it is missing the window keeps the launchers it has.
    rm -f "$out.txt" && mv "$out.tmp" "$out.txt"
    say "programs listed"
}

# Runs a Windows command on the Kosmos desktop. On a desktop of its own,
# cage would stretch it over the screen and the pointer would miss its
# buttons.
desk() { wine explorer /desktop=Kosmos,"$size" "$@"; }

# The agent (docs/windows.md 2.4): each request the window leaves in the
# control folder, a line in a .req file, done and answered beside it in a
# .ans file. "run PATH" starts a program, or an installer by msiexec;
# "open ID" a program listed in the control folder, and "remove ID" runs
# that program's own uninstaller.
# Copies the window made more than a day ago are taken away first.
agent() {
    c=/kosmos/control
    find "$c" -maxdepth 1 -type f -name '*-*.*' ! -name '*.req' ! -name '*.ans' -mtime +1 -delete 2>/dev/null
    i=0
    while sleep 1; do
        i=$((i + 1))
        [ $((i % 5)) = 1 ] && programs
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
                            *.msi|*.MSI) desk msiexec /i "$path" >/dev/null 2>&1 & ;;
                            *) (cd "${path%/*}" && desk start /unix "$path") >/dev/null 2>&1 & ;;
                        esac
                        say "running $path"
                        answer=ok
                    fi ;;
                "open "*)
                    lnk=$(awk -F '\t' -v id="${line#open }" '$1 == id { print $3 }' "$c/programs.txt" 2>/dev/null)
                    if [ -f "$lnk" ]; then
                        desk start /unix "$lnk" >/dev/null 2>&1 &
                        say "opening $lnk"
                        answer=ok
                    else
                        answer="failed: ${line#open } is not installed"
                    fi ;;
                "remove "*)
                    # The uninstaller entry whose name holds the shortcut's
                    # Start menu folder, or else its own name.
                    lnk=$(awk -F '\t' -v id="${line#remove }" '$1 == id { print $3 }' "$c/programs.txt" 2>/dev/null)
                    name=$(basename "$lnk" .lnk)
                    group=$(basename "$(dirname "$lnk")")
                    case "$group" in Programs) group=$name ;; esac
                    # The uninstaller lists on stderr, "KEY|||NAME" a line.
                    list=$(wine uninstaller --list 2>&1 | grep -F '|||')
                    entry=$(echo "$list" | grep -i -F "|||$group" | head -n 1)
                    [ -n "$entry" ] || entry=$(echo "$list" | grep -i -F "|||$name" | head -n 1)
                    if [ -z "$lnk" ]; then
                        answer="failed: ${line#remove } is not installed"
                    elif [ -z "$entry" ]; then
                        answer="failed: Windows lists no uninstaller for $name"
                    else
                        desk uninstaller --remove "${entry%%|||*}" >/dev/null 2>&1 &
                        say "removing ${entry#*|||}"
                        answer=ok
                    fi ;;
                *) answer="failed: not understood: $line" ;;
            esac
            echo "$answer" > "$n.tmp" && mv "$n.tmp" "$n.ans"
        done
    done
}

size=$(mode)
agent &

# Wine's desktop, at the window's size when it starts. It keeps that size
# when the window changes (roadmap).
say "desktop $size"
exec wine explorer /desktop=Kosmos,"$size"
