<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Packages, redrawn

Diego, 2 December 2026: "the packages app looks outdated based on our
current UI and UX improvements". The mockup is `docs/packages-redesign.html`,
with the window as built beside the new one at the top. This page says what
is outdated, what changes and why, and what stays. It changes the window
only. Built in 0.12.201 (`testing.md` 18.1105).

What I measured it against:

- `docs/uireview.md`, the eight rules agreed on 1 December (`ui.md` §16.33).
  Its Packages rows were applied in 0.12.187, so what is left below is
  mostly layout and states rather than single strings.
- Bluetooth (`docs/bluetooth.html`, `user/bin/apps/bluetooth.lua`, built in
  0.12.196): sections with a heading and a count, 48-pixel rows in a rounded
  list, a dot and a word for a state, a `···` menu on a row, questions in a
  sheet.
- Wi-Fi (`docs/wifi.html`) for the sheet and for an error said in plain
  words; the Log Viewer (`docs/logview.html`, drawn today) for the search
  field in the header and the empty states; Preferences
  (`docs/preferences.html`) for facts as rows in a card.
- The kit as it is now: `ui.status` (`ui.lua:5473`), `ui.sheet` (4194),
  `ui.sidebar` (3274), `ui.list` (5825), `ui.cards` (5650), `ui.field`
  (2590), and `gc:install_mark` (544), the arrow and ring the dock, the
  launcher pad and the menu draw for a package (P6).

## What is outdated

Line numbers are `user/bin/apps/packages.lua` at 0.12.198.

1. **A bug on screen.** `packages.lua:385` reads `"Connecting'+E+'"`, so
   the list shows those exact characters while the index loads. It came in
   with 0.12.187's wording pass. It is a one-line fix and does not need to
   wait for any of this.
2. **Its own drawing where the kit has a piece.** The buttons in the list
   (`:428-431`) and in the details (`:509-518`) are drawn by hand with
   `fill_round` and `frame_round`, the sidebar is drawn by hand
   (`:312-336`), and so are the questions (`:520-543`). Bluetooth uses
   `ui.button`, `ui.switch` and `ui.sheet`.
3. **Letters on coloured squares** (`:363-373`, `KIND_COLOUR`). Every
   package that is an application has an icon in the index (`icon doom`)
   and Kosmos has had its own icons since 0.12.183.
4. **The same count in three places** (rule 5). The sidebar has a count on
   every item (`:328-331`), Update All carries the number of updates
   (`:670`), and the foot says "15 packages · 10 installed, 3 with updates"
   (`:629`).
5. **The foot** (`:624-642`). Besides the counts, it shows the server's
   address and "looked 14 s ago", redrawn four times a second (`:633`,
   `:688`); rules 3 and 8. On its right it shows `pkg`'s last line as is
   (`:191`, `:198`): "flight - 0.12.188 -> 0.12.198 in /Home/Apps/Flight,
   6.3 s" when it worked, and while it works the raw report line, `progress
   33554432 79603342`.
6. **No progress.** A row (`:421`) and the details (`:554`) say
   "Working…" for as long as it takes, though `pkg` already writes
   `progress GOT OF` into the report for the dock's ring
   (`user/lib/packages.lua:645-647`, `:772-781`). `follow()` (`:177-200`)
   never reads it. Update All shows "Working…" on every row with an update
   at once (`:417`), with nothing to say which one is coming in.
7. **An error lands in the foot**, far from the package, in `pkg`'s words
   ("quake3 - not installed: baseq3/pak0.pk3 is not what was made: its
   SHA-256 differs"), with no way to try again. Rule 8 wants one short line
   and one button.
8. **Offline is an empty window** (`:382-386`). One line of text, no Try
   Again (Check Again is in the `···` menu, `:263`), and nothing installed
   is shown, although Remove asks nothing of the server and
   `packages.all_installed` (`user/lib/packages.lua:561`) has the list on
   the disk.
9. **Every row carries versions and raw names** (`:406-411`): "57 KB ·
   0.12.198 · depends on webkit", "0.12.188 installed, 0.12.198 here". The
   version matters only when there is an update, and `webkit` is a
   package's name where its title, WebKit, is what a person reads.
10. **The sidebar mixes states with kinds** (`:280`, `:293-310`): All,
    Installed, Updates, Not installed, then a "Kinds" group of raw kinds
    capitalised (`:306`), so "Application", "Sandbox", "System", in the
    index's order.
11. **Questions inside the details column** (`:203-240`, `:520-543`), with
    buttons "Install 2" and "Remove 2" (`:218`, `:234`) where the button
    should say what it does.
12. **The details' facts** (`:559-569`): "Needs" shows the manifest's
    words (`tiles audio`), "Depends on" and "Needed by" show names, and
    every empty one says "Nothing", so Quake III shows "Nothing" three
    times. "Installed" puts a path after the version. The kind under the
    title is the raw word, "game" (`:499`). "Update to 0.12.198" puts a
    version in a button (`:549`).
13. **Rows of 74 pixels in a window fixed at three columns of 200, the
    rest and 340** (`:37-40`). Bluetooth's rows are 48 in a rounded list.
14. **No search**, though `docs/packages.html` drew one and the index
    grows with each port.

## What the redesign changes

| Change | Follows |
|---|---|
| All is three sections: Updates, Installed, Not installed, each with its count in its heading, in a rounded list of 48-pixel rows | Bluetooth's My devices and Nearby; rule 5 |
| Update All moves onto the Updates heading and loses its count; the section is gone when there is nothing to update, and Installed says "Up to date" | rule 5; rule 8 |
| The sidebar is kinds only, in plural words, with no counts: All, Games, Emulators, Applications, System, Developer, Sandboxes | rules 4 and 5 |
| Each package's own icon; a package not installed carries `gc:install_mark`'s blue arrow, as in the dock | the P6 marker; 0.12.183's icons |
| An installed row shows only its `···` (Open, Show in Tracker, Remove…); an update shows its download size and Update; one not installed its size and Install | Bluetooth's row menu; rule 5 |
| The second line of a row is the package's about line only, wrapped to two lines; versions only in the details | rule 6; rule 5 |
| A state is `ui.status`: Installed, Update available, Not installed, Not updated | rule 1 |
| The details' facts are rows in a card, by title and in words: Version, or Installed and Available; Download; On disk; Location; Uses (Network, Sound, Map tiles); Requires, with that package's state; Required by. A row with nothing in it is left out | Preferences' cards; rules 4 and 8 |
| Install with something to bring, and Remove, ask in a `ui.sheet`: "Install JetSki?" with Install Both, "Remove Media?" with Remove 3 Packages. Remove… gets its `…` | Bluetooth's and Wi-Fi's sheets; rule 7 |
| Progress in the row: "33 MB of 80 MB" and a bar while it downloads, "Installing…" while the files are checked and moved, the ring on its icon. Update All shows which package is coming in, which are done and which wait, and "Updating 2 of 3" on the heading. All of it comes from the report's `progress` lines, the plan's order and each zip's size | the dock's ring (P6); rule 5 |
| An error on the package it belongs to: "Not updated" and Try Again on the row; in the details, what happened and what it means, with `pkg`'s words under Show Details, closed | `uireview.md`'s `launchfail` and `launchwhy` rows; rule 8 |
| Offline: "Couldn't reach the package server." and Try Again in one line over the installed packages, read from `/Home/Packages`, with Remove working. No server named: "No package server" over the same list, with no button | rule 8; `launchwhy.lua`'s row in `uireview.md` |
| The foot goes. Check Again becomes Check for Updates in the `···` menu | rules 3, 5 and 7 |
| A search field in the header, over names and about lines | the Log Viewer's header |
| 980 by 640, sidebar 172, details 300 | the rows are shorter, so the list needs less width |

## What stays the same

It is the same application on the same pieces, as `docs/packages.md` lists
them:

- **`packages.lua`, the library** (`/Kosmos/Libraries/packages.lua`): the
  index parsed, `installed`, `current`, `plan`, `needed_by`, and
  `all_installed` for the offline list. The window gains no logic of its
  own about installing.
- **`pkg` in a process of its own**, started through the window manager's
  `launch` with `--report`, and never waited for. The window reads the
  report on its own clock, as now; it reads one more kind of line from it.
- **`http.lua`** for the index, in a coroutine stepped between passes, so
  nothing on the desktop waits on the server.
- **`zip.lua`, the Crypto Kit's SHA-256, `sys.protostamp`** and
  `/Home/Packages/<name>`, all through the library and `pkg`, untouched.
- **`tools/packages.py`** and **`tools/packages_serve.py`** on the Mac.
- **The UI kit**, with more of it used: `ui.header`, `ui.sidebar`,
  `ui.list`, `ui.cards`, `ui.status`, `ui.sheet`, `ui.button`, `ui.field`
  and `gc:install_mark`. Nothing new in the kit.
- `--tell`, `--from`, and what the window prints for `x86-install`'s
  harness. The places it prints (buttons, rows) move, so the harness's
  clicks move with them.

## Questions for Diego

**Agreed on 2 December** - "packages app new design is perfect" - with
every answer below as recommended.

1. **Sections in All, and the sidebar by kind only?** The state filters
   (Installed, Updates, Not installed) become the sections of All.
   *Recommended: yes.* It is how Bluetooth reads, and it puts each count
   in one place.
2. **Kosmos's own parts in the list.** WebKit, Media, NTFS and LLM on
   Vulkan have no program and sit beside Doom. *Recommended: keep them in
   All and under System.* They are real downloads with real sizes, and the
   sheet names them anyway when something needs one.
3. **Open, for a package with a program**, in the details and the row's
   menu. *Recommended: yes.* After installing, opening is the next thing a
   person does.
4. **Plain error words.** The window should not read `pkg`'s English to
   choose a sentence. *Recommended: `pkg` writes one word before `done
   failed` in its report (`failed damaged`, `failed unreachable`, `failed
   other-version`, `failed space`), and the window has one sentence for
   each, with `pkg`'s own line under Show Details.* That is a small change
   to `packages.lua`, outside the window, and the one place this redesign
   needs more than the window.
5. **Update All after a failure.** `pkg` stops at the first package that
   fails (`user/lib/packages.lua:797`, `break`), so one damaged download
   leaves the rest not updated. *Recommended: for `update`, go on with
   every package that does not depend on the one that failed, and say at
   the end which were not updated.* `install` keeps stopping, since a
   dependency that failed means the package after it cannot work.
6. **Cancel while downloading.** `pkg` cannot be stopped halfway now.
   *Recommended: not now.* Rule 8 keeps the button off until it works.
7. **Search.** *Recommended: yes*, over titles and about lines. Fifteen
   packages today, and each port adds one.
8. **The about lines are data, and some need the same review.** Flight
   and JSC have none (the row shows their kind). "The image Video and the
   media applications play in" and "The language model server's forward
   pass on the GPU" read as notes. *Recommended: rewrite them in the
   applications' headers and in `tools/packages.py` in the same revision,
   by rule 4.*
9. **Size.** 980 by 640, from 1080 by 640, rows of 48 from 74.
   *Recommended: yes.* It still follows the window's edges when made
   larger, as 0.12.189 made it.
10. **No server at all.** On a stranger's machine (Release 1, R1-9) there
    is no button to offer, so the window says "No package server" over
    what is installed. *Recommended: as drawn, until R1-9 gives every
    Kosmos a server by default.*
