<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->

# Kosmos Launcher for Windows

Kosmos Launcher downloads Kosmos, tells you when a new version is out, and
starts Kosmos in QEMU on your PC. Each machine keeps its own `/Home`
disk. This is the Windows version of the Mac launcher in `host/launcher/`.
It is version 0.1.0 and needs 64-bit Windows 10 or 11.

## Running it

1. **Install QEMU.** The launcher does not include QEMU; it uses the copy
   installed on your PC. Open Terminal and type:

   ```
   winget install SoftwareFreedomConservancy.QEMU
   ```

   You can also download the newest `qemu-w64-setup` file from
   <https://qemu.weilnetz.de/w64/> and run it. Both put QEMU in
   `C:\Program Files\qemu`, and the launcher looks there first. You don't
   need to add it to PATH. The launcher also finds QEMU on PATH, in Scoop
   and in Chocolatey. It needs QEMU 8.0 or newer.

2. **Unzip** `Kosmos-Launcher-Windows-0.1.0.zip` anywhere, for example in
   your Documents folder, and open `Kosmos Launcher.exe` in the folder.
   It is one file and needs nothing else installed.

3. **Get past SmartScreen.** The launcher is not signed, so the first time
   Windows says "Windows protected your PC". Choose **More info**, then
   **Run anyway**. Windows remembers that choice for this copy.

4. Choose a folder for your machines (the default is fine), then **New
   machine**. The launcher downloads the newest Kosmos release from GitHub,
   checks every file against the release's SHA256SUMS, and makes the
   machine's disk. Then choose **Start**.

## Making it faster: Windows Hypervisor Platform

Without Windows Hypervisor Platform, QEMU emulates every instruction. Kosmos
still runs that way, only more slowly. With it turned on, QEMU uses the
processor directly (WHPX), and the launcher does that by itself when it can.
To turn it on:

1. Open Start, type **Turn Windows features on or off**, and open it.
2. Tick **Windows Hypervisor Platform**, then choose **OK**.
3. Restart the computer.

If WHPX does not start for a machine, the launcher starts it again emulated
and says so in the window. To always emulate, open the machine's
**Settings**, choose **Advanced**, and set **Runs on** to **Emulation
always**. Kosmos has not been tried under WHPX yet, so if a machine
misbehaves, emulation is the first thing to try.

## Where things are kept

- Machines: `%LOCALAPPDATA%\Kosmos Launcher\Machines`, one folder each,
  unless you chose another folder. Each folder has `machine.json`, the
  system (`kernel.bin`), the disk (`home.img`, a sparse file: it only
  takes the space Kosmos has written) and the last screen picture.
- Logs: `%LOCALAPPDATA%\Kosmos Launcher\Logs\<machine>\`, one per run.
  **Open the log folder** under a machine opens it.
- The launcher's own choices: `%APPDATA%\Kosmos Launcher\launcher.json`.

**Move to Recycle Bin** puts a machine's folder in the Recycle Bin, so you
can get it back from there.

## From a terminal

`Kosmos Launcher.exe` also takes a few words, so you can see in one go what
the window would find. It is a window program, so in PowerShell pipe it to
`Write-Output` to see what it prints:

```
& '.\Kosmos Launcher.exe' --self-test | Write-Output
& '.\Kosmos Launcher.exe' --check | Write-Output
& '.\Kosmos Launcher.exe' --list | Write-Output
& '.\Kosmos Launcher.exe' --command Everyday | Write-Output
```

`--self-test` prints this PC, whether Windows Hypervisor Platform is on, where
it looked for QEMU and what it found, and the command a new machine would
run. `--check` asks GitHub for the newest release. `--list` prints the
machines, and `--command` prints the QEMU command line for one machine. All
of them also write what they printed to
`%LOCALAPPDATA%\Kosmos Launcher\cli.txt`.

If `KOSMOS_LAUNCHER_ROOT` is set, the launcher keeps everything under that
folder and leaves your own machines alone.

## Building it (on the Mac)

The launcher is C# on .NET 8 with WPF, and it builds on the Mac. Everything
it makes goes under `build/hostlauncher-win/`, the .NET SDK included, which
`Scripts/env.sh` fetches the first time:

```
sh host/launcher-windows/Scripts/publish.sh     # the zip
cd host/launcher-windows
repo=$(cd ../.. && pwd); . Scripts/env.sh
dotnet test LauncherCore.Tests/LauncherCore.Tests.csproj
```

- `LauncherCore/` is everything that is not the window: the QEMU command
  line, finding QEMU, releases, downloads, the machines and running them.
  It is plain .NET, so its tests run on the Mac.
- `KosmosLauncher/` is the WPF window, and it only runs on Windows.
- `Scripts/fixtures.sh` builds the Mac launcher's own core and records the
  command lines it makes. The tests hold this one to them, with only the
  Windows differences: WHPX for HVF, gtk for cocoa, dsound for coreaudio,
  and QMP on a local TCP port for a Unix socket.
