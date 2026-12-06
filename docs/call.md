<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Call: video calls on WebRTC's standards, Kosmos to Kosmos first

Diego, 6 December 2026: "Design a video conference app like zoom that
works with standards protocols so it can connect to other apps for video
conferences. First it should be kosmos to kosmos first."

This document has the feature set, the architecture, the standards and the
libraries, the busiest path with its latency budget, security and privacy,
the decisions for Diego and the steps. `call.html` is the window in six
states, and `call-architecture.png` is what it stands on, drawn from
`call-architecture.html`. It was written on 6 December 2026, before any of
it is built, for Diego to agree.

**The one choice that shapes the rest** is that a Kosmos-to-Kosmos call is
already a WebRTC call. The media is ICE, DTLS-SRTP, RTP, Opus and H.264,
described by SDP, from the first step. What is Kosmos's own is the
signalling: how one machine finds another and hands it an SDP offer. So
phase 2 (a browser joining by a link, a Jitsi room, a SIP phone) is a new
signalling adapter over a media stack that already works, and none of the
media is written twice.

---

## In short

- **The name is Video Call** (decision 1, chosen by Diego on 6 December
  2026: "call app should be \"Video Call\" app"). The design below says
  *Call* for short; the application's name in the menu, the Deskbar and its
  title bar is **Video Call**.
- **A new kit, the RTC Kit** (`user/kits/rtc/`, `/Kosmos/Kits/rtc`), in C:
  ICE, DTLS-SRTP, RTP and RTCP, the jitter buffers, congestion control and
  SDP. Call is its first user; Remote Screen's sound, Xavier's voice
  from another machine, a JetSki WebRTC backend and a future SFU are the
  next ones. It does no codec work itself.
- **Codecs come from the kits that already have them.** H.264 is encoded by
  `minih264e`, which the Record Kit already carries, behind a new
  frame-at-a-time door; it is decoded by the Media Kit's FFmpeg in
  `media.elf`. Opus is new: **libopus**, which FFmpeg is then built to use,
  so there is one Opus in the tree.
- **Four libraries are ported**, each small and in C: **libjuice** (ICE,
  STUN, TURN; MPL 2.0), **mbedTLS** (DTLS 1.2 with the SRTP extension;
  Apache 2.0), **libsrtp** (SRTP; BSD), **libopus** (BSD). Google's
  libwebrtc is not ported (section 5).
- **A small server, `calld`**, in C, keeps this machine reachable: it is
  announced on the local network by mDNS, holds the signalling connections,
  and rings with a notification when Call is not open.
- **Kosmos to Kosmos on the LAN needs no server at all.** Over the internet
  a relay and a STUN/TURN server run on the rented machine Chat's network
  is planned for (`irc.md`, decision 3).
- **Glass to glass under 150 ms on a LAN**, about 90 ms estimated; mouth to
  ear under 100 ms, about 85 ms estimated (section 6).
- **End to end encrypted**, which WebRTC gives for a direct call, with each
  person's key in the keyring so a relay cannot put itself in the middle
  unnoticed (section 7).
- **It needs the microphone first**: the media graph's G4 (`mediagraph.md`),
  agreed and waiting on the `needs microphone` grant in init. Every step
  before the window can run on a test tone, so C1 to C4 do not wait for it.

---

## 1. What other call applications do

| | Zoom | Google Meet | FaceTime | Jitsi Meet | Element Call |
|---|---|---|---|---|---|
| Media | its own over UDP, WebRTC in the browser client | WebRTC | its own | WebRTC | WebRTC |
| Signalling | its own | its own | its own | XMPP (Jingle) over WebSocket | Matrix, with LiveKit |
| Group media | its own servers | SFU | relays, SFU | Jitsi Videobridge (SFU) | LiveKit (SFU) |
| Join from a browser | yes, limited | yes, the only way | by link since iOS 15 | yes | yes |
| Room by link or code | yes | yes, `abc-defg-hij` | link | yes, any name | yes |
| Open to other clients | SIP and H.323 through a paid connector | SIP dial-in through partners | no | open source, any client | open, any Matrix client |
| End to end | optional | 1:1 only | yes | optional (insertable streams) | yes |

What this says for Kosmos:

- **"Connect to other apps" in practice means WebRTC.** The large services
  keep their signalling to themselves. The realistic doors are a browser
  joining a Kosmos call by link, Jitsi rooms, Matrix calls, and SIP (with
  Zoom reached through its SIP connector, which a Zoom account pays for).
- **The room code is what people expect**: Meet's `abc-defg-hij`, said
  aloud or pasted, and a link that opens in any browser.
- **Pre-call checks and device choice are where people get stuck**, so
  every one of them has a pre-call screen with the camera on and a level
  meter. Call does too.

---

## 2. What a person can do (the feature set)

### Starting and joining

1. **Call a person** from the start screen's list: people on this network
   (machines running `calld`, found by mDNS), recent calls, and contacts.
2. **Start a room** and get a code, `kos-mtrq-pva`, and a link,
   `https://call.<domain>/kos-mtrq-pva`, to paste into Chat or Mail.
3. **Join a room** by typing or pasting its code or link.
4. **Check before joining**: the camera's picture, a level meter for the
   microphone, a test sound for the speaker, the three device choices, and
   whether to join muted or with the camera off.
5. **Be called**: a banner with the caller's name and picture and
   *Accept*, *Accept without video* and *Decline*, and a ringtone, whether
   Call is open or not. *Decline* can send one of three short replies
   ("Can't talk now", ...).

### In the call

6. **Mute and unmute** (M, or Space held to talk while muted), and see who
   is muted.
7. **Turn the camera off and on** (V). The tile shows the person's picture
   or initials instead.
8. **Gallery and speaker views.** Gallery tiles everyone equally; speaker
   gives the person talking the room and the rest a strip. The speaking
   tile has a ring. Changed with the view tool or G.
9. **Share the screen** (Super Shift S in the call): the whole screen
   first, one window later. The others see it as the large tile, with the
   sharer's camera small beside it.
10. **Chat in the call**: a side panel of messages, links that open, kept
    only while the call lasts unless the person saves it.
11. **Picture in picture**: when the call window is hidden or another
    window is in front, a small floating tile of the speaker with mute and
    end on it, which stays on top.
12. **Choose devices during the call**: camera, microphone and speaker in
    the settings sheet, the change heard and seen at once.
13. **See how it is going**: a signal mark on each tile, and *Call
    details* in ⋮ with the codec, resolution, frame rate, rate, round trip,
    loss and whether the path is direct or relayed.
14. **Invite more people** while in a call (up to four in a mesh,
    decision 6), by the room's code or from the list.
15. **Leave**, or for the one who started a room, *End for everyone*.

### Around the call

16. **Recent calls** on the start screen: who, when, how long, missed calls
    marked; *Call back*.
17. **Contacts**: people saved with a name, a picture and how to reach
    them (decision 8).
18. **Do Not Disturb** holds incoming calls to a missed-call notification,
    as it holds other banners.
19. **The marks**: while a call has the camera or the microphone, the
    Deskbar shows the camera mark and the microphone mark (`mediagraph.md`
    G4), with Call's name on hover.

### Later, and said so in the window's ⋮ where it matters

- Background blur and replacement (a segmentation model; the LLM Kit's
  matrix code and a small model, measured first).
- Recording a call to MP4 (the Record Kit, with everyone's consent shown).
- One window shared instead of the whole screen.
- Large groups through an SFU (decision 6).
- Live captions (Xavier's speech recognition, when it exists).
- Raise hand, reactions.

---

## 3. What already exists, read from the tree

| Need | What is there | State |
|---|---|---|
| A camera | `/Devices/camera` (`cameraproto.h`): UVC cameras in YUY2 or MJPEG through the xHCI driver, a triple-buffered region the driver writes, one stream at a time; `opt/kosmos/camera=pattern` draws eight bars and a moving square at 30 frames a second for QEMU | built |
| H.264 encoding | the Record Kit (`user/kits/record/`): lieff's `minih264e`, CC0, SSE2 and NEON, one thread; `recorder_yuy2` converts YUY2 to I420; it writes MP4 through `minimp4` | built, behind an MP4-only door |
| H.264, VP8, Opus decoding | the Media Kit in `media.elf`: FFmpeg built whole (`tools/w5_build.py`: decoders `h264, vp8, vp9, libdav1d, opus, aac`, ...); no encoders; decoders open only from a demuxed stream (`media_decoder_open`) | built |
| Sound out | the audio server: shared SPSC rings (`audioring.h`), the AUDIO band for a process granted `needs audio`, the clock page (G1), the graph of effects (G3), the DSP Kit (G2) | built |
| Sound in | inputs, the loopback, `needs microphone`, the Deskbar's microphone mark (`mediagraph.md` G4) | **agreed, not built**: waits on a grant in init |
| UDP | the Network Kit and `net.c`: `NET_OP_UDP_BIND`, whole datagrams in two rings of `tcpring.h`, multicast groups joined | built |
| UDP through POSIX | `runtime/posix/socket.c` refuses `SOCK_DGRAM` | not there |
| TLS | the TLS Kit on BearSSL (`tls_core.h`), non-blocking | built; BearSSL has no DTLS |
| OpenSSL | in W5 for curl and WebKit, built `no-dtls` | built, no DTLS |
| Crypto | the Crypto Kit: SHA-256, HMAC, ChaCha20-Poly1305, X25519, Ed25519, AES (BearSSL's CTR and CBC), CCM, CMAC, a DRBG seeded from `SYS_ENTROPY` | built |
| Finding machines | `mdnsd` (`mdnsproto.h`): BROWSE, INSTANCE, RESOLVE, PUBLISH | built |
| Banners | `notify` (`notifyproto.h`): a title, a body, a path a press opens; `NOTIFY_ALERT` stays | built; no buttons on a banner |
| Secrets | the keyring, a door per kind of caller (`keyring.md`) | built |
| The screen as pictures | the window manager's `watch` and `watched`, one watcher (`vncd`) | built; a list of watchers is the Screen Recorder's change, designed |
| A WebSocket client | nothing; `irc.md` noted one would be needed (its W1) | not there |
| WebRTC in JetSki | not enabled (`media.md`: "no WebRTC (calls are another step)") | not there |
| A rented machine | Chat's network on Ergo, decided (`irc.md` decision 3), C5 is Diego's to rent | not rented |
| Contacts | `addresses.lua` gathers Mail's correspondents; `peopleproto.h` is this machine's users | no address book |

---

## 4. What it is made of

The premise (`CLAUDE.md`, *Kits, servers and drivers supply*): Call is
the thinnest layer, the window and the decisions. Every piece of a call
that is not about this one application is a kit, a server or a driver, and
the question *does another application want this?* is answered for each.

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The window, the start screen, the pre-call check, the call's views, the controls, the chat panel | **Call**, Lua, in `media.elf` (`-- kosmos: image media`) | **new app** |
| ICE, STUN, TURN client | **the RTC Kit**: libjuice, with a `conn_kosmos.c` over `NET_OP_UDP_BIND`'s rings | **new kit**, ported library |
| DTLS 1.2 handshake, the `use_srtp` extension, certificates | **the RTC Kit**: mbedTLS, through its I/O and timer callbacks | **new**, ported library |
| SRTP and SRTCP | **the RTC Kit**: libsrtp 2, its crypto on mbedTLS (AES-NI and the ARMv8 crypto instructions) | **new**, ported library |
| RTP and RTCP: packetizing H.264 (RFC 6184) and Opus (RFC 7587), sender and receiver reports, NACK, PLI, RTX, transport-wide sequence numbers | **the RTC Kit**, Kosmos's own C | **new** |
| Jitter buffers: audio (adaptive, with Opus's loss concealment) and video (frames put together, waited for, given up on) | **the RTC Kit**, Kosmos's own C | **new** |
| Congestion control: loss-based first, delay-based (Google's GCC on transport-wide feedback) for phase 2 | **the RTC Kit** | **new** |
| SDP: offers and answers (JSEP), BUNDLE, rtcp-mux, codecs, fingerprints, candidates | **the RTC Kit**, C, held to SDPs recorded from Chrome, Firefox, Safari and Jitsi | **new** |
| H.264 encoding | **the Record Kit** grows `h264enc.h`: a frame in, NAL units out through a callback, frame types (key, long-term), a target size per frame and per NAL unit. `recorder_*` and the Screen Recorder stand on the same door | **grows** |
| YUY2 and BGRA into I420 | the Record Kit's conversions, already SIMD | no |
| H.264 decoding, a picture into a surface | **the Media Kit** grows `media_decoder_open_codec`: a decoder for a codec and its parameter sets, with no container | **grows** |
| Opus encoding and decoding, with in-band FEC, DTX and loss concealment | **the Media Kit** grows libopus; FFmpeg is configured `--enable-libopus` so its Opus decoder is the same library | **grows**, ported library |
| The camera | `/Devices/camera`; the pattern grows a **stamp** mode for the latency test | **grows** (test only) |
| The microphone | the audio server's inputs, `needs microphone` | **G4**, agreed |
| Echo cancellation, noise suppression, gain | **a voice node in the audio graph**, on the microphone's path, in the AUDIO band, from the DSP Kit (decision 5) | **new node**, ported library |
| The speaker | an audio stream through the audio server's ring | no |
| Lip sync | the clock page (G1): both streams presented against media time | no |
| Reachability, signalling, ringing | **`calld`**, a C server: mDNS, TLS connections on the LAN, a WebSocket to the relay, a declared shape (`callproto.h`) to Call | **new server** |
| Being found on the LAN | `mdnsd`: PUBLISH `_kosmos-call._tcp` | no |
| Signalling's TLS | the TLS Kit (BearSSL) with a certificate the machine makes for itself, pinned per contact | no |
| A WebSocket client | **the Network Kit grows** one (RFC 6455), which Chat's hosted network and a Cloudflare variant could use too | **grows** |
| Each person's call identity, an Ed25519 key | **the keyring**: a kind `call` and a door for `calld` | **grows** |
| Contacts | **`contacts.lua`**, a shared library, Mail and Chat its next users (decision 8) | **new library** |
| The incoming call banner with buttons | **`notify` grows actions**: up to three labelled buttons that answer the poster | **grows** |
| The camera mark | the Deskbar's indicators, as the microphone mark | **grows** |
| Screen sharing | the window manager's watchers as a list (`screenrecord.md`'s change), the BGRA conversion | shared with the Screen Recorder |
| Chat in the call | sealed by ChaCha20-Poly1305 (the Crypto Kit) with a key from the DTLS exporter, carried by the signalling | no new code past the call's |
| The relay, STUN and TURN on the internet | the rented machine: a small relay of our own, and coturn | **new**, outside Kosmos |
| A browser joining by a link (phase 2) | a page on the relay using the browser's own WebRTC | **new**, outside Kosmos |

**Nothing here is a second copy.** H.264 is encoded by the encoder the
camera already records with and decoded by the one FFmpeg; the AES in SRTP
is mbedTLS's, and the Crypto Kit's ChaCha seals the chat; Opus becomes one
library for files and calls.

### Why `calld` is a server and the RTC Kit is a kit

*A kit is code you run; a server is someone you ask* (`glossary.md`). The
media is code Call runs in its own process: its packets, keys and pictures
never leave it. Being reachable is somebody you ask: it has to be there
when Call is closed, it is one per machine, and it holds connections that
outlive a window. So `calld` is small and long-lived, owns no media, and
knows nothing about codecs. It hands Call the remote side's SDP and
candidates, and sends Call's back.

### The doors

- **`/Kosmos/Kits/rtc`**, the RTC Kit's Lua door, inside `media.elf`:

  ```lua
  local rtc = use("/Kosmos/Kits/rtc")
  local pc = rtc.peer{ ice = { "stun:call.example.org:3478" },
                       identity = key, audio = true, video = true }
  pc:offer()                  -- SDP text, for calld
  pc:answer(sdp)              -- or take one
  pc:candidate(line)          -- trickled in
  pc:send_camera(cam)         -- frames from the camera's region, in C
  pc:send_screen(watch)       -- frames from the window manager's copy
  pc:send_microphone(input)   -- periods from an input ring, in C
  pc:receive(function(track) ... end)
  track:draw(surface, x, y, w, h)  -- the newest picture, scaled, in C
  pc:stats()                  -- a table: rate, loss, round trip, path
  pc:close()
  ```

  No packet, sample or pixel becomes a Lua string. Lua says what is sent
  and where it is drawn; C threads move the bytes.

- **`rtc.h`**, the same in C, for a C caller: a future JetSki backend, an
  SFU, a program with no window.

- **`/Running/calld`**, `callproto.h`: LISTEN (Call is open and takes
  calls itself), CALL (a person or a room), ACCEPT, DECLINE, HANGUP,
  SIGNAL (an SDP or a candidate, in a page-sized region lent with the
  message: an SDP is often over `MSG_BYTES`), NEXT (what happened since
  the last NEXT: ringing, accepted, a signal arrived, ended), and PEOPLE
  (who is on the network). Fixed fields, as every server speaks.

### Where the code lives, and which process

| Process | What runs there | Band |
|---|---|---|
| **Call**, in `media.elf` | the window (Lua), and the RTC Kit's threads: network, audio, encode, decode | the window: DISPLAY, as every window today; the audio thread: AUDIO; the encode and decode threads ask for NORMAL (below) |
| **`calld`**, in the system image | signalling, mDNS, the relay's WebSocket, ringing | NORMAL |
| **the audio server** | the microphone's input, the voice node, Call's playback stream | AUDIO |
| **the xHCI driver** | the camera's frames into Call's region | as now |
| **`net.c`** | datagrams in and out of the RTC Kit's rings | as now |

**The encoder must not sit in the compositor's band.** Every program with
a window is promoted to DISPLAY today (`process_grant_screen`, the known
wrong recorded in `init.lua`), and a 30-frame encoder there competes with
the compositor drawing the call. The Screen Recorder answers this with a
second, windowless process. Call is better served by **its encode and
decode threads lowering themselves to NORMAL**, since the pictures stay in
one address space. Whether a thread can lower its own band today was not
checked; if it cannot, the call is a small Nebula change (a thread may
always ask for less), recorded as C4's first piece.

### What is C and what is Lua

- **C**: everything in the RTC Kit, the codecs, the conversions, `calld`,
  the voice node. Media is a loop over bytes on a deadline, and every
  cipher is C (`CLAUDE.md`, *Encryption is C*).
- **Lua**: Call's window, its views and layout, the start screen, recent
  calls, contacts, the settings sheet, what to do on a NEXT. Structure and
  decisions, and nothing per frame but `track:draw`.
- **Vectors** where a loop is over pixels or samples: the conversions are
  the Record Kit's already; the jitter buffer's time-stretch and the voice
  node are written for the vector unit and held to their scalar twins by
  host tests, as `test_dsp.c` does.

### What travels in a region and what in a message

| Data | Rate | Path |
|---|---|---|
| Camera frames | 30 a second | the driver's triple-buffered region, read by the encode thread |
| Microphone periods | every 5 ms or so | the audio server's input ring (G4), read by the audio thread |
| Speaker periods | every 5 ms or so | Call's playback ring (`audioring.h`) |
| Datagrams | hundreds a second | `NET_OP_UDP_BIND`'s two rings, whole datagrams |
| Decoded pictures | 30 a second per person | surfaces in Call's process, composed by the window manager as any surface |
| The screen, when shared | up to 15 a second | the window manager's watcher region |
| Encoded packets between Call's threads | hundreds a second | SPSC rings inside the process, one per direction |
| An SDP, a candidate | once, a few times | a message, the SDP in a lent page |
| Ringing, accepted, ended | once | a message from `calld` |
| A chat line | when typed | a message, sealed |

---

## 5. The standards, and the libraries

### The stack

| Layer | Standard | Notes |
|---|---|---|
| Session description | SDP, RFC 8866; offer/answer, RFC 3264; JSEP, RFC 9429 (was 8829) | the one interface every signalling adapter carries |
| Connectivity | ICE, RFC 8445; Trickle ICE, RFC 8838; ICE in SDP, RFC 8839 | host, server-reflexive and relayed candidates; full agent, controlling or controlled |
| NAT discovery | STUN, RFC 8489 | binding requests, `MESSAGE-INTEGRITY`, `FINGERPRINT` |
| Relay | TURN, RFC 8656 | over UDP first; TCP and TLS to the relay for strict networks later |
| Privacy of local addresses | mDNS ICE candidates (IETF draft) | browsers hide host addresses this way; Kosmos must resolve `.local` candidates, which `mdnsd` already can |
| One port for everything | BUNDLE, RFC 9143; rtcp-mux, RFC 5761 | one ICE pair, one DTLS session per peer |
| Keys | DTLS 1.2, RFC 6347; DTLS-SRTP, RFC 5763 and 5764 | fingerprints in SDP; the SRTP keys exported from the handshake |
| Media security | SRTP, RFC 3711; AES-GCM for SRTP, RFC 7714 | `AES_CM_128_HMAC_SHA1_80` is what everyone offers; GCM preferred when both have it |
| Media | RTP and RTCP, RFC 3550; AVPF, RFC 4585 (NACK, PLI); RTX, RFC 4588; header extensions, RFC 8285 | |
| Audio | Opus, RFC 6716; its RTP payload, RFC 7587; WebRTC's audio, RFC 7874 | 48 kHz, 20 ms frames, in-band FEC, DTX |
| Video | H.264 payload, RFC 6184; VP8 payload, RFC 7741; WebRTC's video, RFC 7742 | RFC 7742 makes VP8 and H.264 Constrained Baseline mandatory for browsers |
| Congestion | transport-wide congestion control (IETF draft, Holmer); Google Congestion Control (IETF draft) | what Chrome's senders and receivers use |
| Data | data channels, RFC 8831; DCEP, RFC 8832; SCTP over DTLS, RFC 8261 | phase 2 (decision 9) |
| Security model | RFC 8826 and RFC 8827 | |
| End to end through an SFU | SFrame, RFC 9605; keys by MLS, RFC 9420 | for SFU groups, later |
| Broadcast in and out | WHIP, RFC 9725; WHEP (draft) | a later use: Kosmos streaming to a server |
| Telephones | SIP, RFC 3261; SDES, RFC 4568 | phase 2c |

### Which libraries

**Recommended: four small C libraries, with Kosmos's own C around them**
(decision 2).

| Library | What | Licence | Why |
|---|---|---|---|
| **libjuice** | ICE, STUN, TURN client | MPL 2.0 | C, no dependencies; its sockets are behind `udp.c` and its loops behind `conn_poll.c`, `conn_mux.c` and `conn_thread.c`, so a `conn_kosmos.c` on the Network Kit's datagram rings is a new file beside theirs; it has a TURN server too, which the tests can run on the Mac |
| **mbedTLS** (3.6, the long-term branch) | DTLS 1.2, `use_srtp`, ECDSA P-256 certificates | Apache 2.0 | made for embedded systems: no threads, no sockets, the caller's I/O and timer callbacks, which suit a kit where nothing blocks. BearSSL, which Kosmos's TLS uses, has no DTLS; Kosmos's OpenSSL is built without it, and turning it on brings a thread notifier this port avoided (`w5.md`) |
| **libsrtp 2** | SRTP and SRTCP: keys, replay windows, the rollover counter | BSD | the reference everyone uses; replay and rollover are where a hand-written SRTP goes wrong quietly. Its crypto on mbedTLS, so AES is one library's |
| **libopus** | Opus | BSD | the reference codec: its encoder, its in-band FEC, DTX and loss concealment, all of which a call needs; NEON and SSE |

Around them, Kosmos's own C: the RTP and RTCP code, the packetizers, the
jitter buffers, congestion control, SDP, and the threads. That is the part
that decides latency, and it is the part libdatachannel would have given us
with its own threads and sockets.

**Considered:**

- **libdatachannel** (C++, MPL 2.0): WebRTC without a browser, on the same
  libjuice and libsrtp, with mbedTLS as one of its TLS backends, and
  WebSockets. It is the shortest path to a first call. It brings its own
  threads and its own sockets through POSIX, which has no UDP here; usrsctp
  for data channels, which is large; and it packetizes but leaves jitter
  buffers and congestion control to the application. We would end up
  writing the parts that matter for latency anyway, around a C++ layer that
  owns the threads. *The option to take if a first call matters more than
  the shape* (decision 2b).
- **Google's libwebrtc** (C++, BSD): the complete stack, with AEC3, NetEQ,
  GCC and simulcast, and what Chrome is. Several million lines, its own
  build system, its own threads, sockets and task queues; porting it is a
  project the size of WebKit's, and it would be the second WebKit-sized C++
  port to keep alive. Not recommended, though its audio processing module
  is taken on its own (decision 5).
- **Pion** (Go): Kosmos has no Go runtime (`irc.md`).
- **Writing ICE, DTLS and SRTP ourselves**: the Crypto Kit could carry
  SRTP, and STUN is small, but DTLS's retransmission and full ICE's
  checklists are long state machines with many interop traps. Ported code
  that browsers already talk to is the safer start; a piece can be replaced
  by our own later, held to the same tests.

**Video codec: H.264 first** (decision 3). Both halves are in the tree:
`minih264e` encodes Constrained Baseline, which every browser and Jitsi
decode, and it has what a call wants: a target size per frame, slices
capped to a packet (`desired_nalu_bytes`), key and long-term reference
frames (so a lost frame can be repaired from a long-term reference without
a full key frame), and temporal denoising. FFmpeg decodes it. VP8 (libvpx)
is phase 2, for peers that offer nothing else; AV1 later.

**Echo cancellation: WebRTC's AEC3** (decision 5), from the standalone
`webrtc-audio-processing` library (BSD, C++, which PulseAudio and PipeWire
use), with its noise suppression and gain control. speexdsp's echo
canceller (C, BSD) is the smaller alternative; it is clearly worse on
laptop speakers. RNNoise (BSD) is a possible later noise suppressor.

---

## 6. The busiest path, and the latency budget

### A frame, glass to glass

The camera's picture on machine A to the screen of machine B, at 640 by 480
and 30 frames a second, on a LAN. *Estimated*; measured from C4 on.

| Stage | Who | Time |
|---|---|---|
| Exposure and readout, to the frame being whole in the region | the camera, xHCI | 20-35 ms (a USB camera at 30 fps; the frame interval is the floor) |
| YUY2 into I420 | Record Kit, SIMD | 0.5 ms |
| Encode | `minih264e`, one thread | 4-8 ms on the M700 (*to measure*: the Screen Recorder's R1 measures it at a larger size) |
| Packetize, SRTP, into the ring | RTC Kit | 0.2 ms for about 4 KB |
| `net.c`, the card, the switch, the card, `net.c` | the network | 1-2 ms |
| Video jitter buffer | RTC Kit | 5-20 ms on a LAN, adaptive |
| Decode | FFmpeg's H.264, one thread | 2-4 ms |
| I420 into the surface, scaled to the tile | Media Kit / `gfx`, SIMD | 1 ms |
| Composed, at the next frame | window manager | 0-16.7 ms, 8 on average |
| Scanned out | the display | 0-16.7 ms, 8 on average |
| **Total** | | **about 50-115 ms, near 90 typical** |

**Target: under 150 ms on a LAN, under 250 ms over the internet.** The ITU's
G.114 puts the comfortable one-way limit for conversation near 150 ms.

### Mouth to ear

| Stage | Who | Time |
|---|---|---|
| A period from the microphone into the input ring | HD Audio or USB, the audio server | 5-11 ms |
| Voice node (AEC3 works in 10 ms blocks) | audio server, AUDIO band | 10 ms of buffering, under 1 ms of work |
| Opus frame and its look-ahead | the audio thread, libopus | 20 ms + 6.5 ms (10 ms frames are a decision for the LAN, 5c) |
| Packetize, SRTP | RTC Kit | 0.05 ms |
| Network | | 1-2 ms |
| Audio jitter buffer | RTC Kit | 20-40 ms, adaptive, about 20 on a LAN |
| Decode, or conceal a loss | libopus | 0.2 ms |
| Into Call's playback ring, mixed, out | audio server | 5-23 ms (what the device holds) |
| **Total** | | **about 70-110 ms, near 85 typical** |

**Target: under 100 ms on a LAN.** Lip sync: each RTP stream's timestamps
are mapped to the sender's wall clock by its RTCP sender reports, and B
presents a picture when the audio clock (G1's page) reaches its time, so
picture and sound stay within 20-40 ms of each other.

### Where the processor goes, per second, at 640 by 480

| Work | Estimate |
|---|---|
| Encode 30 frames | 120-240 ms of one core (*the cost*; measured in C4) |
| Decode 30 frames per person | 60-120 ms |
| Conversions | 30 ms |
| Opus encode, 50 frames | 10-25 ms |
| Opus decode per person | 5 ms |
| Voice node | 30-50 ms (AEC3 is known to be a few percent of a core) |
| SRTP and RTP, about 300 packets | 5 ms |

A mesh of four encodes **once** and sends the same packets to three peers,
each sealed under its own SRTP keys; it decodes three streams. So a
four-person mesh costs one encode and three decodes: about 0.5 of an M700
core.

### Threads

- **The network thread** (NORMAL): waits on the datagram ring and a
  deadline; runs ICE checks, DTLS, SRTP, RTCP, NACK and retransmission,
  congestion control; files packets into the jitter buffers. It never
  waits on anything else.
- **The audio thread** (AUDIO, granted by `needs audio`): every 20 ms takes
  a frame from the voice-processed input, encodes, queues it for the
  network thread; pulls from the audio jitter buffer, decodes or conceals,
  and writes the playback ring. Its budget is well under one period's
  worth of work, which the band requires.
- **The encode thread** (NORMAL): takes the newest camera slot (or the
  screen's copy), converts, encodes at the rate congestion control asks
  for, forces a key or long-term-reference frame when a PLI arrives.
- **A decode thread per person** (NORMAL): assembles frames, decodes, writes
  the newest picture into that person's surface and publishes it.
- **Call's Lua thread**: lays out tiles, answers presses, asks
  `pc:stats()` twice a second for the signal marks. It calls `track:draw`
  per frame, which is a blit in C.

---

## 7. Security and privacy

### What protects a call

- **Media is encrypted** by SRTP with keys from a DTLS handshake, always.
  There is no unencrypted mode in Kosmos-to-Kosmos calls.
- **The DTLS certificate's fingerprint is signed by the person's identity
  key.** Each person has an Ed25519 key in the keyring (kind `call`). The
  signalling carries the SDP and a signature over its fingerprints. A relay
  that replaced the fingerprints to sit in the middle cannot sign them.
- **Trust on first call, then pinned**, as `knownhosts.lua` does for SSH and
  Chat does for a home server: the first call from a person shows *New*;
  later calls check the key; a changed key is said plainly and the call
  waits for the person to accept it.
- **A safety code** in *Call details*: six words or digits from both
  people's keys and this call's fingerprints, which two people can read to
  each other to be certain nobody is in the middle.
- **Chat in the call** is sealed with ChaCha20-Poly1305 under a key from the
  DTLS session's exporter (RFC 5705), so it is end to end even when it
  travels through the relay.
- **Signalling is TLS** to the peer on the LAN (a certificate the machine
  makes, pinned) and to the relay on the internet (Let's Encrypt).
- **A room's code is a capability**: ten letters from a 26-letter alphabet
  are about 47 bits, enough that guessing one is not practical against a
  relay that limits attempts. A room can also be locked once everyone is
  in, and the one who started it admits newcomers from a waiting list
  (decision 7).

### Who learns what

| Who | Learns | Does not learn |
|---|---|---|
| The other people in the call | your picture and voice, your name, your public key; on a direct path, your IP address (decision 10) | anything else on your machine |
| The relay (the rented machine) | that your key is online, who calls whom and when, room codes, IP addresses, how long | what is said or shown; chat |
| The TURN server, when the path is relayed | IP addresses, how many bytes, when | contents: SRTP is sealed before TURN sees it |
| The LAN | that a Kosmos machine offers calls (mDNS), and encrypted packets | contents |
| Kosmos, the project | nothing: there is no telemetry | |

### On this machine

- `needs camera`, `needs microphone` and `needs audio` are granted to Call
  as to any program asking (`mediagraph.md` D6), and the Deskbar shows the
  camera and microphone marks while either is open.
- The camera is closed when the camera is turned off in the call, so the
  camera's own light goes out too, which a person can trust more than a
  mark on the screen.
- Muting stops the microphone's frames at the audio thread, before the
  encoder; with DTX, a muted person sends almost nothing.
- Recent calls are a file in `/Home/Settings/Call`; chat is kept only when
  saved.

---

## 8. Kosmos to Kosmos first, and how phase 2 follows

### On the LAN, with no server

1. `calld` publishes `_kosmos-call._tcp` with the person's name and the
   first eight bytes of their key in its TXT record.
2. Ana's start screen lists Ben's machine under *On this network*. She
   presses Call.
3. Ana's `calld` opens TLS to Ben's `calld`, sends INVITE with Ana's key
   and name; Ben's `calld` posts the banner and rings.
4. Ben accepts. Both `calld`s tell their Call windows. Ana's RTC Kit makes
   an offer; it travels to Ben signed; Ben's answers.
5. ICE pairs host candidates in a few milliseconds; DTLS completes; media
   flows directly between the two machines.

### Over the internet

The same, with two additions:

- `calld` keeps a WebSocket open to the relay at `call.<domain>`,
  authenticated by signing the relay's challenge with the person's key, so
  the relay can ring it. A contact's address is their key, shown as a name
  and a short fingerprint.
- STUN finds each machine's public address; when no direct pair works
  (symmetric NAT, a strict firewall), TURN relays the encrypted packets.

The relay is small and its own: WebSocket, a room table and a key table,
a few hundred lines, with **coturn** beside it for STUN and TURN. Both run
on the machine decision 3 of `irc.md` rents for Ergo (decision 4 here).

### Phase 2: the same media, new signalling

| Door | What is new | What is reused |
|---|---|---|
| **2a. A browser joins by link** | a web page on the relay that uses the browser's own WebRTC and speaks the relay's messages | everything in Kosmos; the browser's media is the same standards |
| **2b. Jitsi rooms** | an XMPP client over WebSocket (Prosody), Jingle turned to and from SDP, Colibri's bridge channel; VP8 likely needed (libvpx); simulcast later | ICE (JVB answers as ICE-lite), DTLS-SRTP, RTP, Opus, BUNDLE |
| **2c. SIP** | SIP over UDP and TLS, digest sign-in, SDES keys or DTLS-SRTP, G.711 for old phones | RTP, SRTP, Opus, H.264 |
| **2d. Matrix calls** | MatrixRTC with a LiveKit SFU: LiveKit's own signalling over WebSocket | everything else |
| **2e. Zoom, Teams, Meet** | through SIP (2c) to the service's paid SIP connector | 2c |

**2a is the one to do first** (decision 11): it makes every phone and
computer with a browser able to join a Kosmos call, and it is the
cheapest, because the browser brings its own client. It also gives the
best interop test there is: Chrome on this Mac, with
`--use-fake-device-for-media-stream`, calling a Kosmos guest in QEMU.

---

## 9. Decisions - agreed

**Agreed 6 December 2026** (Diego: "call app should be \"Video Call\" app", "all recomendations are yes"): decision 1 is **Video Call**, and decisions 2 to 12 as recommended.

Each has a recommendation, marked, which is the first option.

1. **The name.** (recommended) **Call**, *Kosmos Call* in prose: the word
   people say, beside Chat. *Or Meet*, Google's word for the same thing.
   *Or Video Call*, which leaves out calls without video.
2. **The stack.** (recommended) **(a) Four C libraries** (libjuice,
   mbedTLS, libsrtp, libopus) with Kosmos's own RTP, jitter buffers,
   congestion control and SDP in the RTC Kit. *(b) libdatachannel*, C++,
   on the same libraries: a first call sooner, its threads and sockets to
   adapt, and the latency-critical parts still ours. *(c) libwebrtc*:
   everything, at the size of a second WebKit.
3. **The video codec first.** (recommended) **H.264 Constrained Baseline**,
   both halves already in the tree. *Or VP8* (libvpx, a new encoder and
   FFmpeg's decoder), which Jitsi prefers. VP8 comes in phase 2 either
   way.
4. **Where signalling lives.**
   (a) (recommended) **`calld` and the LAN first**; the relay and coturn on
   the rented machine for the internet, sharing it with Ergo. *(b) LAN
   only* until phase 2. *(c) A hosted relay* (Cloudflare Worker with
   Durable Objects) for signalling, with a TURN service bought: no machine
   to keep, a monthly bill and someone else's server in the path.
5. **Echo cancellation.** (recommended) (a) **A voice node in the audio
   server**, from WebRTC's AEC3 (`webrtc-audio-processing`), on the
   microphone's path: the server holds both the microphone and what the
   speakers play on one clock, which is what an echo canceller needs, and
   Xavier, Recorder and a future dictation get the same voice. *(b) The
   same in Call's own process*, fed the loopback (G4): simpler to start,
   one user only. *(c) speexdsp* in place of AEC3, in C and smaller, and
   worse on laptop speakers. And **5c, the Opus frame**: (recommended) 20
   ms everywhere; *or 10 ms on a LAN*, which saves 10 ms and costs about
   10% more rate.
6. **Groups.** (recommended) **A mesh of up to four** in phase 1: no server
   and end to end. *Then an SFU*: (i) **Kosmos's own** in the RTC Kit, a
   forwarder that decrypts nothing when SFrame is used, runnable on a
   Kosmos machine or built for Linux; (ii) **LiveKit** on the rented
   machine, which also opens Matrix calls (2d); (iii) **Jitsi
   Videobridge**, which comes with 2b.
7. **Rooms.** (recommended) A code of ten letters (`kos-mtrq-pva`),
   rooms open to anyone with the code, a lock once everyone is in. *Or a
   waiting room by default*, the one who started it admitting each person.
8. **Contacts.** (recommended) **A shared `contacts.lua`**: a card per
   person (name, picture, call key, mail addresses, Chat nickname) in
   `/Home/Contacts`, Call its first user, Mail and Chat next, a Contacts
   application later. *Or Call keeps its own list*, which is the second
   copy the premise forbids once Mail wants it.
9. **In-call chat and data channels.** (recommended) Chat sealed and
   carried by the signalling in phase 1; data channels (SCTP over DTLS) in
   phase 2 when a browser or Jitsi needs them. *Or data channels from the
   start*, porting usrsctp or writing a small SCTP.
10. **IP addresses.** (recommended) **Direct paths by default**, the lowest
    latency, which tells the other person your address; *Always relay* as a
    switch in Call's settings for a person who wants to hide it. *Or relay
    by default*, the address hidden and 10-50 ms added.
11. **The order in phase 2.** (recommended) **2a** (browsers by link),
    then 2b (Jitsi), 2c (SIP), 2d (Matrix). *Or Jitsi first*, if joining
    existing Jitsi rooms matters more than inviting people without Kosmos.
12. **Where it sits in the queue.** (recommended) After G4 (the
    microphone), which it needs, and after Release 1's agreed items
    (`release1.md`): C1 to C4 can run beside other work as a lane, since
    they touch only the new kit and its tests. *Or into Release 1*, which
    would make it a headline and push Wi-Fi's and Bluetooth's finish.

---

## 10. Steps

Each step ends in a check that runs in the gate, with a control that must
fail. Two-machine tests run two x86-64 QEMU guests joined by a `dgram`
netdev wire, each one's local port the other's remote, with static
addresses 10.88.0.1 and 10.88.0.2, in the shape `tools/run_udp.py` and
`tools/run_mdns.py` already use; a Python relay between them can drop,
delay or reorder datagrams on request. QEMU's numbers detect regressions
and prove things work; latencies are claimed only on the machines.

**Glass to glass, measured without synchronised clocks.** The camera's
pattern grows a **stamp** mode: the driver draws its counter, 64 bits as a
row of black and white blocks, into each frame's corner. Machine B runs
`call --echo`, which sends back every picture and sound it receives. A
reads its own stamp out of the picture it receives (`rtc_stamp_read`, a
test door) and subtracts it from its counter now: that is the round trip,
glass to glass twice less the composing and scanning out, logged as
`call: glass-to-glass round trip N ms`. Sound the same way: a test source
sends a 1 kHz burst each second, and A times the burst's return.

- **C1, the secure transport on the host.** The RTC Kit's first files,
  libsrtp and mbedTLS vendored as `w5_build.py` builds the others; two kit
  instances complete DTLS over an in-memory pipe, export SRTP keys, and
  exchange RTP; the H.264 and Opus packetizers held to RFC 6184's and
  7587's rules; SDP recorded from Chrome, Firefox, Safari and Jitsi parsed
  and written back. `tools/test_rtc.c`, natively and through Rosetta.
  *Controls*: a byte changed in a packet fails SRTP's check; a wrong
  fingerprint in the SDP refuses the handshake.
- **C2, ICE on Kosmos's datagrams.** libjuice with `conn_kosmos.c` over
  `NET_OP_UDP_BIND`; two guests pair host candidates; a STUN server on the
  Mac (libjuice's own, built for the host) gives a server-reflexive one.
  `x86-call-ice`. *Control*: the wire relay drops one direction and the
  check fails with "no pair".
- **C3, a call by tone.** `call`, a program with no window, on both guests:
  A sends a 1 kHz test tone through libopus; B plays it into the audio
  server, whose stream meter (G3's NODES) reads 1 kHz at the expected
  level; with `--echo`, the round trip is logged. libopus in the Media Kit,
  FFmpeg rebuilt with it, `test_mediasound` still matching. `x86-call-tone`.
  *Control*: B given the wrong SRTP key hears silence and counts
  authentication failures.
- **C4, video.** A thread may lower its band, if it cannot already; the
  Record Kit's `h264enc.h`; the Media Kit's `media_decoder_open_codec`; the
  pattern's stamp mode; the video jitter buffer, NACK, RTX and PLI. With
  the wire relay dropping 2% of datagrams, B's frames keep arriving at 25
  a second or more and the stamps rise. `x86-call-video`. *Control*:
  without PLI the picture stops at the first lost key-frame slice and the
  check fails. The M700 and the T14 measure encode time and glass to glass
  on a real camera.
- **C5, `calld` on the LAN.** `callproto.h`, mDNS publishing and
  browsing, TLS between `calld`s, INVITE, ringing, ACCEPT, the identity key
  in the keyring and its signature over the fingerprints, pinning; `notify`
  grows actions, and the banner has Accept and Decline. Two guests: A
  calls, B's banner appears, the harness presses Accept, and media flows.
  `x86-call-ring`. *Control*: A's `calld` replaces the fingerprint in the
  SDP and B refuses the call.
- **C6, the window.** Start screen, pre-call check, the call in gallery and
  speaker views, the controls bar, device choice, recent calls; built to
  `call.html` detail by detail, the screenshot beside the page before it is
  called done (`CLAUDE.md`). Needs G4 for the microphone. A display suite
  that runs two guests and takes each one's window. *Control*: the mute
  check asserts B's meter drops to silence; a Call that ignores mute fails.
- **C7, the voice node.** AEC3, noise suppression and gain as a graph node
  on the microphone's path, through G4's loopback: a far-end signal played
  and recorded back, the echo's level after the node measured. The check:
  at least 25 dB of echo removed after two seconds. *Control*: the node
  bypassed reads near 0 dB.
- **C8, the internet.** The Network Kit's WebSocket client; the relay
  (written for Linux, run on the Mac in the test); coturn or libjuice's
  TURN server on the Mac; a call forced through TURN by the wire relay
  dropping direct pairs. `x86-call-relay`. *Control*: the relay altering an
  SDP is refused by the signature.
- **C9, screen sharing.** The window manager's watchers as a list (shared
  with the Screen Recorder's first step), a second video track at up to 15
  frames a second at the screen's size, marked as content so the encoder
  favours sharpness. *Control*: a changed region of the screen must appear
  in B's received picture.
- **C10, groups.** A mesh of three guests, one encode and two sends;
  speaker view follows the loudest audio level (RTP's audio level header
  extension). `x86-call-mesh`.
- **C11, chat in the call, picture in picture, Do Not Disturb, missed
  calls.**
- **C12, browsers by link (2a).** The relay's page; Chrome headless on the
  Mac with a fake camera and microphone calls a Kosmos guest; TWCC and GCC
  so Chrome's sender adapts to the Kosmos receiver. `x86-call-browser`.
  *Control*: the page offering only VP9 is refused with the codec named.
- **C13 and after**: VP8, Jitsi (2b), SIP (2c), an SFU (decision 6),
  data channels, background blur, recording.

---

## What I could not check

- Whether a thread can lower its own scheduling band today (section 4).
- `minih264e`'s encode time at 640 by 480 on the M700's one core; the
  Screen Recorder's R1 measures it at screen size.
- How AEC3 behaves built for Kosmos (C++, through `runtime/cxx`) in the
  audio server, and its cost on the M700.
- Whether libjuice's TURN client handles everything coturn asks of it
  without changes; whether libjuice's TCP candidates are complete.
- mbedTLS 3.6's DTLS-SRTP against Chrome and Firefox today; both are
  known to work with libdatachannel's mbedTLS backend, which is evidence;
  only C1's test will say.
- Whether meet.jit.si still lets an unauthenticated client start a meeting;
  a self-hosted Jitsi is the target for 2b's tests.
- The rented machine's price, and whether coturn's bandwidth for relayed
  calls fits the smallest plan (a relayed 1:1 call is about 2 Mbit/s each
  way).
