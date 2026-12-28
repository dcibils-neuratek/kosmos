# The mockups, checked against what was built

Diego, 15 December 2026: "We did a lot of mockups of apps like the chat
app (irc client) which is was never truly completed", "We need to review
those and others and make sure are finished as well".

On 15 December, about 120 mockups in `docs/` were read against the code,
the design documents' step lists and the suites in
`tools/suite_subjects.py`, at 0.12.386. Nothing was run for this list
except Chat, on the M700. Each entry says what the mockup shows that the
application does not have yet. When a piece is built, its line goes and
the design document says so.

**Sorting**: *Release 1* is what `release1.md` promises (the everyday
applications of its section 1, and its must-haves); *after* is agreed and
not in Release 1; *parked* is parked by a decision.

## Release 1: the everyday applications

### Chat (`irc.html`, `irc.md`)

- **Libera has banned the M700's address.** It answered `K-Lined`, then
  `Banned`, on 15 December. Why is not known; Libera says why to whoever
  writes to it from that address. *0.12.387*: `chatd` no longer asks a
  server that said it was banned until Connect is pressed, and a
  connection ended just after registering no longer starts the waits
  over, which is how it came to ask every few seconds.
- *Fixed in 0.12.387*: a folder in `/Home/Chat` without a `network` file
  (the M700's **Captures**) is no longer shown as a network.
- The window beside `irc.html`, 15 December: it matches, the header, the
  sidebar, the topic, the folded joins, the people by rank and the
  menus. What is not built is the home server's part, "On this network",
  the Certificate group and Add Channel..., with the home server.
- C5: `KOSMOS_HOST` in `chatd.lua` is still `irc.kosmos.example`, so the
  Kosmos network written at first start points nowhere. The rented
  machine and Ergo on it are Diego's part.
- The home server (S1-S3) is in Release 1 since 27 December.
- "On this network", the Studio row, the Certificate group and Add
  Channel... wait for the home server (S1-S3).
- ~~The window compared detail by detail~~: done in QEMU, 0.12.485. The
  conversation has the drawing's white ground, and a sidebar number counts
  unread lines where it counted mentions.

### Music (`player.html`, `player.md`)

- ~~The signal-path panel behind the bit-perfect badge~~ (0.12.405).
- ~~The column browser and Up Next; making and editing playlists, ratings
  (P8)~~ (0.12.394 to 0.12.397); several songs at once in 0.12.408.
- ~~The mini player, the Deskbar's buttons, media keys acting (P9)~~: built in 0.12.398.
- ~~The equaliser (P10b)~~: built in 0.12.399.
- ~~ReplayGain (P11)~~: built in 0.12.400.
- ~~Crossfade (P11)~~: built in 0.12.402. ~~Radio~~: built in 0.12.411. ~~Info~~: built in 0.12.412. Left,
  ~~the output chooser (P12)~~ (0.12.404), ~~the signal path~~ (0.12.405), ~~gapless across sample rates (P7)~~ (0.12.406),
  ~~`x86-player-exact` (P6)~~ (0.12.406).
- ~~An unlistable folder skipped without saying so; a missing path
  reported without its reason~~ (0.12.407).

### Photos (`photos.html`)

- ~~Rotate and Flip for a JPEG~~ (0.12.409) ~~and for a PNG~~ (0.12.413);
  ~~a WebP, offered as a copy with Save Copy~~
  (0.12.485: Rotate and Flip open the edit with the turn made).
- ~~Crop and straighten, Save Copy~~ (0.12.414). ~~Adjust with the live
  histogram~~ (0.12.416). ~~Zoom while adjusting~~ (0.12.485). Left of V4 to V8: Edit in
  Paint, which waits for Paint's Develop layer (P4). ~~Export..., and the camera's facts in a WebP copy~~ (0.12.417). ~~An edited copy opened again, Revert to Original, Save As
  Copy, Replace Original~~ (0.12.415).

### Write (`write.html`, `write.md`)

- ~~The sidebar's Pages and Outline switch~~ (0.12.418); ~~contents~~
  (0.12.424).
- ~~Links with Control-K~~ (0.12.419); ~~one's own styles~~ (0.12.420);
  ~~header and footer text~~ (0.12.421); ~~character styles~~ (0.12.422). R2 is done.
- ~~Footnotes~~ (0.12.425); ~~sections, columns~~ (0.12.426). R4 is done.
- ~~Opening plain text and Markdown; saving HTML, Markdown and text (R3).~~
  0.12.423.

### Mail (`mailrework.html`, `mailrework.md`)

- R1: the window onto the kit's views, the sidebar (0.12.453)
  and the header (0.12.454) done; the
  rest of `mail.lua` still draws itself. It
  changes nothing a person sees, so it comes after what they do see.
- ~~Mailboxes: New Folder..., Rename..., Move to Trash, Move To by a name;
  dropping on a mailbox never run in a guest.~~ (0.12.427)
- ~~Mail Settings' Reading, Rules and Notifications pages (R7).~~ (0.12.435)
- ~~Contacts~~ (0.12.431), but for a sender's picture and a .vcf with several
  cards; ~~the Plain Text and Styled choice~~ (0.12.430), ~~spelling~~ (0.12.428) (R8).
- ~~Pictures dropped into a styled message (N2), and styled signatures.~~ (0.12.489)

### Text Editor (`texteditor.html`)

- ~~Control-I for italic and its hint in Format; the Heading 1-3 hints.~~
- ~~A link opened with Control and a press.~~ (0.12.429, with spelling)

### JetSki (`webkit.html`, `padlock.html`, `adblock.html`, `jetskihistory.html`)

- ~~History's own list~~ (0.12.432); ~~Print~~ (0.12.436); ~~Page Source~~ (0.12.433); ~~site icons on the start page~~ (0.12.434).
- ~~The padlock's Connection and Cookies rows, Show the whole
  certificate..., Settings....~~ (0.12.440)
- ~~The blocker's Update now, Your own filters, a switch per list (B5); lists
  brought up to date (B6).~~ (0.12.441)
- ~~The blocker's Manage cookies, When JetSki closes, and third-party cookies
  as a choice (B5).~~ (0.12.446)

### Wi-Fi and Bluetooth (`wifi.html`, `bluetooth.html`)

- ~~The Wi-Fi page's Speed row.~~ (0.12.447)
- ~~Bluetooth's own icon, its This Machine card, an indicator; reconnect on
  wake; the passkey when pairing starts on the other side.~~ (0.12.447;
  `bluetooth.md`, *B7*, says how the last two ended.) The radios' real
  hardware is R1-3 and R1-4.

### Preferences and the first start (`login.html`, `prefsystem.html`, `keys.html`)

- The keyboard and time zone at a first start (R1-1). They were to be rows on
  the first-password sheet, which has not opened at a first start since
  4 December. Drawn on 26 December as a group on Welcome's first page
  (`welcome.html`, *Setting up a new machine*), for Diego to agree.
- ~~The lock's "Show notifications on the lock".~~ (0.12.448) "Require the
  password after sleep" waits for a machine that sleeps.
- ~~System's Name row (answer 1 of `prefsystem.md`).~~ (0.12.448)
- ~~The Keyboard page's try-it field showing a dead key waiting (K6).~~ (0.12.449)

### Drives and sticks (`drivesapp.html`, `drivewrite.html`)

- ~~Eject and the windows for writing sticks (R1-10).~~ (0.12.451). The greyed commands
  that change a partition are hidden until they are built.

## After Release 1, agreed

- **News**: only `feeds.lua` and `newsd`; the window (N3-N8) not built.
- **Weather**: `weatherd` and warnings (W5), the Bar indicator (W6), Air
  quality (W7).
- **Log View**: L1-L7, none built.
- **Search**: Q1-Q7; the launcher pad's Files and Folders with it.
- **The Open and Save panel**: O4-O10.
- **Disk Benchmark**'s window.
- **Transfer**: signing in with this computer's key (T2), copies shown
  again, FTP and SFTP servers in Tracker's Network.
- **Remote Screen**: the password kept in the keyring, Try again, the
  clipboard.
- **VPN**: Everything or Only these networks as a choice, Edit, "Your
  address to sites".
- **Maps**: Directions, Satellite, Transit, Share, Look around, Explore
  (some left out by decision in `maps.md`).
- **Screenshot**: Window Shadow, tooltips, rounded corners.
- **Tracker's list**: Added and Location columns, the column edge's
  pointer.
- **Backlog**: Export as Text..., Edit... and Add Picture... working.
- **Mixer**: choosing a format, the Input card, devices grouped.
- **Automations**: consent (A5) and scripts (A6); hidden in a release
  until A5.
- **Xavier**: asking aloud (X8, X9), doing after a yes (X10), light coding
  (X11).
- **Display modes**: D3 on the M700, D4-D8.
- **The IDE**: I1-I15 (`ide.md`); the tutorial's lessons 6 to 14.
- **The device playground** (roadmap 6b): none built.
- **Kosmos Cut**, **Video Call**: none built.
- **Magnet**'s tinted preview; **Passwords**' locked state.
- The HIG's three menus that must go: Pixel Kit's, Write's, Groove's.

## Parked by a decision

Sheets, Present, the screensaver, the installer, several people on one
machine, confining programs, Kosmos Paint's P4-P15, the media graph's
windows (G4-G8), the Screen Recorder's dot and time, Linux and Sandboxes,
the Android application, Windows, Astra A7-A10 and Liquid Glass LG7, the
window server's D4-D6, the host launcher's H7-H8, the math lab, SMB
writing, JetSki's P4, and all 3D work (Cafesa3D's lights, denoise and
depth of field; Flight).

## Documents found out of date

`irc.md` (C3, C4, C7 "not yet run"), `screens.md`, `weather.md`,
`transfer.md`, `sshclient.md`, `sharing.html`, `screenshot.md`,
`logview.md`, `backlog.md`, `news.md`, `present.md`'s header; in
`release1.md`, R1-10 "not agreed", K4 and K5 still left, and the Mail and
Text Editor lines of section 4; `roadmap.md`'s dock position "To build";
`ui.md` on the scale; `hig.md` on quick settings; `CLAUDE.md` on the
Screen Recorder; System Monitor's LLM page (dropped as S8, still asked
for in `release1.md` section 3).
