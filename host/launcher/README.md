<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos Launcher, for the Mac

A Mac application that downloads Kosmos, tells you when there is a new
version, keeps each machine's settings, and starts it under QEMU. The design
is `docs/hostlauncher.md`, and the window is drawn in `docs/hostlauncher.html`.

It is SwiftUI, in a Swift package with no Xcode project, and it is built
outside `make`, so the gate never sees it.

## What to install first

QEMU, which the launcher does not carry. With Homebrew, in Terminal:

```
brew install qemu
```

If Homebrew is not on the Mac either, install it first, with the line on
https://brew.sh:

```
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

The launcher finds QEMU in `/opt/homebrew/bin` (Apple silicon),
`/usr/local/bin` (an Intel Mac), `/opt/local/bin` (MacPorts) or on `PATH`, and
needs version 8.0 or newer. When it is missing, the window shows these lines
with a Check Again button.

## Opening it the first time

The launcher is not signed with an Apple Developer ID, so macOS will not open
it with a double-click the first time. On macOS 14 and 15:

1. Unzip `Kosmos-Launcher-<version>.zip` and move `Kosmos Launcher` to
   Applications.
2. Double-click it. macOS says it cannot check it for malicious software;
   choose Done (or OK).
3. Open System Settings, then Privacy & Security, and scroll down to
   Security. Next to "Kosmos Launcher was blocked", choose Open Anyway, and
   confirm with your password.
4. Choose Open in the window that follows.

After that it opens like any other application. On macOS 14 you can also
Control-click it in the Finder and choose Open, then Open again.

It runs on Apple silicon and Intel Macs, macOS 14 or newer. A machine is ARM
or x86-64, chosen when it is made. On Apple silicon an ARM machine runs on
the Mac's own cores under HVF, when the release carries an ARM build; an
x86-64 machine runs emulated there, slower than the machine and fast enough
to use. On an Intel Mac it is the other way round. ARM machines need
`qemu-system-aarch64`, which Homebrew's `qemu` installs beside
`qemu-system-x86_64`.

## Where it keeps things

| | |
|---|---|
| Machines | `~/Library/Application Support/Kosmos Launcher/Machines/<name>/`, or the folder chosen on the first run |
| A machine | `machine.json`, `kernel.bin`, `kernel.previous` after an update, `home.img`, `screen.png` |

`kernel.bin` is the name for both architectures, though an ARM machine's is
an ELF: QEMU's `-kernel` reads either, and one name keeps the store, updates
and Go Back the same for both.
| Downloads | `~/Library/Caches/Kosmos Launcher/<tag>/` |
| Logs | `~/Library/Logs/Kosmos Launcher/<machine>/<date>.log`, the QEMU command line at the top |

`home.img` is written sparse: 0.12.185's 2.2 GB disk takes about 1 GB here.

## Building it

From the repository's top:

```
cd host/launcher
swift build --build-path ../../build/hostlauncher/swift
swift test  --build-path ../../build/hostlauncher/swift
cd ../..
sh host/launcher/Scripts/bundle.sh
open "build/hostlauncher/Kosmos Launcher.app"
```

`bundle.sh` builds for both arm64 and x86_64 in one binary, makes the
`.app` with its icon and `Info.plist` (`LSMinimumSystemVersion` 14.0), signs
it ad hoc, and zips it as `build/hostlauncher/Kosmos-Launcher-<version>.zip`
with `ditto`. The version is `Launcher.version` in
`Sources/LauncherCore/Version.swift`, and the About window shows it.

## The two halves

- `Sources/LauncherCore`: no window code. The QEMU command line from a
  machine's settings (`QEMUCommand`), finding QEMU (`QEMULocator`), the
  newest release from GitHub's API (`Releases`), downloads with resume and
  sums (`Download`, `Fetch`), the machines on disk (`Store`), QMP (`QMPClient`)
  and a running machine (`MachineRun`). A Windows version follows these.
- `Sources/KosmosLauncher`: the SwiftUI window over it.

The tests hold the command line to `run-kosmos-x86.sh`, and an ARM
machine's to `run-kosmos-arm.sh`, by running the script
itself against a QEMU that only writes down its arguments, and test
downloads against a local server: a file cut short, a server that ignores
the range, a pause, a file whose sum is wrong.

## From the terminal

The same binary answers a few words, through the same core:

```
L="build/hostlauncher/Kosmos Launcher.app/Contents/MacOS/Kosmos Launcher"
"$L" --self-test           # QEMU found, this Mac, the default command line
"$L" --check               # the newest release and its files
"$L" --list                # the machines
"$L" --new NAME            # download the newest release and make a machine
"$L" --new NAME --arch aarch64   # the same, ARM (x86_64 for x86-64)
"$L" --command NAME        # its QEMU command line
"$L" --start NAME 90       # start, take its picture after 90 s, Stop
"$L" --update NAME         # the newest kernel into it, /Home kept
"$L" --go-back NAME        # the kernel before the update
"$L" --snapshot FOLDER     # the window and its sheets as PNGs
```

`KOSMOS_LAUNCHER_ROOT=<folder>` keeps machines, downloads and logs under that
folder, for trying it without touching your own machines.
