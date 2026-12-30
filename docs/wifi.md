<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Wi-Fi

Diego, 1 December 2026: "in that release we MUST add Wifi and all it
requires", and the same night, "Focus on WiFi and Bluetooth / As it needs
to be built". This is the design `docs/release1.md` R1-3 asks for before
the code: what a person can do, every piece and what supplies it, and the
order it is built in. The Network window's Wi-Fi page is drawn in
`docs/wifi.html` before W9 is written (*How to work here*: an app is drawn
before it is written); the stack underneath is designed here and built from
tonight.

Decided with the rest of `release1.md` section 7, as recommended: **the
USB dongles first** (Realtek's `rtl8xxxu` family, Diego's RTL8192FU and
TP-Link TL-WN725N), then Intel's AX200 to AX211; **WPA2-Personal first**,
WPA3 after; **x86-64 only** for the release.

---

## Feature set

A person can:

1. See the networks around the machine, strongest first, each with its
   signal and a lock when it needs a password.
2. Join an open network, or a WPA2-Personal one with its password. Mixed
   WPA2/WPA3 routers are joined over WPA2.
3. Be told plainly why a join failed: wrong password, no answer from the
   router, the router refused, out of range.
4. Have the password kept in the keyring, and known networks joined again
   at every start, the strongest known one first.
5. Forget a network.
6. Use the network as if it were wired: DHCP, DNS, every program's
   connections. A cable plugged in is preferred; pulling it moves new
   connections to Wi-Fi.
7. See Wi-Fi's state in the Deskbar (the arcs agreed in `statusicons.html`,
   roadmap 6zl) and switch Wi-Fi off and on.
8. Join a hidden network by typing its name.
9. Reach a café's sign-in page, opened in JetSki when the network asks for
   one.

After Release 1: WPA3-Personal (W5), Intel cards (W8), WPA2-Enterprise,
being an access point, roaming between access points of one network.

---

## The architecture

```
   Network window's Wi-Fi page, the Deskbar's arcs        (Lua, W9)
        |  /Devices/wifi: scan, join, forget, state  (a declared shape, wifiproto.h)
        v
   wifid  - the station (C server)                         (W3, W4)
     ieee80211.c  frames read and built
     station.c    scan -> authenticate -> associate -> handshake -> connected
     eapol.c      the four-way and group-key handshakes, as the supplicant
     the Crypto Kit: PBKDF2, the PRF, MICs, key unwrap     (wpa.c)
        |  management and EAPOL frames: a ring of their own (wifiring.h)
        |  "tune to 6", "install this key": messages
        v
   the Wi-Fi driver - the radio (C driver process)         (W6, W7)
     a radio: rtl8xxxu over USB (xhci.c's bulk endpoints), or wifisim
     data frames <-> Ethernet frames, here, in the driver
        |  data: an ethring.h ring, as e1000's and the USB adapter's
        v
   net.c - the stack, two links: the card and the radio    (W2)
        |
   every program's connections, as now
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| Frames read and built: beacons, probes, authentication, association, deauthentication, the RSN element, 802.11 data to Ethernet and back | `user/servers/wifi/ieee80211.c`, pure C, host-tested | new |
| The station's decisions | `user/servers/wifi/station.c`, a pure state machine fed events and deadlines, answering with actions | new |
| The supplicant | `user/servers/wifi/eapol.c`, the handshakes over a crypto interface | new |
| The cryptography | **the Crypto Kit**: `wpa.c` - PBKDF2-HMAC-SHA1, the 802.11 PRF, the PTK, the EAPOL MICs (HMAC-SHA1 and AES-CMAC on the kit's `cmac.c`), AES key wrap (RFC 3394), CCMP in software on `ccm.c` | new in a kit that exists |
| The station as a server | `wifid`, a C server: the three above, its rings, `/Devices/wifi` | new |
| What crosses into `/Devices/wifi` | `user/include/wifiproto.h`, a declared shape (CLAUDE.md, *A server receives exactly what it expects*) | new |
| The radio | a driver process: `rtl8xxxu` (W7) on `xhci.c`'s bulk transfers; Intel's `iwx` model later (W8) | new |
| A radio in software | `wifisim`, in the driver process where a radio would be, under `opt/kosmos/wifi=simulated`, as `btsim` stands in for an adapter | new |
| Data | `ethring.h`, the ring every wire already uses | there |
| Two links in the stack | `net.c`: a link per wire, each with its MAC, address, DHCP lease, ARP table and state; wired preferred | changed |
| Firmware | the Firmware package (W1), read by drivers through one door; Bluetooth's B3 needs it too | new |
| Passwords | the keyring (`keyring.c`), under the network's name | there |
| The person's side | the Network window's Wi-Fi page and the Deskbar's arcs, drawn first in `wifi.html` | new |

**Does another application want this?** The frame code and the
cryptography are wanted by any later access-point mode, by a packet
monitor in System Monitor's Network page, and the PBKDF2 and key-wrap
functions by anything that keeps keys. So they are a kit's and the
server's own pure modules, each with one door, from the start.

**Does something already supply this?** The ring (`ethring.h`), AES-CCM
and AES-CMAC (`ccm.c`, `cmac.c`), SHA-1 and HMAC (BearSSL), the keyring,
the USB bulk path (`xhci.c`), and a simulated radio's pattern (`btsim`).
None of those is written twice.

### Data: a region or a message

*Control by message, data by shared memory*. Data frames come at the
radio's rate, so they live in a region: the driver turns each one into an
Ethernet frame and puts it in its `ethring.h` ring to `net.c`, exactly as
`e1000.c` does. **The stack never sees 802.11, and no data frame crosses a
third process.** Management and EAPOL frames are a handful a second during
a join and a beacon now and then: they go to `wifid` on a ring of their
own, `wifiring.h`, the same shape with a frame kind beside each slot.

What `wifid` tells the driver - tune to a channel, install a key, join,
leave, send this frame - goes **down the same ring, each a fixed struct in
its slot**, and the only message is the doorbell, a pulse. This said those
were messages beside a ring of frames. What decides it is order: the
station sends message 4 of the handshake and then installs the pairwise
key, and a key that overtakes message 4 has the frame sent encrypted,
which the access point cannot read; a probe queued before a tune goes out
on the wrong channel. Two channels lose that order and one ring keeps it,
and with a pulse for a doorbell `wifid` never waits on the driver after
the one call that hands the ring over (W7, 6 December 2026).

### What is C and what is Lua

Everything below the window is C: it runs on behalf of every program, and a
cipher is the kind of code whose mistakes are silent (CLAUDE.md, *Encryption
is C, all of it*). The Wi-Fi page and the arcs are Lua.

### Who may ask

`/Devices/wifi` answers the state to anyone. Join, forget and switching
off are taken only through a door init hands the Network window's process
and the Deskbar - the keyring's arrangement - since a program that can join
networks can move every other program's traffic.

### The busiest path

A download at the radio's full rate. Per frame: the radio's DMA into the
driver's buffer, the 802.11 header replaced by an Ethernet one in place
(about 30 bytes moved), CCMP already undone by the hardware, one slot in
the ring. `wifid` is not on it. With wifisim and CCMP in software, AES-CCM
over every frame is the cost, which is why the hardware's CCMP is used on a
real radio.

---

## The simulated access point (W6)

QEMU has no Wi-Fi card, and a suite needs something to join. **wifisim**
is a radio in software inside the driver process: it answers probe
requests with a beacon's contents, takes authentication and association,
and runs the authenticator's half of the four-way handshake. It offers:

- `Kosmos Open`, an open network;
- `Kosmos WPA2`, WPA2-Personal CCMP with the passphrase `kosmos-wifi`;
- later `Kosmos WPA3`.

Behind its access point is a small network of its own: a DHCP server that
hands out `10.77.0.2/24` with itself as router and resolver at `10.77.0.1`,
and an HTTP responder there, so `x86-wifi` can join, get an address, ping
the router and fetch a page, and the control - the wrong passphrase - fails
at message 3 with the reason said.

---

## Steps

- **W1. Firmware on the disk** (S-M). A Firmware package from
  `linux-firmware`, and the door drivers read a file through.
- **W2a. The link that carries** (S-M), split out on 2 December: each wire
  its own ring, a `link` word in it the driver writes (`ethring.h`), and
  the stack uses the first wire whose link is not down. A laptop with an
  Ethernet port and no cable plugged in had been holding the empty port and
  never trying the radio; now pulling the cable hands over to Wi-Fi, and
  plugging it in takes the machine back. One address at a time still,
  asked for again on each move.
- **W2. Two links in the stack** (M-L). `net.c` holds a link per wire:
  MAC, address, netmask, gateway, DHCP, ARP and state each its own. Wired
  preferred for the default route; a connection keeps the link it opened on;
  `NET_OP_INFO` names each link.
- **W3. The station** (L). `ieee80211.c`, `station.c`, `wifid` and
  `/Devices/wifi`: scans, open authentication, association, the reasons for
  a disconnection. Host tests over frames written out byte by byte.
- **W4. WPA2-Personal** (M). `wpa.c` in the Crypto Kit held to IEEE 802.11
  Annex J and RFC 3394 and 6070's vectors; `eapol.c`'s handshakes.
- **W6. wifisim** (M), and `x86-wifi` in the gate.
- **W7. The first radio** (L). `rtl8xxxu` on USB - **proved on the M700**
  with Diego's dongle, which joins his real network there (Diego, 7
  December 2026: "Wifi already joins real network in m700"); the Mac Pro
  still to try.
- **W9. The person's side** (M), from `wifi.html`. **Agreed 6 December
  2026**, the page and its four questions as recommended (Diego: "WiFi
  mockup is great", then "Yes"): a page in Network beside Ethernet and VPN;
  every network joined remembered, its password in the keyring, the
  strongest known one joined at start, and "Join when Kosmos starts" per
  network; the password asked in a sheet over the window; and a click on
  the Deskbar's arcs listing the networks and joining from there. Built in
  two parts: **W9a** the window and the Deskbar (Lua), **W9b** joining
  again at start (`wifid` reading the keyring, C).
- After Release 1, or when question 2 says: **W5** WPA3, **W8** Intel.

**Order**: W3's pure modules and W4's cryptography first (they need nothing
and are held on the Mac), with W2 beside them; then `wifid` and wifisim
together, so `x86-wifi` joins a network in QEMU; then W1 and W7 on the real
dongle; then W9.

## Built, the night of 1 to 2 December 2026

- **W3 and W4's pure modules**: `ieee80211.c`, `station.c`, `eapol.c` in
  `user/servers/wifi/`, and the Crypto Kit's `wpa.c`, each held on the Mac
  (`test_ieee80211`, `test_station`, `test_wpa`, in `host-check`).
- **W6, wifisim**: `user/drivers/net/wifisim.c`, three BSSs and the
  network behind them, held by `test_wifisim` against the real station.
- **`wifid`** (`user/servers/wifid.c`, role 40), started by init under
  `opt/kosmos/wifi`: the station over wifisim in one process, one thread
  waiting on both doors. `/Devices/wifi` (`wifiproto.h`) for everybody,
  read through `wifi.lua` and the `wifi` program at the prompt. The
  radio is the stack's third wire (`net.c`, `WIRES_MAX` 3), last in
  init's order, and it says there is an adapter only while joined.
- **Two simplifications, until W2 and W7.** The stack has one link: the
  radio is used only when no wire before it answers, so a cable and Wi-Fi
  at once is the cable alone. And data frames pass through `wifid` while
  the radio is in its process; with `rtl8xxxu` they stay in the driver.
- **W2a, the link that carries** (0.12.192): a ring per wire, `link` in
  each, the stack on the first that carries; held by `x86-wifi`'s second
  boot, an e1000e whose cable QEMU pulls out and plugs back in.
- **W1, firmware in the image** (0.12.193, `testing.md` 18.1097):
  Realtek's two files in `assets/firmware/rtlwifi/` with their licence,
  read by a driver through `user/drivers/firmware.c` by linux-firmware's
  path. In the image rather than on the disk, as `bluetooth.md` had it for
  Bluetooth's: the dongle is how a machine with no cable gets a network,
  so its firmware cannot wait for one. Intel's files wait on `release1.md`
  question 9.
- **W7's first piece**: `user/drivers/net/rtl8xxxu_decode.c`, the RTL8192FU's
  and RTL8188EUS's USB ids, firmware header and descriptors, from Linux's
  `rtl8xxxu`, held by `test_rtl8xxxu`. Next in W7: vendor control transfers
  on endpoint 0 in `xhci.c` for the registers, power-on, the efuse (the MAC
  and TX power), the firmware download, the MAC, baseband and RF tables,
  and the driver process on the bulk endpoints.
- **The mockup of W9**, `docs/wifi.html`, with four questions for Diego.
- **Who may join** is everybody with `/Devices/wifi` for now; the join
  door of its own (*Who may ask*, above) comes with W9's window.
- **The radio off and on** (0.12.264, `quicksettings.md` Q2):
  `WIFI_OP_RADIO` in `wifiproto.h`, `arg` 1 or 0. Off leaves the network
  first, then a scan or a join is refused with `WIFI_ERR_OFF` until it is
  on again, and the state is `WIFI_STATE_OFF` rather than idle, so a
  window can tell a radio turned off from one not joined. With wifisim it
  is a flag in `wifid`; with a real radio (W7) it is the driver told to
  power down. `wifi.radio(on)` and `wifi off` / `wifi on` at the prompt.
  Not kept across a restart yet: `wifid` has no preferences to read.
- **`radio` says none without one**: the reply's `radio` was 1,
  "simulated", on every machine, `opt/kosmos/wifi` or not; it is 0 now
  where no radio was asked for, so quick settings show no Wi-Fi tile on a
  machine without it.
- **W7, joining over the real radio** (6 December 2026; proved on the M700
  on 7 December, where it joins a real network): `opt/kosmos/wifi=usb`.
  - **The door**: `wifiring.h`. `wifid` makes the region and hands it to
    the USB driver once, on `WIFI_RADIO_OP_ATTACH` through a door init
    gives both; after that it pushes requests down the ring and pulses
    `WIFI_PULSE_KICK`, and the driver pulses `/Devices/wifi` with
    `WIFI_PULSE_RADIO` (a radio came or went: its address and generation
    in the ring) and `WIFI_PULSE_MORE` (frames in `up`, a request done).
    The driver is on its eighth endpoint for this, the most a thread may
    wait on; the radio's data needs none more.
  - **The data**: the stack's existing USB wire, `FRAMES_EP`. With no
    Ethernet adapter in a socket, the radio is the adapter there,
    802.11 made Ethernet and back inside `xhci.c` (`ieee80211.c`'s
    `to_ethernet` and `from_ethernet`, linked there), its link up only
    while joined. So `WIRES_MAX` stays 3, and `wifid` offers the stack no
    wire of its own under `usb`. An adapter plugged in while the radio
    has the wire waits until the radio is unplugged.
  - **The radio is the station's once the bring-up's sweep is over**:
    then frames heard go to whoever they are for - management and EAPOL
    up the ring, other data to the stack while joined - and nothing is
    swept again.
  - **Joining, leaving and keys are stepped** in `rtl8xxxu.c`, as the
    bring-up and a tune are: `rtl_stepper_join`, `_leave` and `_key`.
    The driver takes nothing more from the ring while one runs.
  - **Keys in the chip's CAM**, as Linux's `rtl8xxxu` puts them, with the
    CCMP header written by the driver (mac80211's GENERATE_IV) and the
    chip encrypting and adding the MIC on the way out, decrypting on the
    way in; the driver takes off the header and MIC and checks the packet
    number per TID, as mac80211 does for a frame the hardware decrypted.
    CCMP only: a network whose group cipher is TKIP is refused with a
    line in the log.
  - **Left for later**: rate adaptation (data at a fixed 24 Mbit/s;
    Linux runs the 8188E's in software), TKIP, protected management
    frames, the radio told to power down by `WIFI_OP_RADIO`, and
    `rtl_dev_stop` stepped.

## W8: Intel's AX200 to AX211, on `iwx`'s model

Begun 2 December 2026, for the ThinkPad T14, whose AX201 is PCI `8086:a0f0`
(OpenBSD's `WL_22500_3`), a CNVi radio inside Tiger Lake. OpenBSD's `iwx`
(`sys/dev/pci/if_iwx.c`, about 12,000 lines) is the model: it is one file
that a person can read top to bottom, and Linux's `iwlwifi` says the same
things across forty.

**What the chip is.** A small computer of its own. Its firmware, from
linux-firmware, does the 802.11 work itself: it scans when told to, keeps
the radio on a channel through a *session*, sends management frames it is
handed, holds stations and keys, and does CCMP. The driver speaks to it in
commands on a ring and hears notifications and received frames on others.
For the T14 the file is `iwlwifi-QuZ-a0-hr-b0-77.ucode` (`iwx`'s
`IWX_QUZ_A_HR_B_FW`), 1,406,720 bytes, version 77.1020930604.0: 14 LMAC
sections, 15 UMAC, 20 of paging, and no IML, which this family does not
use. Intel's `LICENCE.iwlwifi_firmware` permits it to be carried,
unmodified, with its notice, as the Bluetooth file is.

**How it fits the station.** `station.c` is written for a radio that tunes,
listens and sends whatever it is given. The AX201 is not that radio, and
the driver translates, so `station.c` does not change:

- *tune to c and listen*, while scanning: a one-channel firmware scan
  (`UMAC scan`), the beacons and probe responses handed up as heard frames.
  The firmware sends its own probes; the station's are dropped.
- *tune to c*, then an authentication frame: the firmware is told the
  network - a PHY context on that channel, a MAC context for the BSSID in
  the frame, a binding, the station, a session that keeps the radio there
  (`iwx_auth`'s order) - and then the frame goes out by the TX command.
- the association response heard: the MAC context marked associated, with
  its AID.
- *install a key*: `ADD_STA_KEY`.
- data, EAPOL among it: the TX command, and received frames off the RX
  queue, CCMP undone by the chip.

**Steps**:

- **W8a. The firmware file** (S). `user/drivers/net/iwx_decode.c`: the TLV
  file read - its version, its LMAC, UMAC and paging sections split at the
  two separators, the capability and API bits, the command versions, the
  scan channel count - held to the real file by `tools/test_iwx.c`. The
  file in `assets/firmware/iwlwifi/` with its licence.
- **W8b. Alive** (M). BUILT in 0.12.199, to be proved on the T14.
  `user/drivers/net/iwx.c`, a driver process, init's role 41: the radio
  found as a device kind of its own (`DEV_INTEL_WIFI`, PCI's "other
  network" subclass, Intel's), BAR 0 and MSI, the NIC's power-up
  (`iwx_start_hw`), the firmware's sections each copied to a page of its
  own, the *context info* that points at them, the CPU started, and the
  chip's ALIVE read off the receive ring (`iwx_decode.c`'s
  `iwx_rx_packet` and `iwx_alive_read`, the T14's file saying version 6).
  Proved on the T14 by `iwx: alive, firmware 77.3cda2a2c.0` in `log
  iwx`; every way it can stop says where, with four registers. Once the
  firmware runs the process keeps its memory and stays, since the chip
  may still write to it.
- **W8c. A controller** (M). BUILT 8 December, to be proved on the T14.
  After alive the driver sends `iwx_init_hw`'s commands one at a time on
  the command queue: the extended init configuration, NVM access
  complete (which also waits for INIT_COMPLETE_NOTIF), the NVM read, the
  antennas, Bluetooth coexistence, the SoC configuration, DQA when the
  file offers it, the power table, and the regulatory domain when LAR is
  on. `user/drivers/net/iwx_ctl.c` decides each command and reads each
  answer, with no registers in it, so `tools/test_iwxctl.c` runs the
  whole sequence on the Mac against `iwxsim.c`, the firmware's side in
  software: both NVM versions, the skips, a refused command, an answer
  at the wrong slot. A command's bytes go in a 512-byte slot beside the
  queue, its TFD splits them after 20 bytes, and the write pointer moves.
  The MAC address comes from the CSR straps, or the OTP where the straps
  hold none, as `iwx_set_mac_addr_from_csr` reads it. Proved on the T14 by
  `iwx: ready, 2.4 and 5 GHz, 11ax, ...` and `iwx: MAC address ...` in
  `log iwx`; a command unanswered for a second stops it, naming the
  command.
- **W8d. A scan** (M). BUILT 8 December, to be proved on the T14. The
  init sequence ends as `iwx_init_hw`'s does, with the scan configuration
  and the beacon filter off; then, once ready, the driver asks for a
  passive UMAC scan of every channel the NVM allows - version 14 of the
  request, which OpenBSD sends to the T14's firmware and its version 15
  alike. The request is 1940 bytes, too long for a command's 512-byte
  slot, so it goes in a page of its own beside them; one command is in
  flight at a time, so one page is enough. The chip hands back each frame
  it hears as an RX_MPDU packet on the receive ring, a 48-byte descriptor
  with the channel and each chain's energy, then the frame
  (`iwx_mpdu_read`, OpenBSD's `iwx_rx_mpdu_mq`); each beacon is read with
  `ieee80211.c`'s `ieee80211_parse_beacon`, the same reader `wifid` and the
  Realtek driver use, and each network is logged once. Scan complete, or
  the iteration's, ends it. `user/drivers/net/iwx_scan.c` builds the
  commands and reads the frames, with no registers in it. Proved on the
  T14 by `log iwx` naming the networks around it, and `iwx: scan
  complete, N networks from M beacons`.
- **W8e. The radio's door** (M), shared with W7: `wifiring.h`, a ring of
  management and EAPOL frames between a driver process and `wifid`, with
  the station's requests - tune, key, join, leave - in the same ring
  (*Data: a region or a message*) - so `wifid` drives a real radio in
  another process as it drives wifisim in its own. Built for W7; `iwx`
  takes the same door. **BUILT 8 December**, scanning only: with
  `opt/kosmos/wifi=intel`, init hands `iwx` the radio's two endpoints the
  Realtek driver gets, and `wifid` takes the radio in a driver whichever
  driver it is. After its first full scan `iwx` publishes the radio on the
  ring - its address, 8086 and the card's id - and serves the station's
  requests: a tune is a one-channel firmware scan, its beacons handed up
  as heard frames; a frame to send (a probe) is dropped, since the
  firmware sends its own; a leave is done. Joining is W8f's: until then
  the authentication frame is dropped as a probe is, so `wifi join` hears
  no answer, and a key or a join is refused. Proved in the gate by `x86-wifi-intel`
  (`testing.md` 18.1214), and on the T14 by `wifi scan` naming the
  networks around it.
- **W8f. Joining** (L). The translation above, then data on an `ethring.h`
  ring to `net.c`, WPA2's keys in the chip. Proved on the T14 by an
  address from the router and a page in JetSki.
  In four parts, each walked against `iwxsim` in the gate:
  - **W8f1.** The firmware told the network, in `iwx_auth`'s order: a PHY
    context on the channel, a MAC context for the BSSID, the binding, the
    station, and a session that keeps the radio there. The commands are
    built in `iwx_join.c`, with no registers, and held byte by byte by
    `tools/test_iwxctl.c`. **BUILT 8 December** (`testing.md` 18.1215). The
    T14's firmware takes the PHY context at version 4 with the wide
    channel form, so its receive chains go in RLC_CONFIG v2. The MAC
    context's EDCA is zero until the access point gives its own, as
    net80211's station starts. Short preamble and slot follow the
    network's capability, and are always on at 5 GHz. The driver keeps
    every network's beacon from its scans, and the station's
    authentication frame names the one to join. A leave removes all five
    in `iwx_deauth`'s order, skipping the session if the firmware has
    already ended it. `wifid` now sends a leave after a failed join as
    well as after a link that went down, since this radio is told the
    network before any frame goes out.
  - **W8f2a.** The management queue and the TX command: the station's
    authentication and association frames go out, and the answers come
    back up the ring. **BUILT 8 December** (`testing.md` 18.1216). The
    join adds the queue with SCD_QUEUE_CONFIG_CMD v3 (station 0, TID 15,
    256 slots), and the leave drains the station, flushes, undrains and
    removes the queue before the station, as `iwx_flush_sta` does. A
    frame is a 4-byte header, `tx_cmd_gen2` and the 802.11 header in one
    buffer, its body in another, sent at the network's lowest basic
    rate on antenna A. The authentication frame waits while the firmware
    is told the network, and goes out when it knows it. Once joined, the
    frames the chip hears go up the ring as during a scan. `iwxsim` reads
    a frame off its TFD as the chip reads it and refuses one whose
    lengths, byte count or rate are wrong; `wifisim`'s air now listens
    for whichever radio is on it.
  - **W8f2b.** The join finished: ADD_STA updated, the MAC context marked
    associated with its association ID and DTIM, SF_CFG, the multicast
    filter, power and TLC rate scaling, as `iwx_run` does. `wifi join` on
    an open network then associates. **BUILT 8 December** (`testing.md`
    18.1217). `wifid`'s JOIN carries the association ID, and the driver
    takes the network's newest beacon for the DTIM's time: its TSF, the
    TIM's count and period, which the one 802.11 parser now reads, and
    when the chip heard it, the receive descriptor's `gp2_on_air_rise`.
    Once associated with a DTIM period, the MAC context stops letting
    beacons in, as OpenBSD's does. Power save stays off. A leave from an
    associated network first turns the smart FIFO and the beacon filter
    off and marks the MAC context disassociated, as `iwx_run_stop` does,
    then goes on as from a join.
  - **W8f3.** Keys and EAPOL, so WPA2 joins. **BUILT 8 December**
    (`testing.md` 18.1218). The T14's firmware has SEC_KEY_CMD v1, so
    keys go in as OpenBSD's `iwx_mld_set_sta_key_cmd` puts them: 80
    bytes, station 0, the key id, CCMP and, for a group key, multicast.
    The firmware is told it is associated when the network's
    association response is heard, as net80211 moves to RUN there, so
    EAPOL and the keys come after it; `wifid`'s JOIN, sent once the
    handshake is done, is the link coming up. While the firmware is
    being told of the association or given a key, the station's
    requests wait in the ring in their order, so the pairwise key never
    overtakes message 4. EAPOL goes on the management queue. Once the
    firmware holds the pairwise key, a data frame is sent with its
    Protected bit set and without ENCRYPT_DIS, and the firmware adds
    the CCMP header and MIC. A frame heard comes back decrypted with
    its CCMP header kept and the MIC gone; the driver checks the
    status, takes the header and any padding out, and holds the packet
    number against replay per key and TID, as `iwx_ccmp_decap` does. A
    leave removes the keys first, pairwise then group, as `iwx_deauth`
    does. `iwxsim` puts the keys into `wifisim`'s radio side, seals
    only what the TX command says to, refuses a data frame in the
    clear under a pairwise key, and hands an opened frame back with
    the packet number `wifisim` now keeps.
  - **W8f4.** Data: the stack's `ethring.h` door on `iwx`, frames turned
    between Ethernet and 802.11 in the driver. A lease, a ping and a
    page, as `x86-wifi` has over wifisim. **BUILT 8 December**
    (`testing.md` 18.1219). Init hands `iwx` a fourth endpoint under
    `wifi=intel`, a wire, and gives the stack that wire last of its
    three. `iwx` answers ATTACH and SEND on it as `e1000` does, and the
    link is up from the station's JOIN to its LEAVE. A heard data frame
    other than EAPOL goes to the stack as Ethernet
    (`ieee80211_to_ethernet`), and one in the clear once the pairwise
    key is held is dropped. The stack's frames become data frames to the
    access point (`ieee80211_from_ethernet`) with the driver's own
    sequence numbers, which mac80211 and not the firmware gives a frame
    without QoS, and go on the one queue OpenBSD sends every frame
    without QoS on. Once associated a data frame's rate is left to the
    firmware's rate scaling. The QoS data queues, and aggregation, are
    not written: the station does not ask for WMM. `iwxsim` now lets a
    group frame in by its transmitter, since a frame from the
    distribution system carries its source in the third address.
- **W8g. iwxsim** (M). The chip's side of the command and notification
  protocol in software, behind `iwx.c`'s transport, as `btsim` is for
  Bluetooth: so `x86-wifi` walks W8c to W8f in the gate. The registers and
  the DMA can only be proved on the T14. **W8c's part BUILT 8 December**: with
  `opt/kosmos/iwx=simulated` and no Intel radio, `iwx.c` reads the real
  firmware file, takes the T14's AX201 from the device table, and sends
  the init sequence to `iwxsim` in place of the command queue, reading its
  answers as the receive ring's. `x86-wifi` boots with the word and finds
  `iwx: ready, 2.4 and 5 GHz, 11ax, 48 channels, 2 antennas, country US`
  and the simulated MAC address in `log iwx`. **W8d's part BUILT 8
  December**: the air behind `iwxsim` is `wifisim`'s, the three networks
  W7's tests join. A scan request is walked one channel a step, tuning
  `wifisim`, passing a 110 ms dwell and wrapping each frame it hears as an
  RX_MPDU packet, then both completion notifications; `x86-wifi` finds
  `Kosmos Open` on channel 1 and `Kosmos WPA2` on 6 and 11 in `log iwx`.
  **W8e's part BUILT 8 December**: `iwxsim` runs for as long as the
  driver does, so `x86-wifi-intel` boots with `wifid` over `iwx` and
  `wifi scan` hears the three networks through one-channel scans.
  W8f's join uses the same air.

## W7b: the RTL8192FU (0.12.317)

The dongle Diego plugged into the M700 on 8 December is an RTL8192FU,
`0bda:f192`. It arrives as a driver CD, `0bda:a192`, and switches itself
about ten seconds later. `rtl8xxxu.c` brings it up beside the 8188E in
Linux's order, each difference named by the function in `8192f.c` it
follows:

- **Two radio paths.** `rf_read`, `rf_write` and `rf_mask` take a path,
  and `RF_PATH` holds each path's baseband registers. The read edge is
  always path A's, as Linux's is.
- **The efuse.** Wi-Fi's half selected in `REG_EFUSE_TEST` first; the MAC
  at 0x107, each path's power at 0x10 and 0x3A, the crystal at 0xB9. The
  kfree bytes at 0x1EA to 0x1EE are read once at probe, while the efuse
  is open, where Linux reads them on every channel change.
- **Power.** `rtl8192fu_power_on`'s disabled-to-emu and emu-to-active,
  and `power_off`'s way back at stop.
- **The firmware.** The hardware report asked before the download and
  waited for after it, HMTFR cleared, and `reset_8051`'s own sequence.
- **Setup.** The page table filled by the chip, 256-byte pages,
  `TRXDMA_CTRL` written 32 bits wide, `init_burst` and aggregation off,
  filter maps in place of the multicast registers, and no interrupts.
- **The channel.** The CCK filter, both paths' channel and 20 MHz, the
  clocks and DFIR, and the kfree trim for the channel's third of the band.
- **Joining.** Macid 0's rates go to the firmware, which adapts the rate
  itself: 0xFFF, every 11b and 11g rate until HT arrives.

IQ calibration is left out, as on the 8188E.

**On the M700, 9 December (0.12.318).** The dongle has four bulk OUTs.
`xhci.c` keeps rings for three and refused it; Linux sends on three at
most whatever the count, so the first three are configured and the rest
left alone. It then came up and swept, but joins failed: the router did
not answer authentication, or gave up on the handshake with reason 15,
which Kosmos reports as a wrong password. On the 8192F a data frame
leaves its rate to the firmware, and the firmware has no rates for the
access point until `rtl_dev_join`, which `wifid` sends after the
handshake. Linux sets them at association, before EAPOL. So a data frame
sent before the join now carries the driver's rate (`driver_rate`,
24 Mbit/s, six retries), as management frames do. With that the join
took 113 ms, and with the cable out the machine took an address over
Wi-Fi, pinged, looked names up and fetched an HTTPS page. A join's
frames are now said in the log both ways until the link is up.

## W9b: a remembered network joined by itself (0.12.323)

`wifid` holds the keyring's `wifi` door, the same one Network and the
Deskbar are handed, as its fifth capability. While the station is idle,
the radio is on and nobody left on purpose, it reads the remembered
networks whose "Join when Kosmos starts" is on, scans, and joins the
strongest one heard. It looks again every 30 seconds while it is not
joined, so the same code joins at start and after a router sends the
machine away.

- **The keyring is read on a thread of its own**, the keeper, as the
  Bluetooth stack reads its link keys (`testing.md` 18.1098). Init starts
  the keyring after `wifid`, and on a machine with a login password the
  keyring answers "locked" until the password is typed; the station asks
  again every five seconds and goes on answering its door meanwhile.
- **A person's choice wins.** Leave, or the radio turned off, stops it
  until the person joins a network or turns the radio on. After a person's
  own join it waits 30 seconds, so a refused password can be typed again
  before another network is joined instead. A remembered password the
  router refuses is not tried again by itself.
- **Tested** by `x86-wifi-window`'s N9: `service restart wifid`, as at
  boot, and the open network remembered in N2 is joined with no window
  open ("wifid: joining Kosmos Open, remembered"). With `auto_tick` never
  called it fails, "did not join the remembered network by itself".

## Every radio (0.12.333 and 0.12.334)

Diego, 10 December 2026, after the T14 netbooted and found no Wi-Fi:
"why we need to specify each driver at boot?", "so we have 1 generic
image that works in t14, m700, macpro, etc". So the radio is found rather
than named. init's `wifi_radio` answers `intel+usb` on a machine whose bus
has an Intel network controller of the "other" subclass (0x0280) and `usb`
otherwise. `opt/kosmos/wifi` still overrides it, with `simulated`, `usb`,
`intel`, `intel+usb` or `off`.

With `intel+usb` the station is handed both doors, the USB driver's and
the Intel driver's, and makes a ring for each. It attaches every radio
when the first pulse arrives and again whenever a radio says it came or
went, and the first ring that says the radio is ready is the one the
station uses. If that radio goes and another is ready, the station moves
to it. A driver that refuses the attach, or whose process is gone, is not
asked again.

The attach is the one call the station makes to a driver, so a driver
must always answer it. `iwx` did not: after a failure it reset the chip
and slept for ever, keeping its pages for the chip's DMA. It now marks
the radio gone in the ring and keeps answering its door, with no radio to
offer.

Since 0.12.525 it also starts the firmware again, after a second at first
and up to a minute if it keeps stopping, and answers the network stack's
door all along (`testing.md` 18.1434). A network that changes channel is
handled the same way: the firmware is started again and the network
joined on its new channel.

`x86-wifi-both` boots with `intel+usb` and the Intel chip simulated. QEMU
has no dongle, so the USB radio never becomes ready and the station has to
take the Intel one by itself: the scan, the joins, a lease, a ping and a
page all go through it. With the second door withheld, 19 of its 21
checks fail.

## The permanent tests

- `tools/test_wpa.c`: the cryptography against the published vectors.
- `tools/test_ieee80211.c` and `tools/test_station.c`: frames built and
  read, malformed ones refused, and the station walked through an open
  join, a WPA2 join and a wrong password.
- `x86-wifi`: wifisim, a join, a lease, a page; and the wrong password
  failing with its reason.
- `x86-net` and the stack's other suites unchanged by the second link.

---

## W9: a café's sign-in page (0.12.504)

A café's or a hotel's network answers every web page with its own until a
person has signed in. When the Deskbar sees an **open** network joined, it
starts `signin`, a program, so the bar never waits:

1. it waits for the network's address, and does nothing where a cable is in use;
2. it asks for `http://nmcheck.gnome.org/check_network_status.txt`, a page GNOME keeps
   for this, which says one known line (`user/lib/signin.lua`);
3. the known line is the internet, and nothing is said. Another page, a redirect or
   status 511 is the network's own answer, and a notification says the network needs
   a sign-in, with **Sign in**, which opens the page in JetSki. An error says neither,
   and it asks again, ten times at most.

**What this tells somebody else**: GNOME's server sees an address and "Kosmos" with
its version, each time an open network is joined. A network with a password is not
checked, so a hotel's that has both a password and a sign-in page is not found.
Neither is DHCP's own option for the page's address (RFC 8910) read.

*Checked*: `x86-wifi-signin`, on wifisim, and `test_signin.lua`. No real café yet.

---

## The T14's radio in use, and what makes it faster (0.12.519)

Measured on the T14 on 29 and 30 December (`testing.md` 18.1427): the AX201 joins by itself 17 s after the start,
prefers an access point on 5 GHz that it hears clearly, tries the next of the same name when one refuses or does not
answer, and brings 9 Mb/s with replies in 4 ms.

What holds it at 9 Mb/s is one frame at a time. The access point sends each at 54 Mb/s, the fastest rate the station
offers, and the network stack answers every one with a frame of its own. In order:

- **W11a. 802.11n, receiving - built in 0.12.520**, 9 to 24 Mb/s on the T14 (`testing.md` 18.1428). The station offers HT20 and says so to the firmware; the driver answers the access
  point's request to send in bundles (ADDBA), allots the receive queue's reordering in the firmware, and hands frames
  up in order. This is where most of the speed is.
- **W11b. One acknowledgement for two segments - built in 0.12.520**, in the network stack, as RFC 1122 allows, which every radio gains
  from.
- **W11c. Both antennas**, 40 and 80 MHz, and 802.11ac's rates.
- **W11d. Sending in bundles**, for uploads and sharing.
