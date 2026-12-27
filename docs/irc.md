<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Chat: an IRC client, a Kosmos server on the internet, and one at home

Diego, 2 December 2026: "what if we do a IRC server and IRC client app for
kosmos and we chat with other users over a very known protocol like IRC?",
and the same day, about where the server lives: the main Kosmos server is
to be on the internet, "in cloudflare or some other web service so our
kosmos clients can connect to it as well".

Written on 2 December 2026 and **agreed the same day**: Diego, "irc chat
design is perfect!", which takes all nine decisions as recommended.
**C1 and C2 are built, and C3's window is written, by a lane on 2
December 2026** (*Steps*). None of it is in the image or the gate yet: the
main session folds it in.
The window is drawn in `docs/irc.html`; the diagram is
`docs/irc-architecture.png`, drawn from `docs/irc-architecture.html`.

**In short.** Three pieces:

1. **Chat**, an application: IRC on any network - the Kosmos network first,
   Libera.Chat, OFTC, a Kosmos machine at home - over TLS, several at once,
   with channels, private messages, mentions in the Deskbar's banners,
   history kept per channel, and sign-in by SASL with the password in the
   keyring.
2. **The Kosmos network**, a server on the internet that every Chat
   connects to by default. The recommendation is an ordinary, proven ircd
   (Ergo) on a small rented Linux machine, on port 6697 with TLS. Cloudflare
   was looked at properly and does not fit well; why is under *Where the
   Kosmos network runs*.
3. **A server on a Kosmos machine**, for a home or an office: started from
   the Servers window as its own page, found on the local network by mDNS,
   and reached over the VPN from outside. It is the smaller and later
   piece, in Release 1 since 27 December 2026.

Under all three sits **one IRC Kit, in C**: a line read into its parts and
written back, the IRCv3 tags, the case rules for names, and the text's
colours. Chat uses it, the Kosmos server uses it, automations use it to
post "the build finished" to a channel, and Xavier can use it to read and
answer one.

**IRC is a good protocol to build on here** because it is small, text, and
documented down to the byte: a client that speaks it reaches millions of
people on networks that already exist, and a server that speaks it is
reached by every IRC client on every other system (irssi, WeeChat,
HexChat, Halloy, Textual). Nothing here invents a protocol.

---

## What was read

- RFC 1459 (1993) and RFC 2812 (2000), the original protocol and its
  client half. RFC 1459 §8.10 is the flood control servers still use.
- The Modern IRC documentation, `modern.ircdocs.horse`, which is what
  servers do today rather than what the RFCs said: the 512-byte line, tags
  allowed 8191 more bytes for a client and 4096 for a server, registration
  in the order `CAP LS 302`, `PASS`, `NICK` and `USER`, `CAP REQ`,
  `AUTHENTICATE`, `CAP END`, then 001 to 005; casemapping announced in
  `RPL_ISUPPORT`; PING answered during registration; the numerics for
  NAMES (353, 366), TOPIC (331, 332, 333) and a nickname in use (433).
- IRCv3's specifications, `ircv3.net/irc/`: capability negotiation,
  message-tags, server-time, account-tag, away-notify, account-notify,
  batch, echo-message, labeled-response, multi-prefix, SASL 3.1 and 3.2,
  sts, extended-join, invite-notify, chghost, setname, standard-replies,
  monitor, typing, and two marked work in progress: chathistory and
  read-marker.
- IRCv3's WebSocket specification, `ircv3.net/specs/extensions/websocket`:
  subprotocols `text.ircv3.net` and `binary.ircv3.net`, one IRC line per
  WebSocket message with no CR LF.
- Libera.Chat's connection guide: `irc.libera.chat`, TLS on 6697, 7000 and
  7070. **Not checked**: OFTC's ports, and which SASL mechanisms each
  network offers beyond PLAIN.
- Cloudflare's documentation, read on 2 December 2026: Workers' TCP
  sockets, Durable Objects' WebSockets, and Spectrum (sources under *Where
  the Kosmos network runs*).
- The READMEs of ngIRCd and Ergo, on GitHub.

And the code here, for what exists today: `user/kits/network/`
(`net_kosmos.c`, `netclient.h`), `user/kits/tls/` (`tls_kosmos.c`,
`tls_core.h`), `user/servers/mdnsd.c` and `user/include/mdnsproto.h`,
`user/lib/mdns.lua`, `user/lib/netprogram.lua`, `user/bin/apps/servers.lua`,
`user/bin/programs/sshd.lua` and `maild.lua`, `user/init/init.lua`'s boot
words, `user/include/keyproto.h`, `user/include/notifyproto.h`,
`user/lib/notify.lua`, `user/lib/weblink.lua`, `user/lib/mailarrived.lua`
(pulses) and `user/kits/crypto/`.

---

## Feature set

### Chat, the application

**For Release 1**, if Diego wants Chat in it (*Decisions*, 1):

1. **Join the Kosmos network on first start.** It is in the list already,
   with a nickname taken from the person's name; Connect is one press.
2. **Add another network**: Libera.Chat and OFTC offered by name, or any
   server by its address and port. **TLS always for a public network**,
   port 6697, the certificate checked as JetSki checks one. Plain text only
   when the person turns TLS off for a server on their own network, and
   the window says so beside its name.
3. **Several networks at once**, each in the sidebar with its channels and
   private conversations under it.
4. **A nickname**, and a second and third to try when the first is taken
   (433). Changed with `/nick` or in the network's settings.
5. **Sign in with an account (SASL PLAIN)**, the password kept in the
   keyring through a door of Chat's own, never in a file and never in Lua
   longer than the sign-in takes. On the Kosmos network and on Libera, an
   account is what keeps a nickname yours.
6. **Join and leave channels**: a Join Channel… sheet, `/join #name`, and a
   channel's key when it has one. Joined channels come back after a
   restart.
7. **Private messages**: a person's name double-clicked, or `/msg name
   text`. A conversation opened by someone else appears in the sidebar
   with its unread count.
8. **The conversation**: each line with its time, the speaker's name in a
   colour of its own, `/me` as an action, and mIRC's colours and bold
   shown (or ignored, a setting). Long lines wrap; nothing is cut.
9. **The channel's people**, beside the conversation, by rank (operators,
   voiced, the rest) and alphabetically, with who is away shown dimmer.
10. **The topic**, across the top, and who set it and when (332, 333).
    Changed by an operator in place.
11. **Joins, parts, quits and nickname changes shown quietly**: one dim
    line, and several in a row folded into one ("3 joined, 1 left"). A
    setting hides them in large channels.
12. **Mentions highlighted**: a line with the person's nickname, or a word
    they chose, is marked in the conversation and counted in the sidebar.
13. **A banner for a mention or a private message**, through the
    notification server, when the window is not in front; a press on it
    opens that conversation. Do Not Disturb holds it as it holds the rest.
14. **History kept per channel**, as files in `/Home/Chat`, so a channel
    opens on where it was, and a search over it (later, through the Search
    door when `docs/search.md` is built).
15. **Reconnect after the network drops**, waiting longer between tries,
    and rejoining what was open. The sidebar says "Reconnecting" with a dot,
    and the lines missed are fetched where the server keeps them
    (chathistory, below).
16. **Links open in JetSki**, through `weblink.lua`.
17. **Copy and paste**: lines selected and copied as text, pasted into the
    input line. A paste of several lines asks first, since each would be a
    message (`docs/clipboard.md`).
18. **The input line**: Return sends, Up recalls what was sent, Tab
    completes a nickname, and the common commands work: `/join`, `/part`,
    `/msg`, `/me`, `/nick`, `/topic`, `/away`, `/quit`. Anything else
    starting with `/` is sent as it is, so every network's own commands
    work (`/msg NickServ ...`).
19. **Away**: set by hand, shown on the person in the people list.

**Later**:

- Typing shown ("Ana is typing"), the `typing` tag;
- read markers kept across a person's machines (`read-marker`, which
  IRCv3 marks work in progress);
- sts policies remembered, so a network that said "always TLS" is never
  tried in the clear;
- a channel list to browse (`LIST`), with a filter;
- files sent person to person (DCC) - not planned; the transfer client
  (`docs/transfer.md`, being designed) is the better door;
- pictures pasted as links, through a paste service.

**The IRCv3 capabilities Chat asks for, and why each:**

| Capability | Why |
|---|---|
| `cap-notify` | to hear when the server adds or removes one while connected |
| `sasl` | the sign-in; without it a nickname is anybody's |
| `server-time` | each line's time as the server saw it, so history fetched later sits in the right place |
| `message-tags` | what server-time, msgid and the rest travel in |
| `batch` | history and netsplits arrive as one batch, shown as one change |
| `echo-message` | what the person sent comes back as the server took it; the line typed is shown at once, dim, and made solid when it returns |
| `away-notify` | the people list knows who is away without asking |
| `account-notify`, `extended-join` | who is signed in to which account, so a known person can be told from someone using their nickname |
| `multi-prefix` | every rank a person has, not only the highest |
| `chghost`, `setname` | small, and they save a quit and a join being shown for a change of host |
| `invite-notify` | operators see invitations |
| `standard-replies` | errors in a form a window can show in words |
| `draft/chathistory` | **asked for only where offered**: the Kosmos network offers it (Ergo stores and replays history), so a machine that was off sees what it missed. Whether Libera offers it was not checked. It is marked work in progress by IRCv3, so Chat keeps its own history whatever the server does, and the server's fills the gap while it was away |

Not asked for: `labeled-response` (worth it only when a client sends
several commands whose replies could be confused; Chat does not), `monitor`
(a buddy list; later, with one), `userhost-in-names`.

### The Kosmos network, on the internet

What a person on any Kosmos machine gets by default:

1. **A server at a name Diego owns**, `irc.<domain>`, on 6697 with TLS
   and a real certificate (Let's Encrypt), so any IRC client on any system
   connects to it, not only Chat.
2. **`#kosmos`**, the channel Chat opens on first connect, and the
   channels anyone registered can make.
3. **Accounts**: a nickname registered once (`/msg NickServ REGISTER`, or
   a Create Account… sheet in Chat that sends it) and signed into by SASL
   after. Unregistered people can join `#kosmos` and talk; making a
   channel needs an account.
4. **History**: the last messages of each channel kept in the server's
   memory and replayed to a client that asks (chathistory), so a Kosmos
   machine that was off sees the morning's conversation.
5. **Moderation**: Diego and the operators he names can mute, kick and
   ban a person or an address range; the server limits how fast anyone can
   send (below); new accounts can be made to wait before they may message
   people privately, which is what stops most spam.
6. **Rules**, a short page on the website and in the MOTD: what the
   network is for, what gets someone banned, who to write to.

### A server on a Kosmos machine

**In Release 1 since 27 December 2026** (Diego: "In fact we can add a chat
server to kosmos so the chat app works with our own server", "Just like we
have web server in kosmos"). It was later than Release 1 (*Decisions*, 2):

1. **Turn it on in the Servers window**, on a page of its own, *Chat*,
   marked IRC, as Web, SSH and Screen sharing have theirs; started at boot
   if the page says so, or by the boot word `opt/kosmos/ircd=6697` on a
   development machine, as `sshd` is.
2. **Found on the local network**: announced by mDNS as `_irc._tcp`, so
   Chat on another Kosmos machine lists it under *On this network* with no
   address typed.
3. **Reached from outside over the VPN** (`docs/vpn.md`): a person on the
   VPN is on the network, so nothing more is needed.
4. **TLS**, with a certificate the machine makes for itself on first start.
   Chat remembers its fingerprint the first time and refuses a change, as
   `ssh` does with `known_hosts`; the page shows the fingerprint for other
   clients.
5. **Who may join**: *Anyone on this network*, *Anyone with the password*,
   or *Only people listed here* (each with a name and password, signed in
   by SASL), and *Only this network* as a switch, as File sharing has.
6. **Channels**: made by whoever joins them first, as IRC does; the page
   can name channels that always exist, with a topic, and who their
   operators are.
7. **Who is here, and end it**: the people connected, from where and since
   when, and Disconnect, as SSH's sessions are shown.
8. **What it keeps**: nothing on disk but its settings. The last 200 lines
   a channel in memory, for a client that rejoins; gone at a restart. Its
   log on the page is who connected and left, never what they said.

### Who else uses the pieces

- **The IRC Kit**: Chat, the Kosmos server, automations, Xavier, and a
  test: `tools/test_irc.c` holds it to recorded lines.
- **Automations** (`docs/automations.md`): a new step, **post to a
  channel** - "when the build finishes, say so in #builds" - and a new
  trigger, **when a message mentions me**. The step goes through Chat's
  background half, `chatd`, if it is running, and connects for the one
  message if not.
- **Xavier** (`docs/xavier.md`): "read me what was said in #kosmos this
  morning", answered from the channel's history file; and, if Diego wants
  it, Xavier in a channel answering when named.
- **The TLS Kit's server side** (new for the Kosmos server): `httpd` for
  HTTPS, and Mail if it ever serves.
- **A WebSocket transport** - only if the Kosmos network is put on
  Cloudflare (*Decisions*, 3) - would also serve any future program that
  talks to a web service live.

---

## Where the Kosmos network runs

### Cloudflare

What the documentation says, read on 2 December 2026:

- **A Worker answers HTTP and WebSocket.** Inbound TCP to a Worker is
  possible through its `connect()` handler, which the page marks **public
  beta**, and public TCP traffic reaches it only "through a Spectrum
  application with the Worker as its origin" or from another Worker
  (developers.cloudflare.com/workers/runtime-apis/tcp-sockets/). It also
  says `startTls()` is not supported on sockets Spectrum delivers to a
  Worker.
- **Spectrum** proxies TCP and UDP. "Custom TCP/UDP applications require
  an Enterprise plan with Spectrum as a paid add-on"
  (developers.cloudflare.com/spectrum/). The plan table, as found by a
  search, gives Pro SSH and Minecraft and Business RDP as well, one
  application each, and arbitrary TCP to Enterprise only; a newer preview
  of that table disagrees about Pro and Business, so the live page should
  be read before relying on it. Pro and Business Spectrum applications
  without Spectrum Enterprise do not terminate TLS
  (developers.cloudflare.com/spectrum/reference/configuration-options/).
- **Durable Objects** accept WebSockets and can "connect thousands of
  clients per instance". With the Hibernation API an idle object sleeps
  without dropping its clients, and "Billable Duration (GB-s) charges do
  not accrue during hibernation"; in-memory state is lost when it sleeps,
  and per-connection state survives in an attachment of up to 16,384 bytes
  (developers.cloudflare.com/durable-objects/best-practices/websockets/).
  **Not checked**: Durable Objects' current price and free allowance.

So the Cloudflare route that fits is **IRC over WebSocket**: a Worker
takes the WebSocket, and a Durable Object holds the channels and passes
lines between their members. What that costs:

1. **The server is ours, in TypeScript**, on Cloudflare: registration,
   channels, modes, NickServ's accounts, flood control, bans, history.
   No existing ircd runs there. It is the Kosmos server written a second
   time in another language, and it is the half that has to be right on a
   public network.
2. **Ordinary IRC clients cannot reach it.** irssi, WeeChat and HexChat
   speak TCP. Only WebSocket clients would (a browser client, Halloy), so
   "a very known protocol" would hold only for Kosmos and the web.
   Port 6697 for everyone means Spectrum, which is Enterprise.
3. **Chat needs a WebSocket transport.** Kosmos has none outside JetSki:
   WebKit has one inside JetSki's own process, and nothing in the Network
   Kit, the TLS Kit or `user/lib` speaks WebSocket (searched on 2
   December). It would be RFC 6455's client: an HTTP request with
   `Upgrade`, the `Sec-WebSocket-Accept` check (SHA-1 and base64; BearSSL
   has SHA-1 and Mail's libraries have base64, not checked for reuse),
   frames masked one way and unmasked the other, ping and close. About 400
   lines of C in the Network Kit beside its TCP, plus a test against a
   WebSocket server on the Mac.
4. **Hibernation loses the in-memory state**, so the channels' members
   and history have to be written to the object's storage as they change.

### A rented Linux machine

A small virtual machine at Hetzner, DigitalOcean, Fly.io or the like,
running an ordinary ircd on 6697. **Not checked**: current prices; the
smallest machines at these providers are a few euros or dollars a month,
and an ircd for a few hundred people needs the smallest there is.

The ircd to run there:

| | Ergo | ngIRCd | InspIRCd | Kosmos's own, built for Linux |
|---|---|---|---|---|
| Language | Go | C | C++ | C (the kit) |
| Licence | MIT | GPL 2 | GPL 2 (not checked) | MIT |
| Accounts (NickServ) built in | yes | no | modules | to write |
| SASL, IRCv3, history | yes, yes, stores and replays | not mentioned in its README | modules (not checked) | to write |
| WebSocket | yes (listed by IRCv3) | not mentioned | yes (listed by IRCv3) | to write |
| TLS certificates reloaded while running | yes | not checked | not checked | to write |
| Installed as | one binary and a YAML file | a package | a package | to build |

**Ergo is the simplest and the safest to run**: one binary, accounts,
SASL, history and WebSocket in it, with nothing else to install - no
separate services daemon, which every other choice needs for accounts -
and it is the one designed around IRCv3, which is what Chat speaks. Its
WebSocket listener also leaves the Cloudflare idea open later: a web
client for the website could connect to the same server.

Running Kosmos's own server there would test our code in public, which is
exactly the wrong place to test a door into a machine. It is worth doing
once it has lived at home for a while, and not before.

### What Diego would do himself

None of this can be done for him, and none of it is done by this design:

1. **An account** at the provider, with a payment method.
2. **A domain name**, or a name under one he has: `irc.<domain>`, an A
   record pointing at the machine.
3. **The machine**: Debian or Ubuntu, SSH by key only, a firewall that
   lets in 6697 and SSH and nothing else, and automatic security updates.
4. **Ergo** installed and set up; a script in `tools/` can write its
   configuration for him to read, and the steps written in a page.
5. **The certificate**: Let's Encrypt through `certbot`, renewed by
   itself every 60 to 90 days, with Ergo told to read it again. Checked
   once after the first renewal.
6. **Keeping it**: Ergo updated when a release fixes something, its
   account database backed up, and an address people can write to about
   abuse.
7. **Being the network's operator** - the next section.

### A public server is a responsibility

- **Abuse arrives.** Spam bots find open IRC servers within days. Ergo's
  defences, to be turned on from the start: connection limits per address,
  a throttle on new connections, flood control, and new accounts unable
  to message strangers for a while. **Not checked**: the exact names of
  these settings in Ergo's configuration.
- **Someone has to decide.** Diego is the first operator; the rules page
  says who else is and what gets a person muted, kicked, or banned by
  account or address.
- **Privacy.** The server sees every message on it. What it keeps should be
  the least that works: history in memory only, a day's worth at most, so
  a restart forgets it; no log of what was said; a log of connections for
  a week, for abuse; addresses hidden from other users (Ergo has cloaks,
  not checked how they are set). Written plainly on the rules page.
- **Law.** Running a public chat server can bring requests about what was
  said on it. Keeping little is the answer that leaves least to hand over.
  Diego's own judgement; nothing here is advice.

### What this changes

- **Kosmos does not need its own server for Release 1.** The hosted Ergo
  is the Kosmos network, and Chat connects to it by default. The server on
  a Kosmos machine is for a home or an office, later.
- **Chat needs only TLS over TCP** with the hosted Ergo, and the Network
  Kit and the TLS Kit already supply that. A WebSocket transport is needed
  only on the Cloudflare route.
- **Accounts are the server's**, NickServ's and Ergo's, and the sign-in is
  SASL, which Chat needs anyway for Libera.

---

## Architecture

```
  Chat (the window, Lua)           automations, Xavier
        |   /Running/chatd, tables; a pulse when lines arrive
        v
  chatd (Lua, in the background) ---- IRC Kit (C): lines, tags, names, colours
     |            |          |
     |            |          +-- the keyring's `irc` door (C): SASL passwords
     |            +-- notify.lua -> /Notifications: banners
     +-- TLS Kit (C, BearSSL) over the Network Kit (C, TCP rings)
            |
            v
  the Kosmos network (Ergo on a rented machine)   Libera.Chat, OFTC
  a Kosmos machine's ircd (later): Lua over the IRC Kit, the TLS Kit's
                                   new server side, mDNS
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| A TCP connection | the Network Kit, `use("/Kosmos/Kits/network")`: `connect`, `listen`, `accept`, `poll`, `resolve`, a connection's `read`, `write`, `wait` | there |
| TLS, as a client | the TLS Kit, `tls.client(conn, name)`, BearSSL; nothing in it blocks | there |
| TLS, as a server | the TLS Kit: `tls.server(conn, key, chain)`, on BearSSL's server context, which nothing in Kosmos uses yet | **new**, for the Kosmos server only |
| A certificate the machine makes | an ECDSA P-256 key (BearSSL makes one) and a self-signed certificate written in DER; BearSSL reads X.509 and does not write it | **new**, about 200 lines of C, in the TLS Kit |
| IRC's lines | **the IRC Kit**, `user/kits/irc/` | **new** |
| Passwords for SASL | the keyring, a new kind `KEY_KIND_IRC` and an `irc` door, as Mail has `mail` (`kosmos: needs keyring-mail` in `mail.lua`) | **new door** |
| Banners | `notify.lua`, the notification server | there |
| A worker's news in a window | pulses, `sys.pulse` (`docs/pulses.md`, built), as `maild` tells Mail | there |
| Links | `weblink.lua` | there |
| Copy and paste | the clipboard (`docs/clipboard.md`) | as it lands |
| Found on the local network | `mdns.lua`'s `publish` and `browse`, `mdnsd`. It publishes an empty TXT record today, so nothing can be said there (TLS or not); Chat assumes TLS and the port from the SRV | there |
| The Servers page | `servers.lua`'s `SERVERS` table and a page function, `netprogram.lua` for the port, status and log | **a page** |
| Started at boot | init's boot words, as `opt/kosmos/sshd=22` | **one more word** |
| Passwords of a server's listed people | the Crypto Kit's Argon2 (`argon2.c`), stored as hashes | there |

### The IRC Kit - `user/kits/irc/`, C, new

`use("/Kosmos/Kits/irc")`, one door. **It does no I/O**, as the SSH Kit
does none: it is handed bytes and answers parts, or handed parts and
answers bytes, so it runs in Chat, in the server, and on the Mac in a host
test.

- **Reading**: a connection's bytes split into lines (CR LF, or a bare LF
  as servers are asked to accept), each line into its tags, source,
  command and parameters, the tags' escapes undone (`\:` `\s` `\\` `\r`
  `\n`). Lines longer than the limits - 512 for the message, 8191 more for
  a client's tags, 4096 for a server's - are refused whole, never cut in
  the middle of a character.
- **Writing**: a command and its parameters written as a line, the last
  one with `:` when it needs it, tags escaped, and **a long message split
  into several**, at a space where there is one and never inside a UTF-8
  character, counting the prefix the server will add.
- **Names**: the casemapping a server announces in 005 (`ascii`, or
  `rfc1459`, where `[]\~` are the capitals of `{}|^`), so `#Kosmos` and
  `#kosmos` are one channel; `005`'s `PREFIX`, `CHANTYPES`, `CHANMODES`
  and `NICKLEN` read into a table.
- **Text**: mIRC's control codes (bold, colour, italics, reset) turned into
  runs a window can draw, or removed; CTCP `ACTION` recognised. Text that
  is not UTF-8 is read as Latin-1, which is what old clients send.
- **SASL PLAIN**'s one message, built from a name and a
  `crypto.secret()` in C, so the password does not become a Lua string.
- **Flood control** for the server: RFC 1459 §8.10's message timer, a
  count each person carries, in C so the server's loop asks one question
  per line.

Held by `tools/test_irc.c` to lines from the Modern IRC documentation's
examples and to recorded sessions with Libera and Ergo; and to the
`ircdocs/parser-tests` set if it suits (**not checked**).

### `chatd`, Chat's background half - Lua, new

**What `maild` is for Mail.** A program the desktop starts when Chat is
first opened, and that keeps going when the window closes, so
connections stay up and a mention still reaches the Deskbar.

- **Every connection is a coroutine**, stepped when its socket has news,
  and one loop waits on all of them with `fs.poll`, answering
  `/Running/chatd` between, as `maild` does. **The waits are all here**:
  resolving a name, the TCP handshake, TLS, registration, SASL, a
  reconnect's pause. The window never makes one (`docs/nowait.md`).
- **History** is a file a channel, `/Home/Chat/<network>/<channel>.chat`,
  one line a message - its time, its kind, who, the text - appended in
  batches every half second, or at once for a line that mentions the
  person. A window reading it later reads the file, not `chatd`.
- **The window and `chatd` talk in tables through `/Running/chatd`** - an
  application's own name, which `CLAUDE.md` allows to take tables:
  `{ type = "send", network, target, text }`, `join`, `part`, `nick`,
  `connect`, and `since`, which answers the lines after a number, a
  message's worth at a time. When lines arrive `chatd` **pulses** the
  window with the conversation's number - at most one pulse every 50 ms a
  conversation - and the window asks `since` on its own loop.
  `chatd` answers from what it holds, so the question is a few
  microseconds; until `window:ask` (`docs/nowait.md` N3) exists, that is
  the one call the window makes, and it never waits on the network.
- **A channel's people** are `chatd`'s: the window asks for them a page at
  a time when the channel is opened, and is told who joined and left
  after. A channel of 2,000 is about 32 KB of names, sixteen replies.
- `kosmos: needs network keyring-irc`.

### Chat, the window - Lua, new

`user/bin/apps/chat.lua`, a window in the UI kit: the sidebar (networks,
channels, private conversations, unread counts), the topic, the
conversation (a list of lines it draws from what `chatd` sent, the oldest
dropped from memory past a few thousand and read again from the history
file when scrolled to), the people list and the input line. What it
already knows it draws at once: the sidebar and the last lines from the
history file on open, and the line typed, dim, the moment Return is
pressed.

### The Kosmos server, `ircd` - Lua over the IRC Kit, new and later

`user/bin/programs/ircd.lua`, the same shape as `sshd`: a program the
Servers window or the boot word starts, `netprogram.open{ name = "ircd",
port = 6697, ... }` for the port, the status, the log and Disconnect, and
one loop for every connection. **The policy is Lua and every byte is C**:
the IRC Kit reads and writes lines, the TLS Kit encrypts, the Network
Kit's rings carry them; `ircd` decides who may connect, what a channel is,
who is an operator. It is what a C server is for in `CLAUDE.md`'s split
(a hot loop small and bounded) and what Lua is for (names, tables and
rules, where an overflow would be an evening), and it is how `sshd`,
`httpd` and `vncd` are built.

It keeps no server-to-server linking and no services: one machine, one
network. Channels and their modes (`+i +k +l +m +n +t`, `+o +v`), topics,
KICK, private messages, AWAY, WHO and WHOIS, the IRCv3 capabilities Chat
asks for, SASL PLAIN against the people listed on its page, chathistory
from the 200 lines a channel it holds.

`kosmos: needs network` and the settings kit (`prefs.lua`, "servers"), for its
settings and its key. Nothing else: it cannot read `/Home`, start a
program or reach the keyring. A person on it is a line of text in its
memory and nothing more.

### Data: a region or a message

- **The bytes of a connection** are in the Network Kit's rings, regions
  shared with the stack, as for every connection. They reach Lua as
  strings only after the TLS Kit has decrypted them, one read at a time.
- **Lines are messages**, and that is right here: a chat line happens
  because a person typed it, not because a clock came round, which is the
  test `CLAUDE.md` gives. Between `chatd` and the window a line is a table
  in a reply, a few hundred bytes.
- **History is a file**, read by the window directly.

### What is C and what is Lua

**C**: the IRC Kit, the TLS Kit's server side and the certificate writer,
the keyring's door. **Lua**: `chatd`, Chat's window, `ircd`. No new server
in C; the Kosmos server is a program, as `sshd` is (*Decisions*, 2).

### The busiest paths

**A busy channel scrolling in Chat.** A large Libera channel at its
busiest is tens of lines a second; a netsplit is a few thousand quits in
one burst. Per line: the TLS Kit decrypts (C), `chatd`'s loop hands the
bytes to the IRC Kit, which returns each line's parts (C, a small table
each), `chatd` appends it to the conversation and the batch for the file,
and pulses the window once for the lot. The window asks `since`, gets up
to a message's worth, and draws the new rows. **Where the time goes**: the
tables the IRC Kit makes per line, and drawing text; the collector sees a
few kilobytes a second. A netsplit arrives as a `batch` and is shown as
one line, "1,204 people left (netsplit)", so the window never draws
thousands of rows. To be measured when built, with a recorded netsplit
played into `chatd` on the M700.

**A Kosmos server with many people.** One message to a channel of N: the
IRC Kit reads it once and writes the outgoing line once, with its tags
(`time`, `msgid`, `account`); `ircd` loops over the channel's members
handing the same string to each connection, and the TLS Kit encrypts it N
times. **Where the time goes**: the N encryptions, in C - AES-GCM or
ChaCha20-Poly1305 for a line of a few hundred bytes is a few microseconds
each - and the Lua loop of N calls. For a home server of fifty people
that is well under a millisecond a message. Measured when built, with a
test client that opens 200 connections.

### Security

**The Kosmos server is a door into the machine**, so:

- **It holds one capability that matters**: its listening port. No file
  outside its own folder, no keyring, no programs, no window manager. A
  bug in it gives an attacker what `ircd` has, which is a list of
  nicknames.
- **Every line is checked by the kit before Lua sees it**: too long,
  wrong shape, not a command it knows - refused in C, so `ircd` is never
  handed something it has to think about (`CLAUDE.md`, a server receives
  exactly what it expects).
- **Flood control**: RFC 1459 §8.10's timer, a line costing two seconds
  and ten seconds allowed ahead; past it, lines wait, and a person far past
  it is disconnected with "Excess flood", as every ircd does.
- **Limits that are settings, not compiled numbers**: connections from one
  address (default 5), new connections a second, people in all (default
  from the machine's memory, as every pool here is), channels a person may
  join. Each on the page.
- **Registration in time**: a connection that has not sent NICK and USER
  within 30 seconds is closed; a PING unanswered for two minutes ends it.
- **Passwords** for listed people as Argon2 hashes in its folder, never the
  password; three wrong from one address and that address waits, as
  `telnetd` and `sshd` wait.
- **TLS on by default**; plain text only when the page says *Only this
  network* and the person turns TLS off, with the page saying what that
  means in one line.

**Chat is a door too**, the other way: a line from a stranger reaches it.
The IRC Kit refuses malformed lines in C; colours and text are drawn,
never interpreted; a link opens only when pressed; nothing a message says
runs anything. CTCP requests other than `ACTION` and `PING` are not
answered, so a stranger cannot ask Chat what system it runs on.

---

## Steps

Each leaves a permanent test.

- **C1. The IRC Kit**: reading, writing, splitting, tags, casemapping,
  005, colours, SASL PLAIN, flood control. Held by `tools/test_irc.c` on
  the Mac, natively, to lines from the Modern IRC documentation and
  recorded sessions.
- **C2. `chatd`**: one network, TLS, registration with CAP 302, SASL from
  the keyring's new `irc` door, PING, joins and parts, history files,
  reconnect. **A guest suite, `x86-irc`**: `chatd` in the guest connects
  through QEMU's forwarding to **Ergo run on the Mac** as this user on a
  port of its own (downloaded and checked by its release's sums), signs
  in, joins, sends, receives a line Ergo is told to send, loses the
  connection when Ergo is stopped and comes back when it starts.
  **Built, 2 December**: the kit is `user/kits/irc/` (`irc.c`, the door
  `irc_kosmos.c`), held by `tools/test_irc.c` to 259 checks, among them
  the ircdocs parser-tests cases. `chatd` is
  `user/bin/programs/chatd.lua`. The suite is `tools/run_chat.py`, and
  `--wrong` is its control with a refused password. The peer is
  `tools/ircpeer.py`, a Python IRC server on the Mac with TLS, CAP 302,
  SASL PLAIN, echo-message and server-time, stopped and started on the
  same ports. It stands in for Ergo, so nothing is downloaded and the
  suite can drop a connection when it chooses. Ergo stays the peer for C6.
  **The keyring's `irc` door, written 2 December, for its first gate**:
  `KEY_KIND_IRC` (10) in `keyproto.h`, a door row in `keyring.c` beside
  `sshclient`'s, and init's half - `kosmos: needs keyring-irc`,
  `fs.irc_password`, `fs.irc_password_keep` and `fs.irc_password_forget`
  on kind 10. A password Chat hands `chatd` goes into the keyring; with no
  door it is held in memory and the log says so. Passwords lists the kind
  as Chat's.
  **The reconnect race seen once in a gate**, read rather than caught:
  a password arriving while there was no session left `n.reconnect` set,
  so the next connection was cut on its first pass and waited the doubled
  pause; `signed_in` was never cleared between sessions; and a wake set
  while connected cut the next real pause short. All three are fixed; the
  exact symptom has not been reproduced.
- **C3. Chat's window**: sidebar, conversation, people, topic, input,
  quiet joins, mentions. In `x86-irc`: the window opens on the history
  file at once, a line typed shows before Ergo echoes it, a mention marks
  the sidebar, and a screen is compared.
  **Built, 2 December, and run in a guest since** (`x86-irc-window`):
  `user/bin/apps/chat.lua` - the sidebar with unread counts, the topic,
  the conversation with joins and parts folded and mentions tinted, the
  people by rank, the input with the nickname beside it, recall on Up and
  a name on Tab, a private conversation on a double click. It starts
  `chatd` through wm and hears it by a pulse. Every call it makes to
  `chatd` and every file it reads goes through `win:ask`, so the window
  never waits on either; it opens on the history file read by its worker.
  The window's half is `tools/run_chat.py --window`, W1 to W9, driven by
  the window's control names (`Conversation`, `Conversations`, `Message`).
- **C4. Banners, links, copy and paste, several networks**: a mention with
  the window behind gives a banner; two Ergo instances on two ports as two
  networks.
  **Built, 2 December, held by `x86-irc-window`**: `chatd` posts a banner
  for a mention or a private message unless a window said in the last
  minute it shows that conversation, at most one per conversation in ten
  seconds, and none for a notice; the banner opens the conversation's
  history file, and Chat (`kosmos: opens chat`) shows it in the open
  window. The sidebar groups conversations by network, with *Add…* for a
  network. Links are underlined and open on a press; lines are chosen
  with a press and Shift, copied as `[hh:mm] <who> text`; a paste of
  several lines asks first. The suite runs two peers, TLS and plain, as
  the two networks; copy and a link's press are not in it.
- **C5. The Kosmos network** (Diego's part, *What Diego would do
  himself*): Ergo on a rented machine, its configuration written by a
  script in `tools/` he reads first; Chat's default network set to it.
  Its test is a person connecting; no suite reaches the internet.
- **C6. chathistory**: a machine that was off sees what it missed, against
  the Mac's Ergo in `x86-irc`. **Built in 0.12.216**: `chatd` asks for
  `draft/chathistory` where it is offered and remembers, a channel each,
  when its last line was said - from the end of the history file after a
  restart. Joining again it asks `CHATHISTORY AFTER <channel>
  timestamp=<that time> 100`; what comes back in the `chathistory` batch is
  kept, counted unread and says no banner, and a line kept already is not
  kept twice (the file's times are whole seconds, so the last second's
  lines are remembered too). `x86-irc` runs against `ircpeer.py`, which
  keeps each channel's lines and answers as Ergo does: two lines said
  while the connection is cut come back, once each, though the server is
  asked again after it returns.
- **C7. Automations' "post to a channel" and "when a message mentions
  me"**, in `x86-automations`, against the Mac's Ergo.
  **Built, 3 December, held by `x86-automations`** (its fifth part): a step `post`
  (`network`, `channel`, `text`) in `automations.lua`, which hands
  `chatd` an `input` and takes its answer - always as words, a line that
  starts with `/` sent as it reads - and a trigger `mention` (`network`
  and `channel`, any when empty) in `autod`, which finds `{sender}`,
  `{text}`, `{network}` and `{conversation}`. `autod` watches `chatd` with
  a code of its own while a mention automation is on, renewed on its
  five-second look (`unwatch`, then `watch`), and on the pulse asks
  `since` the newest event it has seen; an event fires when it has
  `mention`, is not `mine`, is not a notice, and is no older than this
  `autod` - so a line played back from before is not news, and an
  automation's own answer cannot set it off again. The Automations window
  offers both by name: *Post to a channel* in Add a step, *When a message
  mentions me* in Change. The suite talks to `tools/ircpeer.py` in plain
  text, as `run_chat.py` does, rather than to Ergo: a post made in the
  window and run, heard by the server; then the same automation made a
  mention's, answering `{sender} said: {text}` in `{conversation}`, fired
  once by ana naming dan and not by a line naming nobody nor by its own
  answer. Run Now also learned to see a run too quick for the window's
  clock, by its history. **Not yet**: `post` belongs among
  `automate.lua`'s verbs, as `auto.post`, so a script (A6) has it too;
  two mentions while the automation is still queued run it once, as two
  mails do; and an event that said it was played back would be cleaner
  than its time.
- **S1 and S2 built in 0.12.486** (`testing.md` 18.1387): `tls.make`,
  `tls.server` and a client's `fingerprint`, and `ircd` at the prompt or by
  the boot word. TLS 1.2 only. Its settings are the `chat` part of the
  Servers window's file, and its key and certificate are kept beside it.
  Chat's *Private server* remembers the certificate the first time, sends
  nothing before it is checked, and refuses another. **Left**: a room
  of 200 people filled and timed.
- **S1. The TLS Kit's server side and the certificate writer**: a host
  test where the TLS Kit's client and server talk to each other, and
  OpenSSL's `s_client` on the Mac reads the certificate.
- **S2. `ircd`**: registration, channels, modes, private messages, SASL,
  flood control, limits. **In `x86-ircd`**: Chat in the guest talks to the
  guest's own `ircd`; and **`irssi` or a small Python client on the Mac**
  talks to it through QEMU's forwarding - a client that is not ours, which
  is what keeps `ircd` honest. A flood is sent and refused, a 200-person
  channel filled and timed.
- **S3. The Servers window's Chat page**, drawn in `docs/chatserver.html`,
  agreed on 27 December 2026 (Diego: "Chat server mockup is good") and **built
  in 0.12.487** (`testing.md` 18.1388). A new server starts with a password and
  the local network only. The page has the people and rooms, the invitation
  (`invitation.lua`) and the certificate; `ircd` announces `_irc._tcp` by mDNS.
  Chat lists the servers it hears under *On this network*, takes an invitation,
  and asks about a changed certificate (`chatd`'s `trust`). In
  `x86-ircd-window` and `x86-mdns`.
- **W1. A WebSocket transport** - only if Decision 3 goes to Cloudflare:
  RFC 6455's client in the Network Kit, held to a WebSocket server on the
  Mac, and Chat speaking `text.ircv3.net` through it.

---

**A private server, for people who know each other** (Diego, 27 December
2026: "Kosmos chat should have another Kosmos network server option which is
a self hosted one so several Kosmos users can connect to. Private chat
sever"). S1 to S3 are that server, Kosmos's own code (Diego, the same day: "Can we
code our own chat server in kosmos instead of using ergo?"). The public
network starts on Ergo, and can move to ours once ours has proved itself:
Chat speaks to both alike. Chat's side came first, in 0.12.485: *Add
Network* has **Private server**, which asks for the address and the server's
password. Since 0.12.486 that server can be `ircd`; it can also be any IRC server with a password, such as Ergo
by `ergo-setup.md`. With S3, the Servers page also gives an invitation: one
line to paste into Add Network, holding the address, the certificate's
fingerprint and the rooms. The password is told separately.

---

## Decisions for Diego

All nine taken as recommended, 2 December 2026.

1. **Chat in Release 1?** *Recommended*: **yes, C1 to C5 only** - the
   client and the hosted Kosmos network - because it gives a person who
   tries Kosmos somewhere to talk to other people trying it, and it costs
   no Nebula, driver or server work. The Kosmos server at home comes after
   Release 1. *Alternatively*: all of it after Release 1, which keeps the
   focus on Wi-Fi and Bluetooth (`docs/release1.md`).

2. **A server on a Kosmos machine: ours, a port, or none?**
   *Recommended*: **our own, small, later**: `ircd` as a Lua program over
   the IRC Kit, as `sshd` is - one network, no linking, no services, on the
   same kit Chat uses. The IRC Kit is shared, so the server's own part is
   the policy, an estimated 1,500 to 2,000 lines of Lua. *Alternatively*:
   **port ngIRCd** (C, GPL 2, a single process): it would need the POSIX
   layer (`runtime/posix/`) for its sockets and its loop and TLS from BearSSL
   in place of OpenSSL or GnuTLS, and it has no accounts and nothing of
   IRCv3 in its README; its size was **not checked**. Ergo cannot be ported:
   it is Go, and Kosmos has no Go runtime. *Or*: no home server at all, the
   hosted network being enough.

3. **Where the Kosmos network runs.** *Recommended*: **Ergo on a small
   rented Linux machine**, on `irc.<domain>` port 6697 with a Let's
   Encrypt certificate. It is an existing, MIT-licensed server with
   accounts, SASL, history and WebSocket built in; any IRC client reaches
   it; Chat needs nothing it does not already have; and it costs a few
   euros a month and an evening to set up, then updates and moderation.
   *Alternatively*: **Cloudflare**, a Worker and a Durable Object speaking
   IRC over WebSocket: no machine to keep, but an ircd of our own written
   in TypeScript, reachable only by WebSocket clients unless Spectrum's
   Enterprise plan is bought, and a WebSocket transport added to Kosmos
   (W1). *Or*: Kosmos's own `ircd` built for Linux on the rented machine,
   once it has lived at home - not first.

4. **The application's name.** *Recommended*: **Chat**, with IRC shown as
   its protocol where a protocol is shown, as *Screen sharing* is marked
   VNC (`docs/uireview.md` rule 4: words a person says). *Alternatively*:
   **IRC**.

5. **A background half, `chatd`, or connections in the window?**
   *Recommended*: **`chatd`**, as Mail has `maild`: connections and
   mentions outlive the window, every wait is outside the window
   (`docs/nowait.md`), and automations and Xavier post through the same
   connection. *Alternatively*: the window holds its connections and
   waits on a worker (`window:ask`, nowait N3), and everything stops when
   it closes.

6. **Registration on the Kosmos network.** *Recommended*: **anyone may
   join `#kosmos` and talk; an account to make a channel or keep a
   nickname; new accounts wait a day before messaging strangers**.
   *Alternatively*: an account to say anything, which stops more spam and
   asks more of a person trying Kosmos for twenty minutes.

7. **What the Kosmos network keeps.** *Recommended*: **history in memory
   only, a day at most; no log of what was said; connections kept a week
   for abuse; addresses hidden from other users**, written on the rules
   page. *Alternatively*: history kept on disk, so it survives a restart,
   which is more to hand over if anyone asks.

8. **The home server's certificate.** *Recommended*: **made by the
   machine, with its fingerprint remembered by Chat the first time** and
   shown on the Servers page, as SSH's host key is. *Alternatively*: plain
   text on the local network only, which saves S1 and leaves every
   password on the network in the clear.

9. **Who may join the home server by default.** *Recommended*: **anyone
   with the password, on this network only**, the password shown on the
   page to hand to people. *Alternatively*: open to the local network, or
   only the people listed.

---

## Sources

- RFC 1459, *Internet Relay Chat Protocol*, 1993; RFC 2812, *Internet Relay
  Chat: Client Protocol*, 2000.
- *Modern IRC Client Protocol*, https://modern.ircdocs.horse/
- IRCv3 specifications, https://ircv3.net/irc/ ; IRCv3 WebSocket,
  https://ircv3.net/specs/extensions/websocket
- Libera.Chat, *Connecting*, https://libera.chat/guides/connect
- Cloudflare: https://developers.cloudflare.com/workers/runtime-apis/tcp-sockets/ ,
  https://developers.cloudflare.com/spectrum/ ,
  https://developers.cloudflare.com/spectrum/reference/configuration-options/ ,
  https://developers.cloudflare.com/spectrum/protocols-per-plan ,
  https://developers.cloudflare.com/durable-objects/best-practices/websockets/
- ngIRCd, https://github.com/ngircd/ngircd ; Ergo, https://github.com/ergochat/ergo
