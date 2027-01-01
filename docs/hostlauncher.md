<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos Launcher, for Mac and Windows

Diego, 2 December 2026: "how hard is to build a simple mac os app that acts
as a downloader and launcher of kosmos? so it keeps the kosmos updated,
tells the user when there is a new version, can choose parameteres to
launch kosmos like hard disk space, memory, resolution, devices, etc. we
might need to build a windows version as well".

This page answers how hard, and designs the application for Diego to agree.
**His answers, 2 December 2026**: the name is Kosmos Launcher; the machine
list shows a picture of each machine's screen, taken by QEMU when it last
stopped; a new version waits for him, downloaded only when he says, as
drawn; on an Apple-silicon Mac the settings say plainly that Kosmos runs
emulated there, "until we have a native arm build"; and QEMU is never
bundled - "it might identify if its installed, if not give the instructions
on how to download it for the local computer. not necessary to bundle it".
Then "do the mac version first" (decision 9), and "once done push it to
the repo and releases so i can download it on my imac and try it". With
that, the main session chose **SwiftUI** for decision 2: the Mac comes
first, this Mac has Swift and no Rust, and the core - settings to a QEMU
command line, finding QEMU, releases and downloads - is plain Swift with
no window in it, so a Windows version can follow its shapes. Unsigned
while it is tried (decision 4 as recommended), a universal binary in a
zip on a GitHub release of its own. Built as Kosmos Launcher 0.1.0 and
released as `launcher-v0.1.0` the same day; on Diego's iMac, "the launcher
works perfectly!". Then "yes do the windows version": C# on .NET 8 and
WPF in `host/launcher-windows/`, the same core's shapes, QEMU the person's
own, WHPX when Windows Hypervisor Platform is on; first tried on the T14
under Windows 11 Pro. Released as `launcher-windows-v0.1.0`, not latest.
**"Until we have a native arm build" was met the same day**: from 0.12.208
Kosmos's AArch64 build boots under `-accel hvf` on Apple silicon
(`testing.md` 18.1114), and Kosmos Launcher 0.2.0 makes ARM machines that
run on the Mac's own cores (H11, below). The mockup is `docs/hostlauncher.html` and the diagram is
`docs/hostlauncher-architecture.png`, drawn from
`docs/hostlauncher-architecture.html`.

**The files are called `hostlauncher`** because `docs/launcher.html` is
already taken: it is Astra's launcher pad, drawn on 7 October. The
application itself can still be called Kosmos Launcher (decision 1).

**This is a host application.** It runs on macOS or Windows, beside QEMU,
and it is not a Kosmos app. CLAUDE.md's rule that an app is designed
before it is written is followed anyway: feature set, mockup, architecture
and diagram.

---

## How hard

**The application itself is small.** It reads one GitHub API address,
downloads four files, checks their sums, keeps a settings file per machine
and turns those settings into a QEMU command line. `run-kosmos-x86.sh` and
`get-and-run-kosmos.sh` already do most of it in about 250 lines of shell
between them. A window around that is a few thousand lines, and roughly
four to six working sessions for the Mac version, built the way Kosmos
applications are built: a step at a time, each one checked.

**The hard part is shipping it to somebody else's computer**, and almost
none of that is code:

- **QEMU has to be on the machine.** Using the person's Homebrew QEMU is
  free and works today, but it asks them to install Homebrew first.
  Putting QEMU inside the application is what makes it one download. On
  macOS that means building QEMU and its libraries (glib, pixman and about
  thirty others) as frameworks inside the bundle and signing every one.
  UTM does exactly this and is the model to copy; it is still the largest
  single piece of work here, a week or more on its own, and has to be done
  again for each QEMU version.
- **Signing.** An unsigned Mac application downloaded from the web is
  blocked by Gatekeeper. Since macOS 15 the person has to go to System
  Settings, Privacy and Security, and allow it there. A signed and
  notarised one opens normally. That needs an Apple Developer account
  (99 dollars a year), a Developer ID certificate, the hardened runtime,
  and `notarytool` in the release steps. If QEMU is bundled it is signed
  too, with the hypervisor entitlement if it will ever use HVF.
- **Windows** is the same story with different names. An unsigned
  installer gets SmartScreen's "Windows protected your PC" until enough
  people have run it. A code-signing certificate costs a few hundred
  dollars a year (prices not checked). Bundling QEMU is easier there: the
  Windows builds QEMU's site points to are a folder of programs and DLLs
  that can be carried as they are.
- **Speed depends on the machine, and on Apple silicon it is slow.** The
  release is x86-64. On an Apple-silicon Mac it runs under TCG, QEMU's
  emulator, because HVF only accelerates a guest of the Mac's own
  processor. It is usable, as the 0.12.185 release notes say, and it is not
  fast. The fast path on those Macs is an AArch64 release under HVF, and
  when this was written no Kosmos kernel booted under HVF on this Mac with
  QEMU 11.1.1. From 0.12.208 one does (`testing.md` 18.1114), and the
  launcher's ARM machines use it (H11). On an Intel Mac, HVF should
  accelerate the x86-64 build; on a Windows PC, WHPX should. **Neither has
  been tried with Kosmos** (not checked), and no document records a run
  under KVM either (`make KVM=1 x86`).
- **Keeping the person's `/Home` across updates.** The kernel file can be
  replaced freely. `/Home` holds the person's files and also JetSki, Music,
  Video and Flight, each of which carries its own copy of the runtime and
  is refused by a newer system whose protocol stamp differs
  (`docs/packages.md`, *The stamp*). Kosmos already has the answer in P5:
  at boot, `systemapps` reinstalls every installed package whose files
  differ, from the package server the boot names. The launcher can be that
  server, over QEMU's user network at `10.0.2.2`, exactly as
  `tools/run_packages.py` does in the gate. It needs each release to
  publish its packages, which it does not do today.
- **Growing a disk.** Making the image file larger is one call. Making the
  filesystem use the new space is `docs/diskfs.md` G2, which was designed
  and set aside on 8 October and is not built. Until it is, a disk's size
  is chosen when the machine is made.
- **Licences are bookkeeping.** QEMU is GPLv2. Shipping it means shipping
  its licence text and saying where its source is, and the About window
  says so. Nothing else changes (CLAUDE.md, *Licence*).

**My estimate, in plain numbers:**

| Version | Using the person's QEMU, unsigned | Signed, with QEMU inside |
|---|---|---|
| Mac | 4 to 6 sessions | add 1 to 2 weeks, plus the developer account |
| Windows, after the Mac | 2 to 3 sessions on one codebase; 6 or more on a second one | add a few days, plus a certificate |

**The risk** is mostly outside the code: what QEMU and Gatekeeper do on a
machine we do not have, and how Kosmos behaves under HVF on Intel and WHPX
on Windows, which nobody has tried.

---

## What a person can do with it

1. **Get Kosmos** on first start: it asks where to keep machines, finds or
   installs QEMU, downloads the newest release with a progress bar, checks
   every file's SHA-256, and makes a first machine.
2. **Be told of a new version.** It asks GitHub for the newest release when
   it starts and once a day while it is open, and shows the version, its
   date, the release notes and the download size. Nothing is downloaded
   until the person says so.
3. **Update a machine**: the new kernel replaces the old one, `/Home` is
   kept, and the installed applications on it are brought up to date at
   its next boot (P5, above). The old kernel is kept until the new one has
   booted once, so going back is one click.
4. **Have several machines**, each with its own `/Home` disk and its own
   settings: one for everyday use and a fresh one for trying a release,
   say. Duplicate, rename, and delete (to the Trash or Recycle Bin, never
   permanently from the launcher).
5. **Choose a machine's settings**:
   - memory (4 GB by default, as `run-kosmos-x86.sh` uses), and a warning
     past what the computer has;
   - processors (`-smp`, 4 by default);
   - screen size, any of 640x480 to 7680x4320 (`opt/kosmos/fb`,
     `hal/fwcfg/fbpixels.c`), and whether the window scales or opens
     full screen;
   - the display device: ramfb, as the release uses, or virtio-gpu, which
     gives Kosmos a hardware pointer (`hal_cursor_set`) - not checked from
     the release's command line;
   - disk size when the machine is made; growing later once G2 is built;
   - sound on or off (`ich9-intel-hda`, with CoreAudio on a Mac and
     DirectSound on Windows - the Windows device name not checked);
   - network on or off, and which Kosmos servers to reach from the host
     (VNC, SSH), as port forwards on QEMU's user network;
   - start at the desktop or at the prompt (`opt/kosmos/boot=wm`, or none);
   - the accelerator: automatic, or emulation forced;
   - USB devices passed through: listed as an advanced setting and left
     for later (below).
6. **Start and stop** a machine. Start runs QEMU with the machine's command
   line; Stop asks Kosmos to power off (QMP `system_powerdown`, which
   becomes the power button's `KEY_POWER` in `hal/pc/ec.c` - not checked
   under QEMU) and only after a wait offers to force it.
7. **See the log**: the serial console written to a file per run, shown in
   a pane, and saved with the QEMU command line that started it, so a
   report of a problem carries both.
8. **Copy the command line**, for anybody who prefers a terminal.

**Left out for now, with the reason:**

- **USB pass-through.** QEMU's `usb-host` device needs libusb, on macOS
  usually needs root to take a device from the system's own driver, and on
  Windows needs the device bound to WinUSB first (Zadig). It is a lot of
  support for little: a stick's files can be copied into `/Home` another
  way. Worth doing for one class later, perhaps a USB microphone for
  `docs/mediagraph.md`.
- **A shared folder.** Kosmos has no virtio-fs or 9p client; it serves
  virtio-fs to its own sandboxes (`user/servers/vmmfs.c`) and is an SMB
  client (`docs/sharing.md`). So the shortest way to a folder on the Mac
  is macOS's own File Sharing seen from Kosmos at `10.0.2.2`, which the
  person turns on themselves. Not checked over QEMU's user network. A
  virtio-fs driver in Kosmos would be the proper answer and is a piece of
  work of its own.

---

## Architecture

### One codebase or two

| | Native (SwiftUI on Mac, WinUI 3 or WPF on Windows) | Tauri (Rust, the window in the system's web view) | Electron | Qt | Go or Rust core with a web page |
|---|---|---|---|---|---|
| Codebases | two | one | one | one | one |
| Size | smallest, a few MB | about 10 MB | about 150 MB | 40 MB or more | small, but opens in a browser tab |
| Looks like the platform | exactly | close, by its CSS | close, by its CSS | close | no |
| Signing and updating | Sparkle on Mac; MSIX or an installer on Windows | built in, both | built in | by hand | by hand |
| Effort for both | the most | least | low | middle | low, and the weakest result |

**Recommended: Tauri.** One codebase for both, a small download, and the
window is HTML and CSS, which is how every mockup in `docs/` is already
drawn, so the page agreed is close to the page shipped. It uses WKWebView
on the Mac and WebView2 on Windows, both part of the system. Its updater
signs and checks the launcher's own updates with an Ed25519 key, which is
the same scheme recommended below for Kosmos's releases. Native SwiftUI is
the better choice only if Windows is never built (decision 2).

### The pieces

- **The window** (HTML, CSS, a little JavaScript): the machine list, a
  machine's settings, the update notice, downloads, the log.
- **The core** (Rust), with no window code in it, so it can be tested
  alone:
  - *releases*: asks `https://api.github.com/repos/<owner>/kosmos/releases/latest`
    without an account. GitHub allows 60 such requests an hour from one
    address, and the launcher makes one a day. It reads the tag
    (`v0.12.185`), the assets, their sizes and their `digest` fields.
  - *downloads*: resumes with HTTP ranges, writes to a `.part` file, and
    checks SHA-256 against `SHA256SUMS` before renaming. The home image
    arrives gzipped (about 360 MB for 0.12.185) and is unpacked once.
  - *machines*: one folder each, its settings in `machine.json`.
  - *command line*: turns a machine's settings into QEMU's arguments. This
    is `run-kosmos-x86.sh` written as a function, with the same devices:
    q35, `-vga none`, virtio-tablet, virtio-rng, virtio-net on user
    networking, the disk as NVMe with serial `kosmos`, HDA sound,
    `opt/kosmos/boot`, `opt/kosmos/fb` and `opt/kosmos/release=1` by
    `-fw_cfg`, and `-kernel`. A test holds its output to the script's for
    the default settings.
  - *runner*: starts QEMU, writes the serial console to the log, keeps a
    QMP socket for Stop and for a screenshot, and notices when QEMU exits.
    On the Mac a QMP socket path must stay under 104 bytes, so it lives in
    a short temporary folder.
  - *packages*: serves the release's `packages/` folder over HTTP on a
    local port while a machine runs, the job `tools/packages_serve.py` does
    on this Mac, and passes `opt/kosmos/packages=10.0.2.2:<port>`.
- **QEMU**: `qemu-system-x86_64`, found or bundled (below).

### QEMU bundled or fetched

- **The person's own** (Homebrew or MacPorts on a Mac, the QEMU installer
  on Windows). Nothing to build or sign; the launcher finds it on the usual
  paths and says how to install it when it is missing. The person has to
  install a second thing, and QEMU's version is whatever they have.
- **Inside the application.** One download, a known QEMU version, nothing
  else to install. On the Mac it is the work described above; on Windows
  it is a folder copied in.

**Recommended: the person's own QEMU on the Mac first, bundled on Windows
from the start**, and bundled on the Mac once the rest works and Diego has
decided about signing (decisions 3 and 4).

### The accelerator

| Host | Guest | Accelerator | Known |
|---|---|---|---|
| Mac, Apple silicon | x86-64 | TCG, emulation | works: the 0.12.185 release |
| Mac, Apple silicon | AArch64 | HVF, `-accel hvf -cpu host` | boots since 0.12.208 (`testing.md` 18.1114) |
| Mac, Intel | AArch64 | TCG, `-cpu cortex-a72` | `make qemu` |
| Mac, Intel | x86-64 | HVF, `-accel hvf -cpu host` | not checked |
| Windows, x86-64 | x86-64 | WHPX, `-accel whpx` | not checked |
| Linux, x86-64 | x86-64 | KVM, `-accel kvm` | not checked |

The launcher picks the accelerator, tries it, and if QEMU refuses it,
starts again under TCG and says so in the log. WHPX also needs Windows's
"Windows Hypervisor Platform" feature turned on, which the launcher can
detect and explain; it cannot turn it on itself.

### Checking an update

What a release has today: the kernel `kosmos-<version>-x86_64.bin`, the
disk `kosmos-<version>-home.img.gz`, `run-kosmos-x86.sh` and `SHA256SUMS`,
under the tag `v<version>`. The version is the tag. The sums prove a file
arrived whole. They do not prove who published it, because they come from
the same place as the files.

**Recommended additions to each release** (decision 5):

- `SHA256SUMS.sig`: an Ed25519 signature of `SHA256SUMS`, made with a key
  that lives only on the machine that publishes, its public half built into
  the launcher. minisign's format, which Tauri's updater uses as well.
- `release.txt`: a line a fact, as `package.txt` is - the version, the
  architecture, the protocol stamp, and the smallest launcher version that
  understands it - so the launcher does not have to read meaning out of
  file names.
- `packages/`: the release's `index.txt` and package zips, as
  `tools/packages.py` makes them, so the launcher can serve them to an
  existing `/Home`.

### Applying an update

1. Download and check everything into the cache.
2. Keep the machine's current kernel as `kernel.previous`.
3. Put the new kernel in place. `/Home` is not touched.
4. Boot with `opt/kosmos/packages` naming the launcher. `systemapps`
   replaces every installed package whose files differ - JetSki, Music and
   the rest - and the desktop comes up while it does (P5, built in
   0.12.81).
5. After a boot that reached the desktop, `kernel.previous` can go. Until
   then, Go back puts it back.

**An old `/Home` with a new kernel works for the person's files.** The disk
format is the same (`diskfs.md`), and the person's documents, keyring and
settings are read by the new system. The applications installed on that
disk do not run until they are replaced, because each carries the
protocols of the build that linked it (`docs/elf.md` step 5; the stamp in
`tools/protostamp.py`). With the packages served, that is automatic. Without
them, the launcher warns before updating that JetSki and the other
installed applications will need updating inside Kosmos.

**A fresh machine** uses the release's home image as it is.

### Where things live

| | macOS | Windows |
|---|---|---|
| Machines (large: a disk each) | `~/Library/Application Support/Kosmos Launcher/Machines/<name>/` | `%LOCALAPPDATA%\Kosmos Launcher\Machines\<name>\` |
| A machine | `machine.json`, `home.img`, `kernel.bin`, `kernel.previous` | the same |
| Downloads | `~/Library/Caches/Kosmos Launcher/` | `%LOCALAPPDATA%\Kosmos Launcher\Cache\` |
| Logs | `~/Library/Logs/Kosmos Launcher/<machine>/` | `%LOCALAPPDATA%\Kosmos Launcher\Logs\<machine>\` |
| Launcher settings | `~/Library/Preferences/` through the system | `%APPDATA%\Kosmos Launcher\` |

The machines folder can be moved to another disk from the first-run
window, since every machine's disk is over a gigabyte (the release's disk is its contents plus 1 GB of room).

### The busiest path

There is little here that is busy. Downloading is the network's speed.
Unpacking the home image is about 360 MB of gzip once per machine, a few
seconds. While Kosmos runs, the launcher only reads the serial log and
waits for QEMU to exit, so it costs nothing next to QEMU itself.

---

## Steps

Each step is checked before the next starts.

1. **H1, the command line.** The core's function from settings to QEMU
   arguments, and a test that holds the default settings to
   `run-kosmos-x86.sh`'s command.
2. **H2, releases.** Asking GitHub for the newest release, reading its
   assets, and a test against a saved API answer.
3. **H3, downloads.** Resume, sums, unpacking, refusing a file whose sum is
   wrong. Tested against a local server with a file cut short and a file
   changed.
4. **H4, the window, one machine.** First run, download, Start, Stop, the
   log. On this Mac with Homebrew's QEMU. Kosmos boots to the desktop from
   it.
5. **H5, settings and several machines**, as drawn.
6. **H6, updates.** The notice, the new kernel in place, `/Home` kept,
   Go back. Tested with 0.12.185's disk and a newer kernel.
7. **H7, releases carry packages, `release.txt` and a signature**: the
   release steps in the project change, and the launcher serves the
   packages and checks the signature. The check: an old `/Home` gets a
   working JetSki after an update without anybody typing.
8. **H8, signed for the Mac**: Developer ID, notarised, opened on a Mac
   that has never seen it.
9. **H9, finding QEMU**: where each platform keeps it, its version, and the
   instructions when it is missing (decision 3). Nothing bundled.
10. **H10, Windows**: the same codebase built there, the person's own QEMU, WHPX
    tried, signed.
11. **H11, ARM machines under HVF** (Kosmos Launcher 0.2.0, 2 December
    2026). A machine is ARM or x86-64, chosen when it is made and kept in
    `machine.json` as `architecture`; a `machine.json` without it is
    x86-64, which is all there was. A new machine is the Mac's own kind
    when the release carries it - ARM on Apple silicon, x86-64 on an Intel
    Mac - and the new-machine sheet offers the other, said as emulated. It
    cannot change after: the applications installed on its `/Home` were
    built for it, so the settings show it and do not offer it.

    A release with AArch64 carries `kosmos-<v>-aarch64.elf` and
    `kosmos-<v>-home-aarch64.img.gz` beside the x86-64 files, all in one
    `SHA256SUMS`. The x86-64 home's shape, `-home.img.gz`, does not match
    the AArch64 one, and a test holds that. An update gives each machine
    its own architecture's kernel; a release without one says there is no
    update for that machine and leaves it as it was. The kernel is kept as
    `kernel.bin` for both, though an ARM one is an ELF: QEMU's `-kernel`
    reads either, and one name keeps updates and Go Back the same.
12. **H12, Essentials with an update** (Kosmos Launcher 0.3.0, 1 January
    2027, `packages.md` P8). An update downloads the release's Essentials
    with the kernel and keeps them in the machine's folder, with the earlier
    set beside them for Go Back. While a machine runs, a small server on the
    Mac's loopback hands them to it (`opt/kosmos/essentials`). Kosmos checks
    their signature. The Windows launcher does not have this yet.

    The command line is `run-kosmos-arm.sh`'s, and the test runs that
    script as it runs the x86-64 one: `virt` with a GICv3, its devices on
    virtio-mmio with `force-legacy=false`, `-accel hvf -cpu host` on Apple
    silicon and `-cpu cortex-a72` emulated, and a sound card with
    `streams=1`, because QEMU's default opens an input stream as well and
    macOS refuses that to a program without the microphone permission. It
    runs `qemu-system-aarch64`, looked for beside the `qemu-system-x86_64`
    that was found, since Homebrew's `qemu` installs both; when it is not
    there the window says so and how to get it. `--new NAME --arch aarch64`
    does the same from the terminal.

---

## Decisions for Diego

1. **The name.** *Kosmos Launcher* is clear, and Astra already has a
   launcher pad. **Recommended: "Kosmos Launcher"** for the host
   application, since the two never appear on the same screen, and the
   files stay `hostlauncher` so they do not overwrite `docs/launcher.html`.
2. **One codebase or two.** Recommended Tauri, one codebase, because
   Windows is likely. **Taken: SwiftUI for the Mac first** (2 December
   2026, above); Windows decided when it comes.
3. **QEMU: the person's own, never bundled** (Diego, 2 December 2026). The
   launcher looks for `qemu-system-x86_64` where each platform puts it -
   Homebrew's two prefixes and `PATH` on a Mac, QEMU's installer folder and
   `PATH` on Windows - and checks its version. Where it is missing or too
   old, it shows how to get it for that computer: `brew install qemu` on a
   Mac, the QEMU for Windows installer's page on Windows, with a Check
   Again button. Bundling QEMU, the longest piece of work in *How hard*, is
   gone with this, from the Mac's steps and from Windows's.
4. **Signing.** An Apple Developer account and a Windows certificate cost
   money every year. **Recommended: unsigned for Diego's own Macs while it
   is built, and signed before it is offered to anybody else**, because
   macOS 15 makes an unsigned application hard for a stranger to open.
5. **What a release publishes.** **Recommended: add `SHA256SUMS.sig`,
   `release.txt` and the packages** to every release from the first
   launcher build. The packages make updates keep a working `/Home`.
6. **An AArch64 release for Apple silicon.** It would be much faster there
   under HVF, and HVF did not boot Kosmos with this Mac's QEMU.
   **Recommended: x86-64 only for now**, and look at HVF again with a newer
   QEMU before deciding. **Met on 2 December 2026**: from 0.12.208 Kosmos
   boots under HVF with the same QEMU (`testing.md` 18.1114). Releases carry AArch64 from the one after, and
   the launcher makes ARM machines (H11).
7. **USB pass-through and a shared folder.** **Recommended: neither in the
   first version**; a shared folder by SMB written up as a how-to once it
   is checked.
8. **Where it lives in the repository.** **Recommended: `host/launcher/`**,
   a new top-level directory for programs that run on the host for people
   (the tools in `tools/` are for building and testing), with its own
   build outside `make` so the gate is unaffected.
9. **Windows when.** **Recommended: after H8**, once the Mac version has
   been used for a while.

---

## Sources

- QEMU's accelerators and the host each runs on:
  https://www.qemu.org/docs/master/system/introduction.html
- Getting QEMU on macOS (Homebrew, MacPorts) and Windows (Stefan Weil's
  installers, MSYS2): https://www.qemu.org/download/
- GitHub's limit on requests without an account (60 an hour):
  https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
- UTM, a Mac application built on QEMU that bundles it, on GitHub
  Releases and the App Store: https://github.com/utmapp/UTM
- The hypervisor entitlement a signed application needs for HVF:
  https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.hypervisor
  (the page's text could not be read; the entitlement's name is Apple's,
  and what it does is from memory)

From memory and not checked against a source today: macOS 15's change to
opening unsigned applications, the price of an Apple Developer account,
Windows code-signing prices, SmartScreen's reputation rule, Tauri's size
and updater, and QEMU's `usb-host` needs on each platform.
