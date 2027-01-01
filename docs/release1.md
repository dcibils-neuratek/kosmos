<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Release 1

Diego, 1 December 2026: "right now our focus is to create a Release 1
version so we can show it to other people", "in that release we MUST add
Wifi and all it requires, and bluetooth", "I want to have a clean and usable
Kosmos system, reduce things that are not useful, improve things that are
too basic or wont work as expected", "dont do any 3d work for now like
cafesa, solar system gpu, etc.", "review, do a roadmap of needed things for
a public release 1 so we can work towards that".

This is that review and that roadmap. It was written on 1 December 2026 at
0.12.187, from the tree and the documents. Nothing was built or run for it.
Where a claim comes from a document and the code was not read, it says
"unverified". The decisions at the end are Diego's.

## Where it stands, 14 December 2026

Checked against the code at 0.12.378, after Android's A8 and Windows' W1
to W5 (Diego, 14 December: "lets park this feature for now. i want to
focus on release 1 roadmap"). The sections below keep their plan; this is
what is built and what is left. Every question in section 7 is answered
(1 December, "as recommended"), so nothing left is waiting on a decision.

**Built since 1 December**: Wi-Fi joins real networks on the M700 over the
dongle, on 2.4 and 5 GHz, remembered networks at start, every radio used,
per-network addresses, hidden networks (W1-W4, W6, W7, W9); Intel's AX201
driver against its simulator (W8a-W8f); Bluetooth's Classic and Low Energy
keyboards and mice against `btsim`, keys in the keyring, and the Bluetooth
app (B5, B6, B7's first half); keyboard layouts out of Nebula with Latin
American typed (K1-K3); the clipboard in every window, selection in every
readable text and the Terminal's selection and paste (C1-C3a, most of C4);
asking before closing in Text Editor, the IDE and Backlog.

**Left, must-have**:

| | Left | Size |
|---|---|---|
| R1-5 | Built: K1 to K7, the last of them other computers and Linux in 0.12.488 | - |
| R1-6 | Built: T2-T6 in 0.12.383-0.12.386, the zone from the network included | - |
| R1-13 | The everyday applications finished to their mockups, Chat first (`mockup-audit.md`) | L |
| R1-1 | Built: the keyboard, zone and password on Welcome's first page (0.12.474). Left: the known-limits page, the three downloads from a clean tree, the version | M |
| R1-7 | Built: the clipboard's C1 to C10, the last of them copy and paste with Linux in 0.12.471 (its x86-64 half waits for the M700). The Mac's clipboard in QEMU's window is after Release 1 | - |
| R1-14 | Preview: **built**, 0.12.475-0.12.480 | - |
| R1-15 | Xavier redesigned, models from Anthropic, OpenAI, OpenRouter or any address (`xavierclient.md`, L1 to L4) - **built, 0.12.483**, to be tried with a real key | L |
| R1-8 | Built: Kosmos Paint asks too (0.12.473); Mail's composer keeps a draft, which is enough | - |
| R1-10 | Built in QEMU (0.12.450, 0.12.451); a real stick in a real PC is left | S |
| R1-9 | Built against a server on the Mac (0.12.484, `packages.md` P7). Left: Diego's signing key, the packages chosen, and GitHub | S |
| C5 | The chat server, which Diego rents and hosts (27 December, `ergo-setup.md`); then its name in `chatd.lua` | S |
| S1-S3 | A chat server on a Kosmos machine, a page in Servers as the web server has (27 December, `irc.md`). S1 and S2, the server itself, in 0.12.486; S3, its page, in 0.12.487 | done |
| R1-2 | The Realtek driver on a real PC (written, 0.12.499), an AMD boot, KVM and WHPX tried, the tested-machines list | M |
| R1-4 | Bluetooth on a real adapter: the T14's AX201 never tried, no Realtek RTL8761B firmware | M, needs a machine |
| R1-3 | The Mac Pro over the dongle; the AX201 joining on the T14; the café sign-in page tried in a real café (built, 0.12.504). WPA3 (W5) last, if ready | M-L |
| R1-11 | Counted and finished in 0.12.500 (`uireview.md`, *Counted*) | done |
| R1-12 | `make stress` on the release image, an hour per application, `x86-film-load`, `x86-player`, `x86-wifi-intel` and `x86-display-1` made steady on a busy Mac (`testing.md` 18.1277). The crash log on `/Home` is built (0.12.490); the website has still to say how to send it | M |
| R1-16 | **Attacked by our own tests, and updates signed** (`security.md` X1 to X5, agreed 29 December). **X1 done in 0.12.515, X2 in 0.12.539, X3 in 0.12.541, X3b in 0.12.542** (`testing.md` 18.1450, 18.1452, 18.1453). X4's apps released on 31 December, signed, for both processors. Left: Kosmos itself as a released package, X5 | L |
| R1-17 | **Each program in its own folders** (`confine.md` C1 to C8, agreed 29 December): C1 to C7 built, 0.12.569 | L |
| R1-18 | **Each program a container of its own**: where it may connect (`firewall.md` F4, F5), the screen, other programs' buttons, and its share of memory and processor (`security.md` D3 to D7), with App Access to see and change it (`appaccess.html`), agreed 29 December | L |
| R1-19 | **JetSki's page process narrowed** to what a page needs (`security.md` X12, agreed 29 December) | M |
| R1-20 | **A hung driver noticed, ended and started again**, its device switched off, and set aside if it keeps failing (`restart.md` step 6, H1 to H3, agreed 29 December). **H1 and H2 done in 0.12.532** (`testing.md` 18.1441); **H3's first half done in 0.12.535** (18.1445): the person told, with Try Again. **0.12.536** (18.1446): Wi-Fi comes back too, and a server left off refuses its callers. **H3 done in 0.12.540** (18.1451): a start that never finished is followed by one without the drivers the desktop can do without | M |
| R1-21 | **System Monitor redesigned** (`sysmonitor-redesign.md`, R1 to R9, agreed 29 December). **R1 to R9 BUILT** (0.12.518 to 0.12.524) | L |
| R1-22 | **SVG files opened** in Preview, Quick Look, Tracker, Write and Paint, by one reader; then icons drawn live from SVG, and any scale from 100 to 200% and no bitmap in the desktop's own drawing. **SV1 to SV5 BUILT, 0.12.521 to 0.12.523** (`roadmap.md`, agreed 29 December) | L |
| R1-23 | **Every network adapter in one place** - cable, USB, Wi-Fi and VPN, each with its own name, state, address, speed and which one is in use (asked for 29 December, after the T14's Ethernet page showed the Wi-Fi card's name over the USB adapter's address). The cable is used first and Wi-Fi when it goes, which works; the window has to say so: one **In use** mark, the order they are taken in and a way to change it, and each adapter's own address (the Wi-Fi page showed the cable's). Drawn 29 December (`netadapters.html`), agreed 30 December. **The Connections page, the order and the bar's one picture done in 0.12.533** (`testing.md` 18.1442). **A cable that reaches no internet hands over to Wi-Fi and takes over again: 0.12.534** (18.1443). **DONE** | M |
| R1-24 | **A slow USB stick holds up nothing else** - on the T14, 29 December, with `/Home` on the stick and packages being written, the network answered after up to 2.4 s (0.46 ms when idle) and System Monitor stopped responding for seconds. The USB driver waits for the stick inside a write, and meanwhile sends no Ethernet frame and answers no request; the network stack waits on the driver. **Built in 0.12.520**: Ethernet frames sent without waiting, and requests answered during a write (`testing.md` 18.1428: 1,088 ms before, under 1 ms now, in QEMU). To be: System Monitor and Tracker drawing what they last heard; Bluetooth commands and a Wi-Fi dongle's frames, which still wait | M |
| R1-25 | **The T14 as smooth as the M700** (Diego, 29 December: "we need to focus on making the laptop super smooth to use", "like the speed, the display, screen speed using the GPU drawing") - its Iris Xe graphics chip doing the copying and composing as the M700's does, each step measured on both machines before and after; Wi-Fi at a usable speed; what a slow stick holds up (R1-24). **Done in 0.12.519** (`testing.md` 18.1427): the processor's own speed, which puts its drawing ahead of the M700's; Wi-Fi on 5 GHz at 9 Mb/s with replies in 4 ms; the launcher in 65 ms; six seconds of the start. **In 0.12.520**: 802.11n, 9 Mb/s to 24; the lid; the battery's warnings. **In 0.12.521**: the chip's copy engine, right to the pixel and at no more power, chosen in Preferences; Page flips stays the default (18.1429). To be: whether Blitter copy becomes the T14's default, why composing on the chip shows 3% fewer frames, then channels of 40 and 80 MHz (`wifi.md` W11c, W11d) | L |
| R1-26 | **Wi-Fi firmware that stops takes nothing else with it** (found on the T14, 30 December, 0.12.522, 51 minutes after starting). The access point announced a change of channel, beacons were missed and the firmware stopped with an error. `iwx` then answers `wifid`'s door for ever and never the network stack's, and the stack asks each driver once a second with no time limit, so it stopped, and with it the Deskbar and everything that asks about the network. Four parts: `iwx` answers the stack after a stop, with no adapter; it starts its firmware again; the stack never waits on a driver without a limit; a change of channel is followed **Built in 0.12.525 and 0.12.526, and shown on the T14's own card (`testing.md` 18.1435); a driver that never answers at all is the watchdog's (R1-20)** | M |
| R1-27 | **Windows that draw their own pixels, sharp at every scale** (Diego, 30 December, JetSki on the T14 at 125%: "looks very blurry the entire UI"). Since 0.12.522 a window the kit draws is drawn again at the new scale; a direct one still hands over a picture made at 100% and the window manager stretches it. JetSki, Mail and its composing window, Kosmos Write, PDF Viewer, Maps, Paint, Groove, Cafesa3D, Remote Screen, Linux, Android and Windows are direct. In two parts: the kit hands a direct window a surface of the screen's own pixels that takes points, so its toolbars, text and icons are sharp without each application doing it; and what an application renders itself is asked for at the scale, a web page through WebKit's device scale first. A film, a game and a guest's screen stay stretched. JetSki first, then Mail, Write and PDF Viewer. **JetSki done in 0.12.530** (`testing.md` 18.1439), the page by page zoom rather than device scale, so a site is still sent pictures made for 100%; **Mail, its composing window, Kosmos Write and PDF Viewer in 0.12.531** (18.1440) | L **Maps, Groove, Remote Screen and the picture in Paint done in 0.12.537** (`testing.md` 18.1447). Cafesa3D waits for the 3D work after Release 1. |
| R1-28 | **Kosmos updates itself** (Diego, 30 December: "Can't we just use some sort of self updating with the packages system for new kernels"). The system is one more package: fetched from the packages' address, its index's signature and its sums checked by what `packages.lua` already has. It is written beside the one running, in the start-up partition's second place, through a door only the updater holds. The loader tries a new one once and goes back to the last that reached the desktop. A build and the applications made with it are offered together, since an application carries the protocols of its build. It needs Diego's signing key. Development builds may be public on GitHub (agreed 30 December). **U1 to U3 done in 0.12.527 to 0.12.529**; a real PC (U4) and GitHub left | M |
| R1-29 | **A keyboard plugged in does not hold the mouse** - measured, and it does not (`testing.md` 18.1449): the driver reads every mouse inside each wait of a set-up, and the longest gap at a plug is 19 to 24 ms, 39 with the Mac loaded. The 240 and 278 ms seen in whole gates were the Mac holding the guest. **Done in 0.12.538**: `x86-usb-2` is run again alone when it sees one | S |
| R1-30 | **Parked, 31 December** (Diego: "it will add complexity to our daily testing"). **`/Home` encrypted** (Diego, 30 December: "we need the encrypted file system soon"). It was to come with the installer, after the release. AES-256-XTS under `kfs`, the password through Argon2id, a recovery key of 256 random bits, as agreed on 27 December (`roadmap.md`). **Designed and drawn 30 December, for him to agree**: `encryption.md`, `encryption.html`. It was asked for as a design and a drawing of the start that asks for the password, for him to agree: a `/Home` in use changed over without losing it if the power goes, a machine started from afar, and what a stick does | L |
| R1-31 | **No passive voice, in any message** (Diego, 31 December: "No passive voice anywhere as agreed please", "All simple direct language"). Every window, notification, error, program and log in short, active sentences, and `tools/test_voice.py` to keep it so (`hig.md` 11). Under way | M |
| R1-32 | **Kosmos ready to translate** (Diego, 31 December: "add a labels or messages localization file where possible so one day we can translate the entire os easily"). Designed in `languages.md` and agreed the same day: the English sentence as the key, a text file per application, the kit translating labels by itself. **T1 and T2 built, 0.12.551**; the rest after | L |
| R1-33 | **JetSki on ARM, and every build ready for ARM** (Diego, 31 December: "do jetski on arm and make sure our builds are arm-ready from now on"). WebKit already compiled for AArch64; only the last link and the disk left it out. It opened Wikipedia on this Mac's own cores the same evening (`testing.md` 18.1477). The `arm-` suites come back into the gate, on the Mac's own cores, and a release carries JetSki for both processors: 0.12.565, on GitHub the same day | **DONE** in 0.12.565 | M |
| R1-34 | **Bundles, and Essentials shipped with Kosmos** (Diego, 1 January 2027: "Why don't we bundle all essential apps", "We can call it bundles, and are meta packages", "Why don't we ship the essential packages with kosmos?"). A bundle is a package with no files that brings others. Essentials is JetSki, Music, Video Player, Paint, WebKit, Media and NTFS, and it travels with every version of Kosmos. Each release also publishes one stick image with Kosmos and Essentials on it. Drawn in `bundles.html` and agreed; `packages.md` P8. **Built 1 January 2027**, 0.12.571 and 0.12.572; no real stick has tried it | M |
| R1-35 | **Kosmos and its apps kept up to date** (Diego, 1 January 2027: "once run it checks for updates on os and apps", "if there is any it will download them all and update"). A check at the start and once a day, everything newer downloaded, checked and installed, a restart for a new Kosmos, and a switch in Preferences. `packages.md` P9. **Built 1 January 2027**, 0.12.573; a real PC has to take one (U4) | S |

**Preview is built**, the panel inside Tracker with it (0.12.480). A film in the panel
and in Quick Look shows its facts; it plays in Preview's window and in Video.

**The list is closed** (Diego, 1 January 2027: "Yes", to closing it, to the new
website and to the name Kosmos 1.0.0). Nothing new joins Release 1. These move
after it: WPA3-only Wi-Fi, more graphics work on the T14 and Wi-Fi channels of 40
and 80 MHz, the Mac Pro, file names in the launcher's search, and Edit in Paint
from Photos. The security work stays. The order of what is left:

1. What a person allowed, kept for an app's exact files (D7): built, 0.12.574
2. App Access: built, 0.12.575
3. The firewall for what goes out (F4, F5)
4. The screen, other apps' buttons, shares of memory and processor (D3, D4, D6),
   and JetSki's page process (X12)
5. Small faults: an older version offered as an update, a download lost while a
   page loads, and R1-24's rest
6. The sound suites that fail on a busy Mac, `make stress`, an hour with each app,
   and how to report a fault
7. 0.13.0, the first candidate

**Documents**: `stack.html` and its picture are drawn again from the tree at 0.12.483.
The known-limits page is online (`website/limits.html`).

**Clean-up** (section 3): Clock, Adopt and 3D Cube are the IDE's examples
(0.12.491), Linux opens from Sandboxes (0.12.492), and Drives has no menu
items that do nothing. LLM Monitor stays a window of its own (Diego, 28
December), so the clean-up is done.
JetSki's disabled items are done (0.12.187). Paint is now Kosmos Paint,
installed from Packages; the old Paint is Sketch.

**The order from here**: what every application stands on first - K4 and
K5, T2 to T5 (all built by 0.12.386), then the first-start sheet's two
rows; then R1-13, the everyday applications finished to their mockups,
Chat first; then the clipboard's rest and Paint's close; then the clean-up merges; then writing to sticks
and packages for strangers; then the r8169 driver and the machines; and
last R1-12 and the candidates, 0.13.x.

---

Sizes: **S** is one revision, **M** is a few revisions over a day or two,
**L** is a design and several steps over a week or so, **XL** is a season
of its own.

---

## 1. What Release 1 is

**Who it is for.** Someone who has heard about Kosmos, reads the website,
and wants to try it. That person did not build it, has none of Diego's
files, has no package server on their network, and has a computer Kosmos
has never seen. They might try it for twenty minutes and decide what they
think of it.

**What they get.** Three ways in, all x86-64, as the website already says:

1. **QEMU on a Mac**: `run-kosmos-x86.sh`, the kernel and a `/Home` image,
   checked against `SHA256SUMS`. This exists since v0.12.185.
2. **QEMU on Windows**: `run-kosmos-x86.ps1`, the same files. It exists in
   the tree.
3. **A USB stick for a PC**: `kosmos-usb-<version>.img.gz`, built with
   `RELEASE=1` and an empty `/Home`, written with any image writer, and
   booted by UEFI with Secure Boot off. It is promised with 0.12.187.

**What it promises.** Plainly, on the release page:

- It boots to a desktop on QEMU and on a UEFI x86-64 PC from about 2015
  onwards. The machines it has been tried on are listed by name.
- The network works: wired Ethernet on the cards listed, **Wi-Fi on the
  cards listed**, WPA2 at least.
- **A Bluetooth keyboard and mouse work** on the adapters listed.
- The everyday applications work and keep what you make: files, the
  browser, mail, music, video, pictures, the text editor and Write, the
  terminal.
- Nothing listens on the network until you turn it on, and the machine
  asks for a password.
- What does not work is said up front: no sleep, no installer, no
  touchpad on most laptops (unless Diego decides otherwise in section 7).

It does not promise speed on a Mac under QEMU. The x86-64 image is
emulated there, instruction by instruction, and it will feel slow (see
question 12).

---

## 2. Must have

### R1-1. The release itself, and the first start

- **What**: the three downloads above, built from a clean tree, with
  `RELEASE=1` everywhere. A first start that asks, on one sheet, for the
  name and password (built, `login.md` L3, D16), **the keyboard layout**
  (R1-5) and **the time zone** (R1-6). A "known limits" page on the website
  and in the book. A version that says it is Release 1 (question 18).
- **Why a stranger needs it**: it is the only thing they see before
  anything else.
- **State**: the QEMU release procedure exists (x86-64 since v0.12.185).
  The stick release is 0.12.187's. `RELEASE=1` takes Telnet out and refuses
  it on the command line (`Makefile`, near line 6634). VNC, SSH and SMB
  start only when turned on in Servers (from the Makefile, not checked on a
  booted release). The first-password sheet is built (`user/lib/wm/lock.lua`).
- **Size**: M. **Depends on**: R1-5, R1-6 for the sheet's two new rows.

### R1-2. Hardware a stranger has

- **What**:
  - a **Realtek RTL8111/8168 Ethernet driver** (Linux's `r8169`), the
    wired chip in most desktop boards and many laptops;
  - a boot on an **AMD processor**;
  - QEMU with **acceleration** where it exists: KVM on Linux, WHPX on
    Windows;
  - a written **list of tested machines**;
  - ~~the loader saying clearly when Secure Boot is on, if it can tell~~: it
    cannot. With Secure Boot on the firmware refuses an unsigned loader, so
    none of it runs. The install page tells a person to turn it off.
- **Why**: a stick that boots to a desktop with no network, or does not
  boot at all, ends the trial.
- **State**:
  - Wired drivers are `e1000.c` (the I219 and QEMU's 82540EM),
    `tg3.c` (Broadcom, written, never run) and virtio-net in
    `hal/virtio/net.c`. `r8169.c` (Realtek's RTL8111/8168) was
    built in 0.12.499 and has run only against a simulated chip
    (`drivers.md`, *Realtek Ethernet*).
  - No document records a boot on an AMD processor (unverified, and
    likely never tried).
  - The run scripts use KVM, WHPX or an Intel Mac's hypervisor since 28
    December (`testing.md` 18.1396). None of the three has run Kosmos yet.
  - `boot.md` says Secure Boot is not supported.
- **Size**: L. The `r8169` driver is M, shaped like `e1000.c`. AMD and
  acceleration are S each to try, unknown to fix.
- **Depends on**: someone with an AMD machine, or a cloud machine with KVM.

### R1-3. Wi-Fi

**State, 7 December 2026: the M700 joins a real network over Diego's
USB dongle** (W1 to W7 and W9 built; Diego: "Wifi already joins real
network in m700"). What is left is below under Phase 3: the Mac Pro, Intel
cards (W8), WPA3 (W5) and per-network settings. What follows is the plan as
it was written on 1 December.

The largest piece. On 1 December there was no 802.11 at all: no driver, no
station, no WPA (`roadmap.md` 5m-f; `user/drivers/net/` holds `e1000` and
`tg3` only). The roadmap's own words are right: the driver is the smaller
half, and everything above it is ours to write whatever the card is.

**Which hardware first.** There are two candidates, and section 7 asks
Diego to choose (question 1).

- **A USB dongle on Linux's `rtl8xxxu`**, Realtek's 8188EU, 8192EU,
  8192FU, 8723BU and others in one driver family. Diego owns two of them:
  the RTL8192FU (`0bda:f192`) and a TP-Link TL-WN725N, which is an 8188EUS
  on versions 2 and 3 (which version his is, unverified).
  - The USB path is already proven: `xhci.c` runs at EL0 and already
    carries bulk transfers for storage, Bluetooth and cameras.
  - It works on **every machine**: the M700, which is the daily test
    machine and has no Wi-Fi; the Mac Pro, which has no working network
    at all; and any PC a stranger has.
  - A stranger can buy one for ten dollars.
  - QEMU can be handed a real dongle with `usb-host`. Whether macOS allows
    that without root is unverified.
- **Intel's internal cards, AX200, AX201, AX210 and AX211**, as OpenBSD's
  `iwx(4)` drives them. This is what most laptops from 2019 on have, the
  T14 among them (`8086:a0f0`, CNVi).
  - The firmware does more of the work: scanning and rate control.
  - But the driver is much bigger: PCIe, firmware sections, a command
    protocol, several rings. It is testable only on the T14, which is
    booted from a stick.

**Recommended**: the stack and the dongle family first, then Intel. The
stack is shared, so the second driver costs only itself.

**Architecture, in short** (a design document comes first, as for any new
subsystem: `docs/wifi.md`, its diagram, and the Network window's Wi-Fi page
drawn in `docs/wifi.html`):

- The **driver** is the radio. It sends and receives frames over rings,
  tunes a channel, and installs keys in the hardware. Both candidate chips
  do CCMP in hardware.
- **Data frames** are turned into Ethernet frames in the driver process,
  and go into an `ethring.h` ring to `net.c`, as `e1000.c`'s do. The stack
  never sees 802.11, and no data frame crosses a third process.
- **`wifid`**, a C server, is the station. Scanning, authentication,
  association, the EAPOL supplicant and key installation happen here.
  Management and EAPOL frames reach it on a ring of their own. It is told
  what to join by message; it never carries data.

**Steps**:

- **W1. Firmware on the disk** (S-M). A Firmware package, from
  `linux-firmware`, read by drivers through a door. Nothing loads firmware
  today: no driver opens a file, and `bluetooth.c` only asks an Intel
  adapter its version. Bluetooth's B3 and both Wi-Fi drivers need it.
  `drivers.md` §5 said Intel grants no redistribution rights; checked on
  2 December, Intel's Bluetooth licence permits binary redistribution,
  unmodified, with its notice, and the paragraph is corrected. The AX201's
  Bluetooth file is in the image (`bluetooth.md` B3); `iwlwifi`'s licence
  is read the same way with W8.
- **W2. A second card in the stack** (M-L). `net.c` knows one card and,
  since VPN V3, one tunnel: "with no tunnel open it is the card, always"
  (`net.c`, near line 1194). Wi-Fi needs:
  - two link-layer interfaces, each with its own DHCP lease, ARP table and
    link state;
  - wired preferred over wireless for the default route;
  - a connection keeping the interface it opened on (V3 already does this
    for the tunnel);
  - `NET_OP_INFO` saying which interface is up.
  Whether DHCP's state is per card today is unverified.
- **W3. The station** (L). `wifid`, as above: passive and active scans,
  beacons and probe responses read (SSID, channel, RSN element, signal),
  open authentication, association, disconnection and its reasons. Held on
  the Mac by a host test over recorded frames, as `hci_decode.c` is.
- **W4. WPA2-Personal** (M):
  - PBKDF2-HMAC-SHA1 for the PMK from the passphrase, which is new in the
    Crypto Kit;
  - the four-way handshake and the group-key handshake;
  - the EAPOL-Key MIC (HMAC-SHA1, and AES-CMAC for the SHA-256 suites);
  - AES key unwrap (RFC 3394), which is new;
  - CCMP in software for the simulator and as a fallback.
  The Crypto Kit already has AES-CCM (`ccm.c`), AES-CMAC (`cmac.c`) and
  BearSSL's HMAC and SHA-1. All of it is in C in the Crypto Kit, held to
  the IEEE 802.11 Annex J vectors.
- **W5. WPA3-Personal** (L): SAE with hash-to-element over P-256, PMF
  (802.11w) required, and BIP. Whether BearSSL's EC interface gives the
  point arithmetic SAE needs is unverified; it may need its own P-256
  field code, as `fe25519.h` is for Curve25519. Many home routers run
  WPA2/WPA3 mixed mode, which W4 already joins.
- **W6. A simulated access point** (M). `wifisim`, behind the driver's
  rings in QEMU, as `btsim` is for Bluetooth. It offers an open network, a
  WPA2 network with a known passphrase and later a WPA3 one. With it,
  `x86-wifi` in the gate joins a network, gets an address by DHCP and
  fetches a page, and the control (a wrong passphrase) fails.
- **W7. The first radio** (L): the `rtl8xxxu` family on USB. Firmware
  upload, the MAC, baseband and RF tables, TX descriptors, RX parsing,
  channel changes, and hardware keys. Proved on the M700 with the dongle,
  then on the Mac Pro.
- **W8. Intel AX200 to AX211** (XL), on `iwx`'s model. Proved on the T14.
- **W9. The person's side** (M):
  - the Network window's Wi-Fi page: networks by signal, a lock for a
    secured one, Join, the password sheet, Forget;
  - the Deskbar's Wi-Fi arcs, already agreed in `statusicons.html` (roadmap
    6zl, item 3);
  - passwords kept in the keyring (`keyring.c`), and known networks joined
    at boot;
  - a sign-in page on a café network opened in JetSki (0.12.504);
  - hidden networks.
  Mockup and architecture first.

**Order**: W1, W2, then W3 with W6, then W4, W7, W9. After that W5 and W8,
in whichever order question 2 says.

**Size**: XL in total. W1 to W4, W6, W7 and W9 are about L+L+M+M+L+M.

### R1-4. Bluetooth keyboards and mice

- **What**: B3, B5, B6 and B7 of `docs/bluetooth.md`.
- **Why**: Diego's requirement, and the first thing a person with a
  Bluetooth keyboard tries.
- **State**:
  - **Built**: B1, the adapter named; B2, the stack as a process
    (`user/drivers/bluetooth/bluetooth.c`, 1063 lines); B4, scanning
    against `btsim`, with `/Devices/bluetooth`, `user/lib/bluetooth.lua`
    and `bt`.
  - **Missing**: ACL data, L2CAP, pairing and HID. `bluetooth.c` has no
    L2CAP code.
  - **No firmware**: B3 is blocked on a T14 boot (roadmap, *Bluetooth*).
  - **The Bluetooth app** is built (`bluetooth.lua`, `testing.md` 18.1100).
- **Steps**:
  - **B3, firmware** (M), on W1's package. Intel's bootloader and `ibt-`
    files (`8087:0026` on the AX201, `0029` on the AX200, `0032` on the
    AX210), and Realtek's RTL8761B for a dongle such as the TP-Link UB500.
    A dongle on the M700 makes this testable on the daily machine
    (question 8).
  - **B5, Classic HID** (M-L): the K380, simulated in `btsim` first, as
    `bluetooth.md` already plans step by step.
  - **B6, Low Energy HID** (L): SMP Secure Connections, ATT, GATT and HID
    over GATT. Most mice sold today are Low Energy, so a "mouse works"
    promise needs this.
  - **B7, the person's side** (M): the Bluetooth app as drawn, keys in the
    keyring, reconnecting at start, the Deskbar's devices indicator.
- **Headphones (B8)**: A2DP, SBC and AVRCP, size L. Recommended for after
  Release 1 (question 7).
- **Size**: L to XL. **Depends on**: W1.

### R1-5. Keyboard layouts

- **What**: `docs/keys.md` K1 to K3 at least. The Keymap Kit with US,
  Latin American, Spanish and a few more, out of Nebula, and chosen in
  Preferences and on the first-start sheet. Also Control-I given back as
  itself.
- **Why**: a stranger outside the US types the wrong characters from the
  first key, and today every keyboard is turned into characters by one US
  table inside the kernel.
- **State**: agreed 30 November. K1, the Keymap Kit on the Mac, built 5
  December (`testing.md` 18.1180); K2, the characters out of Nebula, the
  same day (18.1181); K3, Latin American chosen and typed, every
  character, the same day (18.1182). K4, Preferences' Keyboard page,
  built 14 December (0.12.380, 18.1279). K5, the Control-W prefix gone
  and the desktop's keys on Super, built the same day (0.12.382, 18.1280).
  K6 next. Diego still has to say
  which three characters his key left of 1 prints.
- **Size**: L. **Depends on**: nothing.

### R1-6. Date, time and zone

- **What**: `docs/timesync.md` T2 to T5. The kernel's wall clock, `timed`
  over SNTP, Preferences' Date & Time, and real zones from tzdata. T6, the
  zone from where the machine is, if Diego wants it in Release 1.
- **Why**: a stranger in Madrid sees Montevideo's time, because the zone is
  a fixed offset (`UTC-03:00`). A machine whose clock is wrong also judges
  TLS certificates wrongly.
- **State**: T1 is built, `user/lib/sntp.lua` with 46 checks. The ten
  decisions agreed as recommended on 14 December. T2, the kernel's wall
  clock, built in 0.12.383; T3, `timed`, in 0.12.384; T4, Preferences, in 0.12.385; T5 and T6, real zones and the zone from the network, in 0.12.386.
- **Size**: M-L. **Depends on**: the ten decisions (question 16).

### R1-7. Copy and paste everywhere

- **What**: `docs/clipboard.md` C1 to C8. The clipboard in a region with no
  cap, every window answering, a selection on every text, the Terminal,
  files, pictures and JetSki.
- **Why**: Control-C and Control-V doing nothing is the first thing a person
  notices. Today 8 of 71 applications answer, 15 in part, and 48 not at
  all. Copied text is cut at 1900 bytes.
- **State**: agreed. **C1 built** (0.12.278): the clipboard in a region with
  no cap, the `clipboard` event, and a read only on a paste a person made.
  **C2 built** (0.12.279): every window answers Control-A, C, X and V - the
  kit's Edit items and notice, `copies` and `pastes` in all 71 headers,
  held by `clipcheck.py`, and `copies keys` for the games. **C3a built**
  (0.12.280): a drag selects and Control-C copies in every text that can
  be read but LLM Monitor's, System Monitor's and Mail's reading pane
  (C3b). C3b and C4 next.
- **Size**: L. **Depends on**: nothing.

### R1-8. Closing a window does not lose work

- **What**: the UI kit lets a window refuse a close and ask "Save changes to
  …?" with Save, Don't Save and Cancel. Text Editor, Write, Paint, the IDE
  and Mail's composer use it.
- **Why**: losing a document to the close button is the one fault a person
  does not forgive.
- **State, verified**: `ui.lua` near line 11350 calls `on_close` and then
  closes, whatever `on_close` did. The Text Editor tracks `page.dirty` and
  shows "Edited" but never asks.
- **Built, 1 December 2026 (night)**: `window:ask_before_closing` in the
  kit, one sheet for every application, and a `keep` message that holds the
  desktop's one-second grace while it is read. Super+Q asks too, where it
  used to remove the window at once. Text Editor and the IDE use it. Still
  to do: Paint (it has no file to save yet) and Mail's composer. Write
  draws its own pixels and keeps a recovery copy as you type, so it is
  left as it is (`docs/texteditor-review.md`, *Built*).
- **Size**: S-M. **Depends on**: nothing.

### R1-9. Packages without Diego's Mac

- **What**: a package server a stranger can reach, or none needed.
- **Why**: `packages.server()` is the boot's `opt/kosmos/packages`, which is
  this Mac (`user/lib/packages.lua`, line 59). On a stranger's machine there
  is no server, so Packages shows nothing, and "Install on request" (P6)
  offers what cannot come.
- **Recommended**: static files over HTTPS from GitHub (Releases or Pages),
  signed. The Crypto Kit has Ed25519. Anything a release needs should be
  on its disk anyway (question 10).
- **State**: built in 0.12.484 (`packages.md` P7) against a server on the Mac.
  Left: the signing key, which Diego makes, which packages, and GitHub.
- **Size**: M. **Depends on**: question 10.

### R1-10. Writing to a USB stick

- **What**: `docs/drivewrite.md`. FAT and exFAT written, folders, rename,
  delete, and Eject.
- **Why**: "copy this to my stick" is ordinary.
- **State**: agreed 6 December (A, A, A). Writing works through `/Drives`
  since 0.12.450, and Eject, the delete question and the copy's progress are in
  Tracker and Drives since 0.12.451. DONE in QEMU; a real stick in a real PC is
  still to be tried. The installer's FAT writer is the same piece.
- **Size**: L. **Depends on**: question 17.

### R1-11. The UI in plain words, finished

- **What**: every row of `docs/uireview.md`, including the eight layout
  changes, and the kit's rules (`ui.status`, no `:upper()`, `ui.fitted`).
- **State**: agreed and being built. 0.12.187 carries a large part of it.
  Counted on 28 December: done (0.12.500).
- **Size**: M.

### R1-12. Steady for an hour

- **What**:
  - `make stress` on the release image;
  - an hour of real use of each main application on the M700 and in QEMU;
  - the two known flaky suites made steady: `x86-film-load` runs dry, and
    `x86-player` hears 983 or 991 Hz for 997 (roadmap);
  - a crash leaves a log on `/Home` that a person can attach to a GitHub
    issue (**built, 0.12.490**, `/Home/Crash Reports`), with the website
    saying how.
- **Why**: a stranger never sees a bug twice. They leave after the first
  one.
- **Size**: M.

### R1-13. The everyday applications finished to their mockups

- **What**: Diego, 15 December 2026: "We did a lot of mockups of apps like
  the chat app (irc client) which is was never truly completed", "We need
  to review those and others and make sure are finished as well", and then
  "R1 apps first": what Release 1's applications are missing against
  their agreed mockups is built as part of Release 1, Chat first, and the
  rest of the audit after the release. The list is `mockup-audit.md`'s
  first part: Chat, Music, Photos, Write, Mail, Text Editor, JetSki, the
  Wi-Fi and Bluetooth pages, Preferences and the first start, and Drives.
- **Why**: a window that looks like its drawing from a distance and lacks
  half of it up close is what `CLAUDE.md`'s rule about matching mockups
  was written against.
- **Size**: L.

---

## 3. Clean up

The application review (`docs/apps-review.md`) has done R1 to R4: the nine
sections, the GL demos gone, the header faults, and the fixtures out of the
menu (0.12.179 to 0.12.182). R10's icons were done in 0.12.183. What is
left that is not 3D:

**R5, the merges, as agreed:**

- **Reader** is gone: Preview shows Markdown (0.12.477, `preview.md`), which
  answers question 13.
- **Done, 0.12.491**: **Clock and Adopt** into one replicant example in the IDE. As a menu item
  Clock reads as a clock app, which it is not.
- **Done, 0.12.491**: **3D Cube** into the IDE's examples. This only moves a file, so it is not
  3D work.
- **Done, 0.12.492**: **Linux into Sandboxes**. Its card there opens its window.
- **LLM Monitor stays a window of its own** (Diego, 28 December). The review
  proposed a page of System Monitor, which shows hardware (`sysmonitor.md`
  decision 4).

**Hidden in a release** (`section none`, or left off the release disk):

*Built for the first two, 1 December 2026 (night):* a release boots with
`opt/kosmos/release=1`. A stick built with `RELEASE=1` carries the word
and `run-kosmos-x86.sh` / `.ps1` pass it. With the word, Sandboxes
leaves the menus (Linux, until 0.12.492 an entry too, opens from it) and the launcher pad
(`deskbarmenu.lua`, `RELEASE_HIDDEN`). Both stay on the disk and start by
name.

- **Sandboxes and Linux.** Every suite for them is `arm-sandbox-*`, and a
  release is x86-64. On x86-64 a sandbox needs VT-x, which QEMU does not
  emulate, so a QEMU release cannot run one at all. On a real PC
  `vmm_x86.c` exists, but no suite runs it (unverified whether it boots
  Alpine on x86-64).
- ~~**Automations**, until A5 (consent) is built.~~ **It is in Release 1**
  (Diego, 27 December 2026: "Automations should be in release 1"), now that
  A5 is built (0.12.444). Out of `RELEASE_HIDDEN` in 0.12.472.
- **Paint**, which `photoedit.md` retires at Kosmos Paint P3. It does one
  thing and has no suite. Hide it, or keep it in Graphics and say it is
  small.
- **System Benchmark**: **out of the menu since 0.12.493** (Diego, 28
  December). Its processor test uses one core, its scores compare with an
  emulated machine of 0.6.11, its window has the old layout, and no suite
  covers it. It starts by name, `wm sysbench`. The redesign is after Release 1.
- **GPU Fractal** on QEMU, where it says its GPU half is missing and draws
  on the processor (`fractal.lua:22`). It can stay on a stick, where an
  Intel GPU may answer. It is the only Demos entry that needs no work.

**Off the release disk, offered by Packages** (if R1-9 gives strangers a
server):

- **Quake III**.
- **Flight is out of Release 1 altogether** (Diego, 7 December 2026:
  "Let's remove the flight app from release 1 for now"; parked on 29
  December, so no build carries it): not on the release
  disk and not offered by its Packages either. On lavapipe, which is what
  QEMU and every non-Intel GPU get, it takes 85 to 89 ms a frame
  (`state.md`, 0.12.34), a slideshow on the first impression of a "fast"
  system. Its code, its suite (`x86-flight`) and its development builds
  stay; it comes back after Release 1.
- **Super Nintendo**, which has no ROMs to play.
- **Quake III's data** cannot ship. Its paks are commercial.

**Game data** (question 11): `doom1.wad` and Quake's `pak0.pak` are
shareware. If their terms allow it, and they appear to, Doom and Quake can
ship playable. Otherwise both open to the missing-file window `uireview.md`
asks for.

**Menu items that do nothing**:

- ~~Drives' **Format…** and **New partition…**~~: gone from its menu. What is
  left there is greyed only while it does not apply, as Eject with no stick.
- JetSki's **Print…**, **Page source** and **History** are disabled in its
  menu (`uireview.md`, `menu.lua:136-144`).

**One stale record**: `apps-review.md` says Write's W4 to W7 controls are
drawn greyed (`writer.lua:37`). The code now has tables, text boxes, shapes,
charts and comments (W5 to W7d). The review row is out of date and should
be corrected when R5 lands.

---

## 4. Improve

- **Text Editor**, checked in `texteditor.lua:535-559`:
  - **Control-I does not make italic.** It arrives as Tab (roadmap line
    242), so Italic is only in the menu, with no shortcut shown. K2 put
    Control and `i` in the event, but the window manager reads the bytes
    until `keys.md` K5, so it is fixed there.
  - **Tab and Shift-Tab do not indent a list item.** Nothing handles them.
  - **Control-click does not open a link.** There is no click handler for
    links.
  - **Closing loses unsaved changes** (R1-8).
- **Kosmos Write**: closing loses changes (R1-8). Copy and paste as R1-7.
  Beyond that, its gaps need an hour of use to find. Nothing in this review
  found one in the code.
- **Mail**: its HTML is still NetSurf's parsing stack. `mailweb.md` W1 and
  W2 are built, and half of W4. Finishing W4 means one engine for the web
  and for mail. Also check that a stranger can sign in to Gmail and
  Outlook. Both want an app password or OAuth2, and OAuth2 is not built
  (unverified).
- **JetSki**: the daily driver's (3), meaning print, session restore,
  suggestions and History's list (agreed, `jetskihistory.html`). For
  Release 1, at least the menu's disabled items built or hidden.
- **Network window**: today an Ethernet and a VPN page. It gains Wi-Fi
  (R1-3, W9).
- **Xavier**: on lavapipe it is slow, and a model is a 1.6 GB download
  before the first answer. The window should say both before the
  download starts.
- ~~**Drives**: writing (R1-10), and Eject.~~ (0.12.451)
- ~~**System Benchmark**: either measure every core and the disk, or leave
  the menu.~~ It left the menu (0.12.493).
- **Packages**: P4 (the powers a package asks for) before strangers install
  from a server.
- **Search**: the launcher pad finds applications only. `search.md` is
  agreed and not built. File names (its first steps) would be good in
  Release 1. Contents can wait.
- **Servers**: kept. Every server is off in a release, and its page says
  what turning one on exposes.
- **The first start on a laptop**: there is no sleep. Since 0.12.520 a ThinkPad's
  lid turns the screen's light off as it shuts, read from its embedded
  controller, and locks if locking after a while is on. Not yet tried by
  shutting a real lid.

---

## 5. Parked until after Release 1

**First after the release**: the installer. The disk's encryption was to come with it, became R1-30, and is parked since 31 December.
Then ML-KEM on the network's connections (`roadmap.md`).
**Run Virtualized** beside it (29 December, `security.md`).
Then the rest of `security.md`, X7, X9 to X11 and X13 to X18.

**Kosmos Cloud**: a drive, settings and passwords on every computer of one account (27 December,
`roadmap.md`), to be designed.

**First among the 3D work then**: Cafesa3D as a full modelling and animation package (27 December, `roadmap.md`).

**All 3D and GPU work**, as Diego said:

- `apps-review.md` **R6** (GPU Fractal on Vulkan compute), **R7**
  (Cafesa3D's viewport and tracer on Vulkan), **R8** (Solar System on the
  GPU) and **R9** (a Vulkan showcase).
- **Cafesa3D** in every respect. **Flight**, every F-step after F12.
  **Quake III**, beyond keeping it building.
- **G4** (GL on Zink) and G8 (QuakeSpasm).
- `vkcube` as an application.
- GPU composing (`rendering.md` R3).
- The M700's 2D on its GPU (`m700-2d.md`), video in hardware
  (`m700-gpu.md`), the render farm.
- Vulkan on the Mac Pro's AMD GPU.
- The LLM engine's speed work.

**Other designs, agreed or not, that a first release does not need:**

- **The scheduler's next work** (`scheduler.md`): applications below the window
  manager's band, then cores that differ, H1 and H2.
- **Several people on one machine** (`multiuser.md`).
- **The installer** (`installer.md`). A stick with `/Home` in its own
  partition is how Release 1 is tried (question 15).
- **Sandboxes'** further steps. **Android** was here, A2 onwards, until
  11 December 2026, when Diego chose to start it ("Ok let's start with
  android apps in kosmos"): A2 to A4 are being worked on beside the
  release, and Android itself is not a Release 1 requirement.
- **The media graph** G4 to G8, the **Screen Recorder**, and **Remote
  Screen**.
- **Sheets, Present** and **Kosmos Paint**.
- **Corona**, the **screensaver** S1 to S6 (it is `state.md`'s next item,
  and should wait), and the **SVG icons** question.
- **Sleep, the touchpad on I2C-HID, and an AML interpreter** behind both,
  unless question 6 says laptops are a Release 1 target.
- **The VPN's** further steps, **SMB's** further steps, **Tor**, and
  **JetSki's** fingerprinting work (P4).
- **ARM releases**, the Pi 5, LuaJIT, the scheduler redesign, and the Graph
  Kit.
- **The Book's PDF**, and the website's film beyond what the release page
  needs.

---

## 6. The order of work

**Before the rest of Wi-Fi and Bluetooth, three applications** (Diego, 2
December 2026: "can we do these apps before we wrap up wifi and
bluetooth?" - yes; the radios' next steps wait on his dongles and the T14
stick), "so i can test them tonight". So the applications first, and
`window:ask` right after them: Remote Terminal (`sshclient.md` R1) and
Transfer's SFTP (`transfer.md` T1 onward) the same day, each routing its
waits through one function that `window:ask` replaces; then `nowait.md`
N1 to N3; then Mail reworked (`mailrework.md`) and Chat (`irc.md` C1 to
C5). Then Wi-Fi and Bluetooth as below, and the clipboard after N3 as
agreed.

**Phase 0: decisions and the tidy-up** (now):

- Diego answers section 7.
- The UI review is finished (R1-11).
- `apps-review.md` R5's merges, and the hiding in section 3.
- R1-8, closing without loss.
- No new designs start except Wi-Fi's.

**Phase 1: what every application stands on**:

- R1-5 keys K1 to K3.
- R1-6 time T2 to T5.
- R1-7 clipboard C1 to C4.
- W1, the firmware package.
- `docs/wifi.md`, `wifi.html` and its diagram, for Diego to agree.

**Phase 2: Wi-Fi in QEMU, Bluetooth in `btsim`.** The main session builds
W2 (the second card in the stack), W3 and W6 (station and simulated access
point), and W4 (WPA2) until `x86-wifi` passes. Two lanes work beside it,
each with fixed files and its own host test:

- the `rtl8xxxu` driver (`user/drivers/net/rtlwifi*` and its decode test);
- B5, Classic HID in `btsim` (`user/drivers/bluetooth/*`).

**Phase 3: real radios**:

- W7 on the M700 with Diego's dongle - **done**: it joins a real network
  there (Diego, 7 December 2026: "Wifi already joins real network in
  m700"); the Mac Pro still to try.
- W9, the Wi-Fi page and indicator - **built** (`x86-wifi-window`).
- B3's firmware on a Realtek dongle, then the T14's Intel.
- B6 and B7 with the Bluetooth app.
- The rest of the clipboard, C6 to C8. ~~C5, files.~~ (0.12.452)

**Phase 4: breadth**:

- R1-2: `r8169`, an AMD machine, KVM and WHPX.
- R1-9, packages for strangers.
- ~~R1-10, writing to sticks.~~ (0.12.451)
- W8 Intel and W5 WPA3, as question 2 and question 3 decide.

**Phase 5: the release candidate**:

- R1-12: stress, an hour of use per application, a crash log.
- R1-1: the first-start sheet's rows, the known-limits page, the three
  downloads, and the website.
- Candidates go out as `-development` builds. Release 1 is the one Diego
  calls stable, renamed with its bytes unchanged.

---

## 7. Questions for Diego

**DECIDED on 1 December 2026, every one as recommended.** Diego, going to
bed: "Go Ahead with all you can build and your recommendations". So
Wi-Fi starts with the USB dongles; laptops' touchpad and sleep, Bluetooth
headphones and the installer wait for after; the release is x86-64 only;
Reader folds into Text Editor; Sandboxes, Linux and Automations are hidden
in a release build; the time and stick-writing decisions are as their
documents recommend; and Release 1 is Kosmos 1.0.0, its candidates 0.13.x.

**Question 2 answered on 2 December**: Diego will test Wi-Fi and Bluetooth
on the ThinkPad T14 and the Mac Pro 2013 ("I will test the Bluetooth and
WiFi on the thinkpad t14 as it has both built in and the Mac Pro 2013 as
well"). The T14 is therefore a machine Release 1 is shown on, and by
question 2's own condition **W8, Intel's AX200 to AX211, is in Release
1**. The order becomes B3 (Intel's Bluetooth firmware, so the T14's
AX201 pairs), a Mac Pro stick that reports its BCM20702, then W8. The Mac
Pro's internal Wi-Fi, a BCM4360, has no open driver anywhere - Linux runs
it only with Broadcom's closed `wl` - so the Mac Pro's Wi-Fi is the USB
dongle (W7).
Two are Diego's hands rather than his word: buying the Bluetooth dongle
(8), and calling a build stable (18). The shareware terms (11) and the
Intel firmware licence (9) are checked before anything ships.


1. **Which Wi-Fi hardware first?** *Recommended: the USB dongle family
   (`rtl8xxxu`), with your RTL8192FU and TL-WN725N.* It works on the M700,
   the Mac Pro and any stranger's PC, it reuses the USB driver that already
   runs, and the stack it forces us to write is the one Intel needs too.
2. **Intel's AX200-AX211 in Release 1, or in 1.1?** *Recommended: in
   Release 1 only if a laptop is one of the machines it is shown on (the
   T14).* It is the biggest single driver here (XL). If Release 1 is shown
   on desktops and QEMU, it comes straight after.
3. **WPA3-only networks?** *Recommended: WPA2 and mixed WPA2/WPA3 networks
   in Release 1 (W4); SAE (W5) as the last Wi-Fi step, in if it is ready.*
   Few home networks are WPA3-only today.
4. **x86-64 only?** **No, both** (Diego, 31 December, R1-33). A PC takes
   x86-64; a Mac with Apple silicon takes ARM, with JetSki.
5. **Which machines does Release 1 support?** *Recommended: QEMU on Mac,
   Windows and Linux; UEFI x86-64 PCs from about 2015 with Secure Boot off;
   with a tested list naming the M700, the T14, the Mac Pro 2013 and at
   least two PCs we have never booted, one of them AMD.*
6. **Are laptops a target: touchpad and sleep?** *Recommended: not in
   Release 1.* Both need an AML interpreter (`acpi.c` has none), which is
   XL. A laptop works with its TrackPoint or a USB or Bluetooth mouse, and
   the known-limits page says so. If you want laptops, uACPI (MIT) in a
   process of its own is the route to assess.
7. **Bluetooth headphones (B8) in Release 1?** *Recommended: after.*
   Keyboards and mice are what you asked for. A2DP is another L on top of
   the Classic stack, and the media graph will change how outputs work.
8. **Buy a Bluetooth dongle for the M700 (a TP-Link UB500, RTL8761B)?**
   *Recommended: yes.* B3 has waited on a T14 boot since October. A dongle
   puts Bluetooth on the daily machine, and on any PC a stranger has.
9. **Firmware files from `linux-firmware` on the release disk?**
   *Recommended: yes, as a package with each licence file beside it, and
   `drivers.md` §5's sentence about Intel corrected after checking
   `LICENCE.iwlwifi_firmware`.* Without them neither Wi-Fi nor Bluetooth
   starts.
10. **Where do strangers get packages?** *Recommended: a signed, static
    package index on GitHub (Releases or Pages), over HTTPS. Everything
    Release 1 promises is already on its disk, and Packages offers only
    extras such as Quake III. Flight is out of Release 1 (7 December).*
11. **Ship Doom's and Quake's shareware data?** *Recommended: yes, if the
    shareware terms allow redistribution, which they appear to; check the
    text first.* Quake III's paks never ship. Super Nintendo stays off the
    release disk.
12. **QEMU on Apple Silicon Macs is emulated x86-64 and slow. What do we
    say?** *Recommended: say it plainly on the download page, and point to
    the stick for speed.* **Answered since**: the AArch64 release boots under
    `hvf` (0.12.209), and has JetSki with R1-33. The website says ARM has no
    browser in four places (`index`, `install`, `limits`, `applications`),
    to change with the first release that has it.
13. **Reader: merged into Text Editor (apps-review R5) or kept with an empty
    state (uireview)?** *Recommended: merged.* One application for `.md` is
    simpler, and R3 already made Text Editor the only one that opens it.
14. **Sandboxes, Linux and Automations in Release 1?** *Recommended: hidden
    in the release, still in development builds.* Sandboxes cannot run in a
    QEMU release, nothing tests them on x86-64, and Automations needs A5's
    consent first.
15. **The installer in Release 1?** *Recommended: no.* A stick with `/Home`
    on it is how people try it. I1 to I13 follow once Release 1 is out.
16. **The ten time decisions in `timesync.md`?** *Recommended: as
    recommended there,* with the zone from location on by default and the
    service named on the page. **Answered 14 December 2026: as recommended.**
17. **The three writing decisions in `drivewrite.md`?** *Recommended: A, A
    and A, as written there.*
18. **What is Release 1 called?** *Recommended: Kosmos 1.0.0, the major bump
    made on the build you call stable. Candidates before it are 0.13.x,
    starting the day this roadmap is agreed.*
