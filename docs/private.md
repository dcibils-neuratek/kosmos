# JetSki's private mode: a window that keeps nothing, and gives little away

Diego, 27 November 2026: "after this we need jetski to have a private mode
for safe and anonymouse browsing". Designed the same day, and agreed - every recommendation below (*Decisions*):
the window is `docs/private.html`, the diagram
`docs/private-architecture.png`, drawn from
`docs/private-architecture.html`. **P1 is built** (0.12.117, `testing.md` 18.1034).

**In short.** A *private window* is a JetSki window whose browsing leaves
nothing on the machine once it closes - no history, cookies, site data,
cache, open tabs or counts - and which gives sites less to recognise you
by: every tracker list on, third-party cookies refused, a "do not sell or
share" signal sent. It is a JetSki process of its own, whose WebKit keeps
its data in memory. Its network process is **not handed `/Home`**, so it
cannot write browsing data even by mistake. What it does *not* do, and
says plainly on its start page: it does not hide your address from the
sites you visit or from your network. Hiding that is Tor's job, and
whether to add Tor (in a sandbox, P5) is a separate decision.

---

## Feature set

What a person can do with it:

1. **Open a private window** - from JetSki's menu (*New private window*),
   with **Control-Shift-N** in JetSki, by right-clicking a link (*Open link
   in a private window*), and from anywhere with `jetski --private`. A
   launcher in the Kosmos menu, *JetSki Private*, is decision 2.
2. **See that it is private, at every moment.** The window's header is a
   deep violet instead of the window's own colour, with a mask and the word
   *Private* beside the address. The Deskbar button reads "JetSki -
   Private" with the mask on its icon. A screenshot of the window is still
   unmistakable.
3. **Tabs inside it**, as in any JetSki window: Control-T makes a private
   tab in a private window. All the tabs of one private window share one
   private session, so a site you signed in to in one tab is signed in in
   the next. Two private windows do not share one (decision 3).
4. **A start page that says what private means** - what is kept and what is
   not, in a short list, with the favorites beneath it as in any new tab.
5. **Nothing kept when it closes**:
   - no history (`/Home/Settings/JetSki/History` untouched);
   - no cookies, local storage, IndexedDB or service workers - all in
     memory, gone with the process;
   - no cache on disk - WebKit's memory cache only;
   - no tabs to reopen (`/Home/Settings/JetSki/tabs` untouched);
   - no counts added to the shield's monthly tally
     (`/Home/Settings/Filters/kept`);
   - the downloads list forgotten. A **file you download stays** where it
     was saved, as in every browser: you asked for that file.
6. **What you choose to keep, kept**: a page added to the favorites, a page
   saved with *Save page as*, a download, and a change in Settings. Those
   are things a person does on purpose, and a private window that refused
   them would be broken rather than private (decision 4).
7. **Tracking protection at its strongest**, whatever Settings says for
   ordinary windows: every filter list on, EasyPrivacy included;
   third-party cookies refused; no site allowed past blocking; and
   `Sec-GPC: 1` (Global Privacy Control) and `DNT: 1` sent with every
   request.
8. **A plainer fingerprint** (decision 5): the same user agent as Safari on
   a Mac, the commonest WebKit there is; the GPU named generically to a
   page's WebGL; and a site's request for the camera, the microphone or the
   location refused without asking.
9. **Close it, and it is gone.** Closing the window ends its process. The
   memory goes back to Nebula, and there is no swap for any of it to have
   been written to. Ordinary JetSki windows open at the same time are
   untouched, and they never see a private window's cookies, nor it theirs.

**Left out, on purpose**:

- **A private tab in an ordinary window.** Chrome and Firefox never mix
  them, and Safari mixes them only per window. A tab that looks like its
  neighbours and keeps nothing is how a person gets surprised in both
  directions.
- **A lock on private windows** (Face ID in Safari). Kosmos has no lock yet
  (`keyring.md` K9).
- **Hiding your address.** Said on the start page, and left to Tor (P5).

---

## Architecture

### The pieces, and what supplies each

| Piece | Supplied by | New? | Language |
| --- | --- | --- | --- |
| The private window: the violet header, the mask, the start page, `--private` | **JetSki** (`user/installed/JetSki/jetski.lua`), its own window | changed | Lua |
| *New private window*, Control-Shift-N, *Open link in a private window* | JetSki's menu (`menu.lua`) and its right-click (`jetski.lua`), asking `wm` to launch `jetski --private` | changed | Lua |
| History, tabs, the shield's tally not written | JetSki: `J.private` skips `history.record`, `prefs.save_tabs`, `save_kept` | changed | Lua |
| A data store in memory | **The WebKit Kit** (`user/kits/webkit/webkit.cpp`): `webkit.private()`, before the first view, makes `dataStore()` return `WKWebsiteDataStoreCreateNonPersistentDataStore()` | changed | C++ |
| Cookies in memory | **WebKit's curl network session**, already: an ephemeral session's `CookieJarDB` is SQLite's `:memory:` (`NetworkStorageSessionCurl.cpp`) | no | C++ |
| No disk cache, no site data on disk | WebKit, already, for an ephemeral session | no | C++ |
| **The network process handed no `/Home`**, but `/Home/Downloads` | **The process launcher** (`ProcessLauncherKosmos.cpp`): the mount filter a web process already has, given to a private network process too, with the one folder added back | changed | C++ |
| Every list on, nothing allowed past | The WebKit Kit's rule lists (`adblock.md` B1, B2): in a private window all of them are attached, and the allowed sites are not read | changed | C++ |
| Third-party cookies refused | **`adblock.md` B3**, not built: built here, for every window, private first | from B3 | C++ |
| `Sec-GPC: 1`, `DNT: 1` | The WebKit Kit: two header fields on every request of a private page (`WKWebsitePolicies` custom headers) | new, small | C++ |
| Safari's user agent, a generic WebGL renderer, permissions refused | The WebKit Kit's page configuration, for a private view | new, small | C++ |
| The Deskbar's "JetSki - Private" and the mask on its icon | The window's title and its icon, as any window gives them (`ui.window{ title, icon }`) | no | - |

**Nothing here is a new kit.** Each piece is the WebKit Kit or JetSki
doing for a private window what it does for any other, with one switch.
**Does another application want this?** Mail's message pane is already an
ephemeral view in spirit - it loads no remote content by default - and
when it shows HTML with pictures held (`mailweb.md`) it can take
`webkit.private()` for the same reasons. The switch is in the kit for that
reason, not in JetSki.

### Why a process, and why `/Home` is not handed

A private window is **its own JetSki process**, started by `wm` as any
application is, with `--private`. So it has its own UI process, its own
network process and its own web processes. That gives three things almost
for free:

- **Separation by construction.** Its WebKit has one data store, the
  private one, and could not hand a page an ordinary window's cookies,
  because it does not have them.
- **Gone at close.** When the window closes, the process ends, and with it
  everything WebKit held in memory. Nothing has to remember to clean up.
- **Nothing written, because nothing can be.** Today the network process
  is handed every mount, because cookies, the cache and site data are
  files under `/Home/Settings/JetSki`. A private one keeps none of those on
  disk, so the launcher hands it what a web process gets - every mount but
  `/Home` - plus **`/Home/Downloads`**, where a download is written.
  WebKit's ephemeral session already keeps everything in memory; with
  `/Home` not there, a bug in it, or in our port, finds no place to write.
  **This is Kosmos's own answer**: other browsers promise not to write,
  and this one is not handed the place. **Answered in P1**: a namespace
  cannot hand one folder of a mount as authority. A mount's entry names a
  folder on its server (`storage_mount.root`), but the capability is the
  server's, and whoever holds it can name any path on it. So downloads go
  through the UI process: the network process writes a download into
  `/Temporary/JetSki`, in memory like the rest, and the WebKit Kit, in the
  UI process, moves it into `/Home/Downloads` once it is whole, four
  megabytes a pump, so a large one never holds the window
  (`webkit.cpp`, `downloadsMoved`). A private window closed while a download
  runs leaves the part in `/Temporary`, which is memory and empties at the
  next boot.
- **The authorities a person added** live in `/Home` too
  (`/Home/Settings/JetSki/Certificates`). The UI process reads them and
  hands a private network process a region holding them
  (`ProcessLauncherKosmos.cpp`, `certificatesRegion`), which curl reads in
  place of the folder.

The UI process - JetSki's Lua - keeps `/Home`, because a favorite, *Save
page as* and Settings are written there on purpose. What it must not write
- history, tabs, the tally - it skips when `J.private` is set. That is the
  one part that is a promise rather than a construction, so it is the part
  the suite watches most closely.

### Data: a region or a message

Nothing new crosses a process boundary. A private view's frames reach
JetSki's window as any view's do, in a shared region; `--private` is a word
on the launch; the data store's choice is made inside the kit.

### The busiest path: a request from a private page

```
page in a web process  ->  its network process (no /Home)
   rule lists: every list, nothing allowed past       (WebKit, compiled once)
   cookies: :memory: SQLite, third parties refused    (curl, B3)
   headers: + Sec-GPC: 1, DNT: 1
   -> the network
   <- the response: memory cache only, never the disk
```

The same path as an ordinary window's, with less in it: no disk cache to
look up and no cookie file to write a second later (patch 0032). **A
private page should be no slower** than an ordinary one, and in a page
heavy with trackers faster, every list being on. The suite measures that
against an ordinary window, on the same page.

### What is C and what is Lua

C++: the kit's `webkit.private()`, its headers and page configuration, the
launcher's mounts, and B3's cookie policy. Lua: JetSki's look, its menus,
and what it skips writing. Nothing new is a loop over bytes.

---

## Steps

- **P1. A private window that keeps nothing.** `jetski --private`; the kit's
  `webkit.private()` and the non-persistent data store; the network process
  launched without `/Home`; JetSki skipping history, tabs and the tally; the
  violet header, the mask and "JetSki - Private". **Test** (`x86-private`):
  a private window opens a local page that sets a cookie, local storage and
  an IndexedDB row, and is closed. Then `cookies.db`,
  `/Home/Settings/JetSki/Data`, `Cache`, `History` and `tabs` are byte for
  byte as before, and an ordinary window opened after it does not see the
  cookie. **Control**: the same page in an ordinary window, and the cookie
  is in `cookies.db`.
- **P2. Ways in.** *New private window*, Control-Shift-N, *Open link in a
  private window*, and the start page. **Test**: each opens a second
  JetSki process with `--private`, and the link's page is the one shown.
  **Built, 0.12.118** (`testing.md` 18.1035): the four above, a *JetSki
  Private* launcher, and the mask on the window's Deskbar button (a
  window's `badge`, through `wm`). The start page is made in JetSki and
  opened as a `data:` address.
- **P3. Tracking protection at its strongest.** Every list attached;
  third-party cookies refused (`adblock.md` B3, built here, for every
  window); `Sec-GPC` and `DNT`. **Test**: a local page that loads a
  "tracker" from a second host - blocked; a second host's cookie - not
  set; the request's headers, read by the test's server - both there.
  **Control**: an ordinary window with the tracker allowed, and it loads.
  **Built, 0.12.119** (`testing.md` 18.1036): curl's
  `ExclusivelyFromMainDocumentDomain` for every window, *Allow cross-site
  cookies* a site at a time from the shield, a private window allowing no
  site past either, and `Sec-GPC` and `DNT` from its ephemeral session
  (WebKit patch 0047). `navigator.globalPrivacyControl`, the header's
  script-side twin, is not there yet.
- **P4. A plainer fingerprint** (if decision 5 says so): the user agent,
  the WebGL renderer string, permissions refused. **Test**: a page reads
  `navigator.userAgent` and `WEBGL_debug_renderer_info` and posts them to
  the test's server.
- **P5. Tor, in a sandbox - only if Diego decides it** (decision 6).
  Alpine's `tor` in a Linux sandbox (`docs/linux.md`), its SOCKS port
  given to a private window's network process as curl's
  `socks5h://` proxy, so names are resolved by Tor as well. Its own design
  when, and if, it is chosen.

---

## Decisions, for Diego - a recommendation first in each

**Decided, 27 November 2026**: Diego, "agreed with all your
recommendations, build P1". So: a private window, its own process (1);
opened from JetSki's menu, Control-Shift-N, a link's right-click,
`jetski --private` and a *JetSki Private* launcher (2); two private windows,
two sessions (3); favorites, *Save page as*, downloads and Settings kept on
purpose (4); P3 and P4 (5); Tor not now, asked again after P4 (6).

1. **A private window, not private tabs in an ordinary window.**
   *Recommended*: a window - its own process, which is where every
   guarantee above comes from. The other way is one process holding both
   kinds, with the line between them kept by care.
2. **Where it is opened from.** *Recommended*: JetSki's menu,
   Control-Shift-N, a link's right-click and `jetski --private`, and **also
   a "JetSki Private" launcher** in the Kosmos menu and the launcher pad,
   since a private window is often wanted before JetSki is open. Or: only
   from inside JetSki.
3. **Two private windows: one session or two.** *Recommended*: two, one
   each - it falls out of one process a window, and a second private window
   is then a clean start (Safari's choice). Or: one shared session (Chrome
   and Firefox), which would need the private windows to live in one
   process.
4. **What a private window may keep on purpose.** *Recommended*: favorites,
   *Save page as*, downloads and Settings - each something a person does
   deliberately. Or: refuse favorites as well, as some browsers hide them.
5. **How far "anonymous" goes without Tor.** *Recommended*: P3 and P4 - the
   lists, third-party cookies, GPC and a common fingerprint - and say on
   the start page what that does not cover. Or: P3 only.
6. **Tor.** *Recommended*: **not now**, and asked again after P1-P4.
   Running Tor well takes a sandbox kept running and current, and it is
   slow by design. It is a decision of its own, about what Kosmos is for.
   Or: design P5 now.
