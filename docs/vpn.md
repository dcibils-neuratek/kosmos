# A VPN for Kosmos: WireGuard, as a tunnel the stack routes through

Diego, 28 November 2026: "How hard is to implement a VPN client for
kosmos?", and then "Write the VPN design". Designed the same day, and
**agreed** - every recommendation, decision 8 among them (*Decisions*
below): "Go head with your recommendations". The windows are
`docs/vpn.html`, the diagram `docs/vpn-architecture.png`, drawn from
`docs/vpn-architecture.html`.

**In short.** A VPN carries everything this machine sends through an
encrypted tunnel to a server somewhere else, so the network you are on - a
café's Wi-Fi, a hotel's, your provider - sees only that you talk to that
server, and the sites you visit see the server's address rather than
yours. Kosmos's would speak **WireGuard**, the protocol Mullvad, Proton,
Tailscale and most providers now offer: one handshake, one packet format,
no certificates and no cipher to negotiate. A person imports the `.conf`
file their provider gives them, switches it on in **Network**, and a
shield-shaped key in the Deskbar says it is on.

Inside, it is **a process of its own, `wgd`, that the network stack treats
as a second interface**: a packet bound for the tunnel goes into a ring to
`wgd`, which encrypts it and sends it to the server as UDP through the
stack's real interface. The cryptography is the Crypto Kit's, which already
has ChaCha20, Poly1305 and X25519; what is new there is BLAKE2s and
HChaCha20. **The hard part is not the cryptography. It is the stack
learning that it has two interfaces**, which today it does not: `net.c`'s
`next_hop` says so in as many words ("a routing *table* is what you need
when there is more than one, and there is not").

It is the line a private window's start page says it cannot change -
"your address, from the sites you visit". A VPN changes it for every
program at once; Tor (`private.md` P5) would change it for one window, and
from the VPN's provider too.

---

## Feature set

What a person can do with it:

1. **Add a VPN from its provider's file.** Every WireGuard provider hands
   out a `.conf` file - an `[Interface]` with a private key and an
   address, a `[Peer]` with the server's key, address and port. *Add from
   file* in Network's VPN page reads it, keeps the private key in the
   keyring and the rest as a file in `/Home/Settings/VPN`, and the file
   itself can be thrown away. A file opened from Tracker does the same
   (its file type, `.conf` with a `[Peer]` in it).
2. **Make one by hand**, for a server of your own: *New*, which makes a
   key pair here, shows the public key to copy to the server, and asks for
   the server's key, address and port. The same fields edit an imported
   one.
3. **Switch it on and off** - in Network, and from the Deskbar's VPN key,
   which a click opens to the same switch and the list of VPNs. One VPN is
   on at a time.
4. **Everything through it, or only some addresses.** The `.conf`'s
   `AllowedIPs` decides: `0.0.0.0/0` is everything (a *full tunnel*, the
   provider's usual file), a list of networks is only those - a home
   network or an office reached from outside (a *split tunnel*). Shown as
   *Everything* or *Only these networks* with the list.
5. **Its names asked through it.** While a full tunnel is on, DNS goes to
   the VPN's DNS server (the `.conf`'s `DNS =`), through the tunnel, so the
   network you are on does not see the names you look up either.
6. **Nothing leaks around it** (decision 3): while a full tunnel is meant to
   be on and is not up - the server not answering, the machine waking, the
   network changing - nothing leaves this machine except to the VPN's
   server. Off by a switch, *Block traffic when the VPN is down*.
7. **See that it works.** Network's VPN page: connected or not, since when,
   the server and its address, the address this machine has inside, the
   last handshake ("12 seconds ago"), bytes each way. The Deskbar's key is
   filled while connected, hollow while connecting, struck through while
   traffic is blocked.
8. **Come back by itself.** A VPN that was on is on again after a restart
   (decision 4), and reconnects when the network changes - WireGuard has no
   connection to lose, so this is the next handshake, not a dial-up.
9. **At the prompt**: `vpn` lists them, `vpn on <name>`, `vpn off`, `vpn
   status` - the same door the window uses.

What it does not do, said in the VPN page's own words: it does not hide
what you do from the VPN's provider, who sees what your network used to;
and it does not stop a site recognising you by a cookie or a fingerprint,
which is what a private window is for.

---

## The architecture

### At a glance

```
 programs, JetSki, Mail ...           Network (Lua)     the Deskbar (Lua)
        |  the Network Kit                 |  /Network/VPN     |  indicators.lua
        v                                  v                   v
 +---------------------------- net.c, the stack (C) ---------------------------+
 |  TCP / UDP / DNS                                                             |
 |  route: the tunnel's networks -> tun0;  the VPN server, and the rest -> eth0 |
 |  eth0: ARP, Ethernet           tun0: IP packets, no link layer               |
 +------------------------------------------------------------------------------+
        |  eth ring (frames)                 |  tun ring (packets)   ^ UDP bound port
        v                                    v                       | (the Network Kit's ring)
   the card's driver                  wgd (C) - WireGuard ------------+
                                      handshake, keys, counters, timers
                                      the Crypto Kit: ChaCha20-Poly1305, X25519, BLAKE2s
                                      the keyring: its private key, door `vpn`
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| ChaCha20, Poly1305, X25519 | the Crypto Kit (`user/kits/crypto/crypto.c`), RFC vectors | there |
| **BLAKE2s**, its HMAC and HKDF; **HChaCha20** and XChaCha20-Poly1305 | the Crypto Kit, RFC 7693 and the XChaCha draft's vectors, in `tools/test_crypto.c` | new in a kit that has a door already |
| **WireGuard itself** - Noise IKpsk2, the transport, the replay window, the timers, the cookie | **the WireGuard Kit**, `user/kits/wireguard/`: no I/O, given bytes and a clock and handing back bytes - so `wgd` runs it on Kosmos and `tools/test_wireguard.c` runs it on the Mac against a reference peer | **new kit** (decision 1: another program could want it - a Linux sandbox's network, a remote screen over a tunnel) |
| **`wgd`**, the tunnel's process | `user/servers/wgd.c`: holds the kit's state, a tun ring to the stack, a UDP port bound through the stack | **new server** |
| **A second interface, and routing between them** | `net.c` | **changed, the big piece** |
| **`tun` ring** | `user/include/tunring.h`: `ethring.h`'s shape - slots, two SPSC rings - holding IP packets rather than frames | new header |
| **`vpnproto.h`**, `/Network/VPN`'s declared shape | on, off, status, the list | new header |
| The private key | **the keyring**, a new kind and door, `vpn`, held by `wgd` alone (`keyring.md`: "later kinds are later doors") | a door |
| The `.conf` reader and writer | **`wgconf.lua`**, a library: Network, the prompt's `vpn` and Tracker's file type all read the one format | new library |
| The window | **Network** (`user/bin/apps/network.lua`), a *VPN* page beside the card's (decision 2) | changed |
| The indicator | `indicators.lua` and the Deskbar, as the network's own | changed |
| The prompt | `vpn`, a program | new |

### Why `wgd` is a process, not part of the stack

The stack could do it all: WireGuard in `net.c`, a packet encrypted where
it is routed, no ring and no second crossing. It is the faster shape, and
recommended against (decision 1), for what it would put where:

- **The keys.** `wgd` holds the private key and the session keys; the
  stack, which every program talks to, holds none of it. A bug in the TCP
  path cannot read a key it never had.
- **The parser.** A handshake message is bytes from anywhere on the
  internet, parsed by code that must be exactly right. In `wgd` a mistake
  there ends `wgd`, and the supervisor starts it again; in `net.c` it ends
  the network.
- **The authority.** `wgd` gets one bound UDP port and the tun ring, not
  the card. It cannot see another program's packets except those routed to
  it, which is what a tunnel is for.

**What it costs**: every packet through the tunnel crosses the stack twice
(once as the inner packet into the tun ring, once as `wgd`'s UDP datagram
out of the bound port) and `wgd` once - two more copies of each packet and
two more wakes. At the M700's gigabit that is measured in V4 before it is
accepted, and `wgd`'s loop folds into `net.c` if the number says so; the
kit is what makes that move cheap, since the protocol is the same code
either way.

### The stack, with two interfaces

What changes in `net.c`, and it is most of the work:

- **An interface is a thing there are several of.** Today the address, the
  netmask, the gateway, the MTU and the ring are one set of fields in
  `net`; they become one `struct iface` each, `eth0` and `tun0`. `tun0` has
  an address (the `.conf`'s `Address =`), an MTU (1420 - WireGuard's 60
  bytes of headers inside an Ethernet 1500 - or the `.conf`'s), and no ARP
  and no Ethernet header: what goes into its ring is an IP packet.
- **`next_hop` becomes a route lookup**: a short table, longest prefix
  first - the VPN's `AllowedIPs` to `tun0`; **the VPN server's own address
  to `eth0`, always**, or `wgd`'s datagrams would be routed into the tunnel
  they make; the local subnet to `eth0`; everything else to the default,
  which is `tun0` in a full tunnel and `eth0` otherwise. Eight entries is
  more than a desktop ever has, and the table grows as the others do.
- **The source address follows the route**: a connection made through
  `tun0` is from `tun0`'s address. A connection open before the tunnel
  came up keeps its own address and route until it closes - moving it
  would break it - which is why switching a VPN on is followed by Network
  saying *Connections opened before stay outside it until they close*.
- **DNS follows the tunnel**: while a full tunnel is up, `net.dns` is the
  VPN's, and the old one comes back when it goes down.
- **The kill switch** is one rule in the route lookup: while the tunnel is
  meant to be up and is not, a packet routed to `tun0` is dropped and
  counted rather than given to `eth0`. Nothing else is needed.
- **The MSS** of a connection through `tun0` comes from `tun0`'s MTU, as
  `eth0`'s does from its own (`path_mtu` already exists for this).
- **IPv6**: the stack has none ("there is no IPv6 here"), so a provider's
  `::/0` is noted and ignored, and nothing can leak over IPv6 because
  nothing speaks it. When IPv6 arrives, the tunnel carries it first.

### Data: a region or a message

The rate decides, as always. **Packets travel in regions**: the tun ring
between the stack and `wgd` (new, `tunring.h`), and the bound UDP port's
ring that the Network Kit already uses (`NET_OP_UDP_BIND`). **Messages
carry control only**: `/Network/VPN`'s on, off and status (`vpnproto.h`),
`wgd`'s "the tunnel is up, its address is this" to the stack, and the
keyring's one answer at start.

### What is C and what is Lua

C: the WireGuard Kit, `wgd`, the stack's change, BLAKE2s and HChaCha20 -
everything on the packet path and every byte of cryptography. Lua: Network's
VPN page, the Deskbar's key, `wgconf.lua` (a `.conf` is lines of `key =
value`, read once), and `vpn` at the prompt.

### The busiest path: a packet out through the tunnel

```
 a program's TCP segment
   -> net.c: route lookup, tun0                      a few comparisons
   -> tun ring                                        one copy, ~1.4 KB
   -> wgd woken; counter, ChaCha20-Poly1305           the time is here
   -> its bound UDP port's ring                       one copy
   -> net.c: route lookup, eth0 (the server's route); IP, Ethernet
   -> eth ring -> the driver -> the wire              as any datagram
```

And in, the other way, with the counter checked against the replay window
before anything is decrypted. **Where the time goes**: ChaCha20-Poly1305 is
the only real work - about 1 cycle a byte vectorised on a modern core, 1.5
µs for a full packet, 1 Gb/s on one core with room over - and the Crypto
Kit's ChaCha20 is scalar today, so it gets the vector unit (`CLAUDE.md`:
"a loop over pixels, samples or bytes is written for the vector unit")
in V2. The two extra copies are memcpy of 1.4 KB, tens of nanoseconds each.
The wakes are the cost to watch: a ring per packet, at 80,000 packets a
second, is batched as the eth ring is - `wgd` drains everything waiting
before it sleeps again.

---

## Steps

Each leaves a permanent test. QEMU's network carries a real WireGuard peer
on this Mac - `wireguard-go` in user space, or a Python peer of the test's
own, decision 5 - so nothing waits for hardware.

- **V1. BLAKE2s and HChaCha20 in the Crypto Kit**, with HMAC-BLAKE2s, the
  HKDF WireGuard uses, and XChaCha20-Poly1305. **Test**: RFC 7693's and the
  XChaCha draft's vectors in `tools/test_crypto.c`, natively and through
  Rosetta. **Control**: a vector's byte changed, FAIL.
  **Built, 0.12.120** (`testing.md` 18.1037): the ChaCha20-Poly1305 AEAD
  as a door of its own too, held to Wycheproof's ChaCha20-Poly1305 and
  XChaCha20-Poly1305 files, and BLAKE2s, HMAC and HKDF to Python's
  `hashlib` and to WireGuard's initial chaining key; five controls, each
  the kit broken in one place.
- **V2. The WireGuard Kit**, on the Mac only: the handshake, transport
  data, the replay window, rekeying after two minutes or 2^60 messages,
  keepalive, the cookie reply under load; ChaCha20 on the vector unit.
  **Test**: `tools/test_wireguard.c` against the WireGuard paper's and the
  kernel's own test vectors, then a handshake and a thousand packets each
  way with a reference peer on this Mac. **Control**: a peer with the wrong
  public key - no session.
  **Built, 0.12.121** (`testing.md` 18.1038): the kit, `user/kits/wireguard/`,
  held to itself on a test's clock and to wireguard-go (`tools/wgpeer`) in
  both directions, with and without a pre-shared key, a handshake in about
  25 ms; ChaCha20 four blocks at once, a packet sealed in 1.77 µs. The
  paper and the kernel have no fixed vectors for a handshake - every one
  is made of fresh ephemeral keys - so the reference is wireguard-go
  itself, and the replay window is held to a model of it.
- **V3. Two interfaces in the stack.** `struct iface`, the route table,
  source addresses by route, DNS by route, the kill switch - with `tun0`
  driven by a test process that echoes packets back, no cryptography yet.
  **Test** (`x86-tun`): a TCP connection routed through the echoing
  `tun0`; the server's own address still through `eth0`; the kill switch
  dropping a packet when the tun is down. **Control**: the route table's
  server entry removed, and the datagrams loop into the tunnel, FAIL.
  Every network suite runs too: this is the stack.
  **Built, 0.12.122** (`testing.md` 18.1039): `NET_OP_TUN` and
  `NET_OP_TUN_STATE`, `route_for` in front of `next_hop`, the source, the
  MSS and DNS following the route, a TCP connection keeping the interface
  it opened on, and the kill switch refusing a connection at once. Two
  things are not as drawn above. The tun ring is the datagram ring a
  bound UDP port already has, so there is no `tunring.h`. And there is no
  `struct iface`: the card's fields stay, and the tunnel has a small state
  of its own beside them. Writing the test found an older bug, a SYN-ACK
  whose timer ran out never sent again, now fixed. Left for V4: the
  operation open only to `wgd`, and the tunnel taken down when `wgd` dies.
- **V4. `wgd`**, the kit and the two rings, started by `/Network/VPN`;
  the private key from the keyring's `vpn` door. **Test** (`x86-vpn`): a
  WireGuard peer on this Mac, as in V2, with a web server behind it at an
  address only the tunnel reaches; JetSki opens a page there, and the page
  came through the peer; a name resolved through the tunnel; the peer
  stopped, and nothing leaves but handshakes to it. **Measured**: a
  download's rate through the tunnel against the same without it, under
  TCG for a regression and on the M700 for a number.
  **Built, 0.12.123** (`testing.md` 18.1040): `wgd` in C, two threads -
  the door answering at once, the data thread owning resolve, the port,
  `tun0` and the kit - `/Network/VPN` in `vpnproto.h`, the keyring's `vpn`
  door, `vpn.lua` and `vpn` at the prompt. `NET_OP_TUN` is now `wgd`'s
  alone, behind a door of the stack's own, and a tunnel carries its
  opener's endpoint as a life line. Not as drawn: the page is fetched by
  `http.get` rather than JetSki; keys reach the test in base64, a boot
  option's 128 bytes; and the suite makes a disk for the keyring. 9.4 MB
  a second through the tunnel under TCG against 9.2 without one; the
  M700's number is owed. Left for V6: the kill switch before `tun0` opens,
  and the life line tested.
- **V5. Network's VPN page, the Deskbar's key and `vpn`** - drawn in
  `docs/vpn.html` - and the `.conf` reader. **Test**: a provider's `.conf`
  imported, its key found in the keyring and not in `/Home/Settings/VPN`,
  switched on from the window, the Deskbar's key filled.

  **Built, 0.12.124** (`testing.md` 18.1041): `wgconf.lua`, the one
  reader and writer of a `.conf`, held on the Mac by 37 checks; `vpn.lua`
  keeps VPNs - `list`, `import`, `make`, `remove`, `on`; Network has a
  sidebar, Ethernet and VPN, the VPN page a switch per VPN, its details,
  *What goes through it* and the status; *Add from file* and *New*; the
  key in the Deskbar, the dock and Pewter's menu bar, filled, hollow or
  struck through, its menu each VPN and the page; and `vpn` at the prompt
  - `list`, `status`, `on`, `off`, `import`, `new`, `remove`. `x86-vpnwin`
  is a person at the window, by each control's name: a provider's file
  added, switched on, `wgd` up, the page and the Deskbar's key saying so,
  and the disk read after - the copy kept names the server and holds no
  key, and the keyring's file is not the key in the clear. Where it is not
  what was drawn: the files are in `/Home/Preferences/VPN` - there is no
  `/Home/Settings` - and named through the settings kit; *New* says the
  public key after Add, which `wgd` makes; a `.conf` from Tracker reaches
  Network by *Open with*, the Text Editor still opening it by default; and
  the key's menu is the VPNs and the page, its switch the menu's choice.
  The window manager declares `vpn` now, so what it starts can be handed
  the door. Owed to V6: `vpn` at the prompt's own suite beyond `check`.
- **V6. Back on after a restart, and after the network changes** -
  decision 4.

  **Built, 0.12.125** (`testing.md` 18.1042): **the hold**, the kill
  switch without a tunnel - `NET_OP_TUN_HOLD`, asked for by `wgd` on `UP`
  and let go of only on `DOWN`, so nothing leaves through the card at boot
  before `tun0` opens, while it opens, or after `wgd` has gone. **The life
  line works**: it was `VPN_EP`, which init made and which outlived `wgd`;
  it is an endpoint `wgd` makes now. **The VPN that was on is on again**:
  `vpn.on` remembers it in `/Home/Preferences/vpn-on`, `vpn.off` forgets
  it, and the shell runs `vpn boot` first at boot - or brings up one whose
  file says `OnAtStart`. **A network that changes** needs nothing: the wire
  cut and the machine back from another port, the page came through in
  9 ms with no handshake. `x86-vpn` ends `wgd` held and sees nothing on
  the wire after; `x86-vpnwin` starts the machine again and sees the VPN
  come back by itself, held first. **A dead `wgd` leaves the machine held
  until the next boot**, which is fail closed: restarting it is level 2's,
  *Servers and drivers restarted* on the roadmap. Owed: the rate on the
  M700 - a netboot, Diego's to start. `vpn` at the prompt's suite is
  0.12.126 (18.1043).

  **A dead `wgd` comes back, since 0.12.135** (`docs/restart.md`, step 4;
  `testing.md` 18.1052): init starts it again, and it asks the stack -
  which outlived it - for the VPN that was on (`NET_OP_TUN_WANTED`, its
  configuration and never its key, left there on `UP` and forgotten on
  `DOWN`), and brings it up. The hold is never let go meanwhile.

---

## Decisions, for Diego - a recommendation first in each

**Decided, 28 November 2026**: Diego, "Go head with your
recommendations". So: `wgd` and a kit, folded into the stack only if V4
says so (1); a VPN page in Network and a key in the Deskbar (2); traffic
blocked while a full tunnel is down (3); on again after a restart if it
was on (4); `wireguard-go` as the test's peer (5); WireGuard only (6); per
application not now (7); a provider's server list not in V1-V6, and one
provider first when it comes (8).

1. **WireGuard as a process (`wgd`) and a kit, or inside the stack.**
   *Recommended*: a process, with the protocol in a kit - the keys and the
   parser out of the stack, measured in V4, and folded in if the number
   says so. Or: in `net.c` from the start, the faster shape.
2. **Where the window is.** *Recommended*: a *VPN* page in **Network**,
   beside the card's, and the Deskbar's key - a VPN is a way this machine
   is on the network. Or: an application of its own, *VPN*.
3. **Block traffic when the VPN is down.** *Recommended*: **on** for a full
   tunnel, which is what a person who switched a VPN on expects - a
   leak they cannot see is worse than a page that does not load and says
   why. Or: off, as most clients ship it.
4. **On again after a restart.** *Recommended*: yes, if it was on when the
   machine went down - with the kill switch, the machine never touches the
   network outside it. Or: always off at boot.
5. **The test's peer.** *Recommended*: **`wireguard-go`**, the reference
   implementation, in user space on this Mac - nothing to install system-
   wide, no `sudo`, and a peer we did not write cannot agree with our
   mistakes. Or: a WireGuard peer of the test's own in Python, which needs
   nothing fetched.
6. **Only WireGuard.** *Recommended*: yes - OpenVPN rides on TLS with a
   surface of options larger than this whole design, and IPsec/IKEv2 is a
   family of standards; a provider that offers only those is rare now. Or:
   OpenVPN later, as its own design.
7. **Per application, later.** Kosmos could give one program a `/Network`
   that is the tunnel and another one that is not - capabilities, not a
   routing rule, and something no other desktop can do as cleanly.
   *Recommended*: **not now**; the whole machine first, and this as its own
   design once V6 is lived with. Or: design it now, beside the rest.
8. **Where the servers come from.** A VPN client needs a server at the
   other end (Diego: "we need to find vpn servers to Connect to as well
   right?"). Three ways, and V1-V6 serve all of them, since each speaks
   WireGuard: **a provider** - Mullvad, Proton (which has a free tier),
   IVPN - whose website hands out a `.conf` per location, which *Add from
   file* reads; **a server of your own** - a small cloud machine, a home
   router or a Raspberry Pi - which *New* is for; and, for development,
   **a peer on this Mac** (decision 5), so nothing waits for an outside
   server until V5 is used on a real machine. The account and any payment
   are Diego's. *Recommended*: **a provider's server list built into
   Network** - pick a country rather than download files, the key pair
   made here and its public half registered through the provider's API -
   **not in V1-V6**, and when it comes, as a step of its own for **one
   provider first, Mullvad**, whose API takes an account number and needs
   no email. Or: design it now, beside the rest.
