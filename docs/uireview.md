# The UI in plain words

A review of every window's labels, buttons, menus and layout, made on
1 December 2026 after Diego looked at the screenshots: "the AI language is
also present in the UI. the pills, the way the things are written". Every
app under `user/bin/apps/`, the shell, the UI kit and the installed
applications were read, alongside their screenshots in `book/images/apps/`.

Diego agreed to all of it the same day: "i agree with the suggestions so do
them". The rules are in `ui.md` §16.33. Line numbers are from 0.12.186.

## Rules

Eight rules, drawn from what kept recurring. They are in `docs/ui.md`
§16.33, and the kit enforces the ones it can.

1. **No pills for state.** A state is a coloured dot and one word
   ("● Running"), or plain text ("Driver: ahci"). A pill is only for
   something you can click. The kit gets one `ui.status` for this.
2. **No eyebrows.** No uppercase label above a title, and no card label
   that repeats its section's heading. Headings are sentence case. The kit
   stops calling `:upper()` on text it draws.
3. **No captions that explain how something works.** How a graph is
   binned, which firmware table a name came from, which boot flag changes
   a value, which command does the same: none of it goes on screen. A note
   under a setting is allowed only when the label alone would mislead, and
   it is a few words.
4. **Labels are words a person says.** "Uptime", "Dock size", "Top
   programs", "Portrait". Not "The dock's size", "Who holds the most",
   "Upright", "Across them". No leading "The", no ", now" after a live
   number, no abbreviations like `D.FDBK`.
5. **Say a fact once.** A count, a selection or an error appears in one
   place. Tiles, sidebar notes and filter chips do not all repeat it.
6. **Never cut a word.** Text that does not fit is shortened, wrapped to
   two lines, or left out with the full text in a tooltip. "CPU pa..." and
   "not mea..." never show.
7. **Commands have their standard names and one place.** New, Open…,
   Save, Save As…, Move to Trash, Get Info, Replace All. Title Case and `…`
   for anything that opens a window. Shortcuts sit beside menu items, never
   in button labels or status bars.
8. **Show only what works, and say what is missing in one line.** No
   disabled items for features not built. An empty state is a short title
   and one button ("No mail account" + Add Account…), never a shell command,
   a path or a roadmap reference. Measurements (fps, ms, MB/s, token rates)
   stay off screen except in the apps that are about them.

## The kit (every app inherits these)

| Where | Now | Suggested |
|---|---|---|
| `ui.lua:4357` `ui.fitted` | adds "..." even when two letters fit: "CPU pa...", a bare "..." | below ~4 characters return "" so the caller drops the text |
| `ui.lua:4249` `ui.header` sub | taglines and stats after the title, cut off: "Widgets the kit's voca…", "Processes 56 processes · 81 threads (4 in the kern…" | sub only for the open document or place; not drawn if it does not fit whole |
| `ui.lua:5388, 5413` `ui.meter_card` | `maker:upper()` above the model ("PROCESSOR", "QEMU") | maker in normal case on the model's line, or left out |
| `ui.lua:3099` list headings | `h.text:upper()` | sentence case, dim |
| `ui.lua:5511, 5584` `ui.cards` note and foot | invites a sentence under every row and at every page's foot | note capped to a few words; `foot` removed |
| no status widget | each app draws its own pill (`machine.lua:764`, `ide.lua:686`, `assistant.lua:508`, `scheduler.lua:85`) | `ui.status{ok=, text=}`: a dot and a word |
| `ui.lua:5100` | lane legend "empty = idle" | a swatch labelled "Idle" |
| `ui.lua:7650` | "no picture called X" / "PNG or JPEG, and it has to be one" | "Image not found" |
| `ui.lua:6387` | "Fit every column" | "Fit Columns" |

## The desktop

| Where | Now | Suggested |
|---|---|---|
| `deskbar.lua:1522` task buttons | ~30 buttons that read icon + "..." | icon only below ~60 px, title in the tooltip |
| `deskbar.lua:1512` | "Maps did not start" / "Maps, installing 42%" in a button | red mark or progress ring on the icon; text in the tooltip |
| `deskbar.lua:2226` dock tooltip | "Doom - click to install (12 MB)" | "Install Doom (12 MB)" |
| `deskbar.lua:972` | "Reload Menus" answers "12 sections, 87 items" | no count |
| `launchpad.lua:335` | "Every application, 53" above the grid, "All 53" in the sidebar | remove the line; "3 of 53" only while searching |
| `launchpad.lua:338` | "A to Z" / "Newest first" in dim text that looks like a control | remove |
| `launchpad.lua:264` | "Kosmos 0.12.186 · up 0:22" | "Kosmos 0.12.186" |
| `launchpad.lua:389` | "Nothing here is called that" | "No matches" |
| `launchgrid.lua:111` | "Recently used" / "Clear Recently used" | "Recent" / "Clear Recent" |
| `launchpad.lua:372` | tile names cut: "About This Mach…" | two lines, centred, before cutting |
| `machine.lua:4` | launchpad "About This Machine", window "This Machine", next to "About Kosmos" | "This Machine" in both |
| `adopt.lua:4` | "Adopt Test" listed for users | `-- kosmos: section none` |
| `indicators.lua:176, 167` | "Network's VPN page...", "Home  -  Connected" | "VPN Settings…", "Home" with a tick |
| `kosmosmenu.lua:86, 139` | "(nothing here)", "(no /Home/…)" | "Empty", disabled |
| desktop | the dock covers the bottom row of windows (`desktop-gallery.jpg`) | windows placed above the dock's height |

## Dialogs and notifications

| Where | Now | Suggested |
|---|---|---|
| `launchfail.lua:128` | "THE SYSTEM SAID" above the output | "Details", collapsed |
| `launchwhy.lua:105` | "The package server did not answer, so it could not be brought. When the server is running again, try once more." | "Couldn't reach the package server." + Try Again |
| `launchwhy.lua:116` | "It was made for another version of Kosmos, and has to be updated…" / "Write the stick again from this build, or boot the machine from the Mac." | "This app needs an update (12 MB)." + Update and Open |
| `launchwhy.lua:129` | "It stopped before it opened a window. The log has what it said last." / "The system did not say why." / "Show the log" | "It quit while starting." / "No reason given." / "Show Log" |
| `launchfail.lua:119, 203` | "asking the package server", "From the package server at 10.0.0.2. It opens when this is done." | "Connecting…", "Downloading… Doom opens when done." |
| `wm.lua:7722` | "Maps stopped answering" / "It was asked to close and did not, so it was ended." | "Maps was not responding" / "It was closed." |
| `wm/gamemode.lua:65, 75` | "Doom runs as every program does again." / "It comes before every other program while it is in front. Super+G turns it off." | "Game mode on" / "Super+G to turn off"; "Game mode off" |
| `notifications.lua:545, 561` | "Banners held; everything still kept here", "Nothing has been said" | "Banners hidden", "No notifications" |
| `wm/lock.lua:390–407, 243` | "The keyring is sealed again under the new one…", "Ask the password at start?", field "Again" | "Your saved passwords are kept.", "Ask for Password at Startup?", "Confirm Password" |
| `loading.lua:83, 94, 126` | "STARTING" eyebrow, "Opening with it", "left starting", foot "Each piece is ready when its first window is drawn." | no eyebrow, "Startup apps", "slow", no foot |
| `launcheredit.lua:173, 281` | notes "what the Deskbar and the desktop draw", "a Lua file, anywhere"; label "With"; "No picture of its own"; "saved - X starts Y, as yours in …" | no notes; "Arguments"; "Default"; "Saved" |
| `info.lua:191, 202, 207` | "Unpinned - the place is in the Trash", "for every .lua", "Nothing opens it" | "In the Trash", "Open .lua files with", "No app" |
| `filemenu.lua:60, 134, 174, 210` | "Delete" with hint "to the Trash"/"for good"; "Open" with "nothing opens it"; "Info on Photos" | "Move to Trash" / "Delete Permanently"; "Open" disabled; "Get Info" |
| `wm/keys.lua:347–484` Shortcuts | "Get the window in front out of the way", "The window in front on the left half", "A picture of the whole screen, into Captures", "End the desktop" | "Hide Window", "Snap Left", "Take Screenshot", "Quit Desktop" (and the rest as verbs) |

## System apps

### System Monitor

The screenshot that started this. Most of it is captions and eyebrows.

| Where | Now | Suggested |
|---|---|---|
| `sysmon.lua:116, 132` | foot "A column a second; the newest at the right." | remove; "60 s ago" and "now" under the graph's ends if needed |
| `sysmon/network.lua:192` | header "Since the machine star…" | "Up 13 min", in the page body |
| `sysmon.lua:215, 244` | sidebar "The machine", "Across them" | "Hardware"; Heat and power moves under it |
| `sysmon/overview.lua:226, 238, 245` | "not measured on this machine / QEMU's processor and others keep none / CPU pa... not mea..." | card "Heat and power", one dim line "No sensors"; cells only when they have a value |
| `overview.lua:114` | "MEMORY", "NETWORK", "DISKS" above each card's title | the kind is the title, the value under it |
| `overview.lua:410` | "THE BUSIEST PROGRAMS" | "Top programs" |
| `overview.lua:364, 371` | "reading · writing, now", "says nothing of its reading and writing" | columns "Read" / "Write"; "No data" |
| `drivelist.lua:250, 226` | a drive called "Memory" under the Memory page; "Internal dr..." | "RAM disk"; the drive's name |
| `overview.lua:174` | "4 processors · 742 switches a second" | "4 cores" |
| `sysmon/cpu.lua:556` | "Who ran, the last two seconds" / "a lane a core, a colour a band" | "Activity by core" with a legend |
| `cpu.lua:567` | "switches a second", "the keys' longest wait", "game mode" | "Context switches/s", "Input latency (max)", "Game mode" |
| `cpu.lua:339` etc. | "now, across all cores", "busy, now", "in, now" | "busy", "in", "read" |
| `heat.lua:119` | "Where it slows to cool (TjMax)", "What it may draw a burst (PL2)" | "Throttle at", "Burst limit (PL2)" |
| `memory.lua:165, 177, 193, 229` | "the rest spoken for", "The pools", "Who holds the most", "THE DRIVES' CACHES ANSWERED" | "Programs", "Kernel objects", "Top programs", "Disk cache hits" under "Other" |
| `gpu.lua:73, 253` | "Under QEMU there is no Intel GPU to watch." | "No supported GPU" |
| `disks.lua:248` | "A read takes", "Cache answered" | "Read latency", "Cache hits" |
| `sysmon.lua:374` ⋮ menu | "Show a graph a core", "Rates in bits a second" | "Graph per core", "Show bits/s" |

### This Machine

| Where | Now | Suggested |
|---|---|---|
| `machine.lua:784` | "PROCESSOR" on every card inside the PROCESSOR section | remove; the section says it |
| `machine.lua:764` | pills "Driven by Nebula", "Driven by virtio-blk", "Detected, no driver" | plain "Driver: ahci", left out when it repeats the device's name; undriven cards dimmed with "No driver" |
| `machine.lua:767` | pill "in use" | remove; the address line says it |
| `devices.lua:130` | "class 06 00 00" | the class's name ("Bridge"); hex in the Full report |
| `machine.lua:633, 640` | "QEMU" eyebrow; "pc-q35-11.1 · Kosmos 0.12.186, Nebula on x86-64 · named by SMBIOS 2.8 in the…" | one line "QEMU Standard PC (Q35 + ICH9, 2009)"; "pc-q35-11.1 · x86-64" |
| `machine.lua:650` | tiles "10 devices / 7 driven / 3 no driver" above "All / Driven / No driver" | counts inside the filter: "All 10 · Driven 7 · No driver 3"; no tiles |
| `machine.lua:563` | two look-alike segmented controls | keep "By kind / By connection"; the filter as above |
| `machine.lua:434, 502, 520` | Full report paragraphs: "Pools, because the kernel keeps its objects in no heap…", "A device with no driver is not a fault…" | facts only |
| `machine.lua:214, 248` | "the kernel runs at level 2", "Bytes a row … (%d x 4 is %d)" | "Exception level: EL2", "Stride: 7680 bytes" |
| `machine.lua:965` | "Drag to select, or Control-A for all. Control-C copies it." | a Copy button |

### Preferences

| Where | Now | Suggested |
|---|---|---|
| `settings.lua:201–243` | "The bar", "The dock", "The dock's transparency", "The dock's size" | a "Dock" heading with "Position", "Transparency", "Magnification", "Size" |
| `settings.lua:159, 219, 231, 243, 255` | notes that restate the label: "How much of what is behind shows through; its icons stay as they are" | removed |
| `settings.lua:300` | "Glass shows what is behind" / "…Costly on a slow machine" | "Blur behind menus and dock" / "Slower on old machines" |
| `settings.lua:344, 477, 483` | "or video=WxH at boot", "opt/kosmos/smp=N at boot narrows it", "The board keeps UTC" | removed |
| `settings.lua:458–465` | "How far the arrow goes for a move of a mouse, a TrackPoint or a touchpad" | removed; "Double-click the folder to test" |
| `settings.lua:504–523` | "Windows snap into halves, quarters and the whole room", "Round each, and between two" | "Snap windows to halves, quarters or full screen", "Gap" |
| `preferences.lua:1137, 1169, 1217` | "None: anyone at this keyboard has the desktop", "Argon2id, when a password is set" | "No password"; removed |

### Servers, Packages, Scheduler

| Where | Now | Suggested |
|---|---|---|
| `servers.lua:418` | "From the router, by DHCP"; "Who may connect" / "Others are turned away" | "DHCP"; "Access: This network only" |
| `servers.lua:497` | "The password crosses the network readable" + a long note | "Not encrypted. Use SSH where you can." |
| `servers.lua:780–834` | "The keyboard and the pointer; off, a viewer only looks", "Eight characters at most; none lets this network look" | "Allow control", "Up to 8 characters" |
| `servers.lua:968, 1082` | "Kept only as NTLMv2 needs it: its hash, never the words" | removed |
| Servers sidebar | "SSH SSH", "Telnet Telnet" | the on/off state instead of the repeated name |
| `packages.lua:373, 661` | "The package server did not answer: the boot names no package server (opt/kosmos…" | "No package server set." |
| `packages.lua:625, 289` | foot "pkg, at the prompt, does all of this too"; empty "KINDS" | removed; hidden when empty |
| `packages.lua:217` | "It depends on what is not installed, which is installed first - %s in all." | "Also installs: X, Y (12 MB in total)." |
| `scheduler.lua:83–97` | "…Chosen, it applies at once and at every start." twice; pills "round-robin", "in use"; "keys and the pointer, read the moment they come" | one line a card, a tick on the active one; band names "Keyboard, mouse", "Sound" |
| `scheduler.lua:249, 280` | "how long a thread runs before an equal gets the processor"; header "how Kosmos shares its 4 processors · Balanced" | "Time slice" with ends "Snappier" / "Throughput"; header "Balanced" |

### The others

| Where | Now | Suggested |
|---|---|---|
| `llmmon.lua:280–436` | "LOADED / WROTE / READING / FIRST WORD", "the last five minutes, gaps between answers included" | "Model", "Output", "Input", "Time to first token"; "Last 5 min" |
| `sysbench.lua:186, 116` | "measuring; the window still moves", "`score` measures the same, without a desktop" | "Running… 4 of 22" |
| `about.lua:143, 270, 199` | "Running:", "drag or use the arrows to read on" over the text, the column of principles | "Uptime:", no hint, a short description and a link to the book |
| `mixer.lua:334, 463` | "Mixed at %s, converted to %s here", "Test tone plays three seconds of A." | "Resampled 48 → 44.1 kHz"; removed |
| `connect.lua:166` | a paragraph under the field | placeholder "smb://server/share" |
| `automations.lua:235, 529` | "The button in %s, by its name - not a place on the screen.", "Through Mail's Outbox; maild sends it." | removed |
| `sandboxes.lua:690, 928` | "No sandboxes yet - + New sandbox makes one, or sandbox run alpine at the prompt"; "Outgoing only, through Kosmos's - a gateway at 10.0.3.2." | "No sandboxes" + New Sandbox; "Outgoing only" |
| `passwords.lua:166` | "This machine" / "Opened with the machine" | "Unlocked", or removed |

## Documents and work

### Tracker

| Where | Now | Suggested |
|---|---|---|
| `tracker.lua:3285, 257` | sidebar says "Files", the title says "Tracker" | one name |
| `tracker.lua:4130, 4627, 4079` | commands spread over three menus, "Empty Trash" twice, "New window" only in the sidebar's ≡, no "New Folder" | one "…" menu: New Window, New Folder, Open, Rename, Cut, Copy, Paste, Select All, Move to Trash, Empty Trash, Connect to Server…, Refresh |
| `tracker.lua:4132`, `filemenu.lua:149` | "Edit" with hint "Kosmos IDE" | "Open in IDE", "Edit Launcher…" |
| `tracker.lua:4079, 4084` | "as icons", "as list", "By name" | "Icons", "List", "Sort By ▸ Name / Size / Kind / Date Modified" |
| `filemenu.lua:76, 105` | "Pin to sidebar", "Extract" + "into stem" | "Add to Sidebar", "Extract Here" |
| `tracker.lua:1268` | "The same for every folder" / "This folder keeps its own" | "Use for All Folders" / "Only This Folder" |
| `tracker.lua:1429–1469` | server card: "Speaks", "Guests: this machine does not try them", "Calls itself", "Last said"; "Screen sharing · Remote Screen will open it" | "Address", "Name", "Error"; "Screen sharing only" |
| `tracker.lua:1595, 1599` | "Seen by their own announcements, as Finder sees them"; "A Mac shows here when its File Sharing or Screen Sharing is on" | "Nearby", "Added by Address"; "No computers found" + Connect to Server… |
| `tracker.lua:1314, 3808` | "letting X go", "X is let go" | "Disconnecting from X…", "Disconnected from X" |
| `tracker.lua:2635, 2636` | Quick Look: "Open with Text Editor", "… · ↑ ↓ the others · Space closes" | "Open", "3 of 12" |
| status lines `:2999, 2487, 726, 3578, 2182` | "nowhere back", "a query is not a folder to drop into", "rename takes one thing at a time", "nothing claims a ." | arrows disabled; "Can't move items into search results"; "Select one item to rename"; "No app opens .x files" |
| `tracker.lua:1205` | folder size "--" | empty |
| Home | Cache, Deskbar and Preferences beside the person's folders; both Photos and Pictures | system folders hidden; one Photos |
| `panel.lua:230, 238` | "a name, not a path - use the list to choose where"; "untitled", "empty" | "A name can't contain /"; "Untitled", "Empty folder" |

### Kosmos Write, Text Editor, PDF Viewer, Reader

| Where | Now | Suggested |
|---|---|---|
| `writer.lua:1885` | no New, Open… or Save As…; "Save as .write" sits under Export | a File menu: New, Open…, Open Recent, Save, Save As…; Export holds "PDF…" and "Word Document…" |
| `writer.lua:433, 835` | the file name twice | "1 page · 25 words" in the toolbar |
| `writer.lua:425, 666` | "Format" and "Document" buttons and "Text"/"Document" tabs open the same panel | one "Inspector" button |
| `writer.lua:416, 421, 414` | "Insert" menu repeating the toolbar; "Media" inserts only a picture; "Add Page" | "Picture"; "Page Break" |
| `writer.lua:518, 563` | "Upright" / "On its side"; "From the top" / "From the bottom" | "Portrait" / "Landscape"; "Header margin" / "Footer margin" |
| `writer.lua:1153, 1234, 1264` | ", 3 characters its faces lack"; "The kept copy - not saved"; "Leave the copy, and do not ask" | "3 characters missing from the font"; "Recovered – not saved"; "Restore" / "Discard" |
| `inspector.lua:237, 671` | "Height 40 mm, kept in proportion"; "Keep with the next paragraph" | "Height 40 mm" + a lock; "Keep with next" |
| `texteditor.lua:443, 131` | "Open...", "Save as..."; "Markdown · 34 words · saved" beside a Text/Markdown switch | "Open…", "Save", "Save As…"; "34 words", "Edited" only when it is |
| `findbar.lua:97, 115` | "All", "None" / "none" | "Replace All", "No results" |
| `pdfview.lua:1009, 960` | "File, Open... or Ctrl O, or a PDF from Tracker"; page box "-" "of 0" | "No document open" + Open…; page controls hidden |
| `pdfview.lua:194, 605, 902` | "The whole document, scrolled" / "One page at a time"; "this document has no text to find in - a scan, perhaps"; "No contents / This document has none" | "Continuous" / "Single Page"; "No searchable text"; "No table of contents" |
| `reader.lua:149, 158` | "the built-in page · 14 blocks, 29 lines"; a built-in page about how Reader draws | an empty state "Open a Markdown file"; and a question: fold Reader into Text Editor's Markdown view? |

### IDE, Terminal, Mail, Calculator, Clock

| Where | Now | Suggested |
|---|---|---|
| `ide.lua:682, 647, 637` | "not running" pill; status bar "F6 build  Ctrl Enter run  Ctrl F find…"; "C, built by TinyCC" | removed; removed; "C" |
| `ide.lua:744, 705` | "Kits and their calls" and "Keyboard Shortcuts" always disabled; Build has a gear icon | hidden; a hammer |
| `ide.lua:1182, 2850` | "the program is waiting for a line - type it, then Enter"; templates "Lua opens the window; C computes every pixel." | "Input…"; "Draws the Mandelbrot set" |
| `ide.lua:2832` | "project %s, %d files open" ("1 files") | not printed |
| `terminal.lua:123` | "Kosmos terminal. Type a program's name, or a file such as ./hello.lua; `help` lists the programs." | "Type help for a list of programs." |
| `neofetch.lua:401` | "threads 62/16368processes 35/4097…" runs together | spacing fixed, or the line dropped |
| `terminal.lua:250` | "…" menu has only text sizes | New Window, Copy, Paste, Clear, Text Size ▸ |
| `mail.lua:1817, 1867` | "Gmail, with an app password", "any server, by its address"; Google's server names shown | "Gmail", "IMAP", "POP"; server names only for IMAP/POP |
| `mail.lua:1314, 1366, 1501` | "No account yet" three times; "Add an account from the dots in the header" | one "No mail account" + Add Account… |
| `mail.lua:1422` | "LENA · GMAIL" | "Lena" |
| `mail.lua:869, 1654` | "3 pictures from the network not loaded, so its sender cannot see it was read"; "Written in HTML, shown as its text: this Kosmos has no browser engine" | "Pictures not loaded" + Load Pictures; "Shown as plain text" |
| `mailcompose.lua:610, 600` | "Not written: …", "Who is it to?" | "Couldn't send: …", "Add a recipient" |
| `calc.lua:188` | "⌫" draws as "?" | an icon, or "Del" |
| `clock.lua:42, 49` | title "clock", "a replicant lives here" | "Clock"; or moved to the demos |

### JetSki

| Where | Now | Suggested |
|---|---|---|
| `menu.lua:136–144` | "Print...", "Page source", "History" disabled | hidden until built; "Save Page As…", "Find…" |
| `menu.lua:39` | "A web page, complete - one file, with its pictures" | "Web Page, Complete (.mhtml)", "HTML Only" |
| `jetski.lua:1582, 2179` | status "loaded http://…", "refused host: … (curl's %d, OpenSSL's %d: …)" | nothing on success; "Can't reach example.com" |
| `jetski.lua:1037–1052, 1483` | "Encrypted, and its certificate checked out", "Nothing of it came from a network"; "Open anyway, in this tab" | "Connection is secure", "JetSki page"; "Continue Anyway" |
| `settings.lua:218–256` | "Off makes most sites plain or blank; for reading, or a page that misbehaves", "Each site's, cleared one at a time, comes next", "Kept out this month" | "Most sites need it"; removed; "Blocked this month" |
| `downloads.lua:85` | "Nothing downloaded yet. A file a page cannot show comes here." | "No downloads" |
| `stopped.lua:84` | the "What happened" box with page fault, address, `webkit.elf` | "This page stopped working" + Reload; details behind "Copy Details" |
| `startpage.lua:419, 425, 283` | "drag to change the order; x to remove; a name, to rename it"; "No favorites yet - the star in the address field keeps the page shown"; "Copy the address" | no hint; "No favorites"; "Copy Address" |

## Media and the rest

| Where | Now | Suggested |
|---|---|---|
| `linux.lua:517, 581` | "Alpine Linux, dbus-run-session epiphany · 30 fps, gap 33 ms, key 12 ms" | "Web browser" |
| `linux.lua:143–148, 457` | "Linux's disk" / "Its filesystem"; "Writing zeroes, so Linux never reads what was on the drive" | "Create disk" / "Format disk" / "Install Linux and browser"; "Formatting" |
| `assistant.lua:466, 582` | "no model" pill, the body and the foot all say it | "No model yet." + Get a Model… |
| `assistant.lua:528` | "Last answer 12.3 tokens a second · question read in 0.4 s · first word after 0.9 s · ran on 4 cores, AVX2" | nothing, or "12 words a second" |
| `assistant.lua:853, 909, 933` | "Settings · the LLM server's, for every application that asks"; "Vector loops" + notes on SSE2 and NEON; "Read questions" / "Write answers" | "Settings"; under Advanced; one "Use the GPU" |
| `assistant.lua:272, 504` | "Ask anything. The answer is written here as the model makes it, on this machine."; loading inside the field | "Ask anything."; progress line above the field |
| Xavier Models | "cut short", "Go on", "coming in", "here already" | "Incomplete", "Resume", "Downloading", "Downloaded" |
| `cafesa3d.lua:917` | "Add Shift A", "Render F12", "Keys ?" in buttons | "Add", "Render", "Keys" |
| `cafesa3d.lua:913, 3273` | disabled "Edit" mode; "Monkey", "Sun", "Camera" disabled in Add | hidden |
| `cafesa3d.lua:1439, 1453, 2111` | "User Perspective / Collection \| Cube / Sample 19/64 · Processor · 0 samples a second"; "Drag to turn · Shift-drag to move · scroll to come closer"; "Selected Cube" twice | "Rendering 19 of 64" while rendering; hint removed; "Edited · 7 objects · 2,062 triangles" |
| `cafesa3d.lua:1875–2015` | "RENDERER", "INTEGRATOR", "Final traces as Cycles does; Preview is Whitted's…", "Zenith", "The light from everywhere that is not a lamp: a sky." | "Render on", "Quality: Best / Fast", "Sky", no notes |
| `cafesa3d.lua:1518, 2598, 2716` | "OUTLINER", "Collection"; "THIS SCENE, BY EACH", "Denoise: not yet" | "Scene"; "Times"; removed |
| `groove/app.lua:406` | "DSP 0%", "KEY TO EAR 12 ms" | "CPU 0%" |
| `groove/presets.lua:60` | "D.TIME", "D.FDBK", "R.SIZE", "DUCK R" | "Delay time", "Feedback", "Room size", "Duck release" |
| `groove/app.lua:389–444` | "DEMOS: TECHNO HOUSE NEW", "EXPORT WAV", "MIDI", "DRM" / "SYN" tags, everything in capitals | "Demos ▾", "New" beside Save, "Export…", "Connect MIDI", sentence case |
| `groove/app.lua:517` | a column of key help always open | a "Keys" item in the More menu |
| `music.lua:583, 1565` | Songs/Albums/Artists in the header and the sidebar; the count three times | sidebar only; count in the foot |
| `music.lua:441` | "bit-perfect", "decoded, nothing changed after" | "FLAC 44.1 kHz / 16-bit" |
| `music.lua:706, 1275` | "this machine has no sound device" where the title goes; "Songs put there appear here by themselves: FLAC, ALAC, AAC…" | "No sound output" by the volume; "No music yet. Put songs in /Home/Music." |
| `video.lua:165, 183` | "Open a film, or start this with one: video /Home/magicword-clip.mp4"; "H.264 and AAC are being ported (roadmap 4e)." | "Open a film to watch it."; "Kosmos can't play this kind of video." |
| `video.lua:355, 450` | "On 10 s", "frame 12 of 900" | "Forward 10 s"; removed |
| `camera.lua:302, 177` | "YUY2, 17.8 MB a second, drawn by the driver"; "Most webcams are USB Video Class, which is what Kosmos drives." | removed; "Plug in a USB camera." |
| `maps.lua:604, 687, 708` | "The world, from OpenFreeMap"; "A place's Pin puts it here" | no sub; "No pinned places", "No saved places" |
| `fractal.lua:163, 267, 336` | "Kernel" toggle; "no Intel GPU" three times; "Each frame: one message, one paint" | "Show Code"; "No GPU found" once; removed |
| `paint.lua:139` | "smooth"/"hard", "a smooths", "c clears", "520 x 380, drag to draw" | "Smooth edges", a Clear button |
| `blocks.lua:246` | "arrows move and rotate, space drops, p pauses" | "Next", "Score", "Lines", "Level" |
| `cube3d.lua:108`, `solar/app.lua:466` | "0.4 ms a frame 117 fps 6/12 faces"; "gfx 4/10 auto 23ms", help open by default | off by default |
| `gallery.lua:91` | "The verb", "A tick", "Some words"; "the kit's vocabulary" | "Button", "Checkbox", "Text field" |
| `photo.lua:102, 188` | "that file is not a picture this can decode", "that is the desktop now" | "Can't open this picture", "Wallpaper set" |
| `hello-win.lua:55` | "The pixels are here, in this process: it draws them and hands them over…" | "Hello" |
| `Flight/flight.lua:1808, 2287` | "Imagery 10.0.2.2"; "Where in the world, and from where. Fly on goes on from here."; "Fly on" | credit hidden when unknown; no caption; "Resume" |
| Doom, Quake, SNES | a missing WAD, pak or ROM is only `print`ed | a small window: "Doom needs doom1.wad in /Home/Apps/Doom." |

## Bigger than wording

These change how a window is laid out. All eight were agreed; Reader
stayed an application of its own, with an empty state, until Release 1's
decisions folded it into Text Editor (point 7).

1. **Write gets a File menu** with New, Open…, Save, Save As….
2. **Tracker gets one menu** in place of three.
3. **Home hides the system's folders** (Cache, Deskbar, Preferences), and
   Pictures merges into Photos.
4. **This Machine loses its count tiles** and puts the counts in the filter.
5. **System Monitor's Heat and power card shrinks** to one line when there
   are no sensors.
6. **Windows open above the dock.**
7. **Reader folds into Text Editor's Markdown view**, or stays as it is.
   **Folds in**: decided with Release 1 on 1 December 2026 (`release1.md`
   question 13). **Preview took its place** on 27 December, in 0.12.477
   (`preview.md`).
8. **A missing game file opens a window** where today it only prints.

## Counted, 28 December 2026

Every row's old wording was searched for in the applications, the libraries and
the installed applications, and each match read. Of 170 rows, 100 had no trace
of it. In the other 70 it was an ordinary word used elsewhere, a layout row read
in the code, or a name kept for the log and for scripts, which no window shows.
Three things were left, done in 0.12.500: Cafesa3D's "Collection" heading, its
"Monkey" that did nothing, and labels ending in three full stops where the
others have "…". `tools/test_labels.lua` holds the
last. The windows were not all looked at again.

## Order

The kit first, because three of its changes (`ui.fitted`, `ui.status`, no
`:upper()`) fix half the screenshots in every app at once. Then System
Monitor and This Machine, then the dialogs and the desktop, then app by
app. Each app is one revision and its suite.
