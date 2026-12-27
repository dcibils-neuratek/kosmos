# Cut, copy and paste, everywhere

Diego, 29 November 2026: "why ctrl c an ctrl v dont copy and past in
kosmos?", then "cut copy and paste shpuld be universal in kosmos", "every
app should support it". Agreed the same day, as daily driver (2), *the
clipboard, made universal* (`roadmap.md`). This document is the plan, and
the decisions at its end are Diego's to make. The diagram is
`docs/clipboard-architecture.png`, drawn from
`docs/clipboard-architecture.html`. There is no mockup, because this is not
a new application. The only new thing on screen is a short notice, and it
is described in words under *Feature set*.

**In short.** Control-C and Control-V already reach every window: the
window manager turns them into a *copy* or a *paste* and posts that to the
window in front. The UI kit hands it to whatever has the focus. **Only two
widgets answer it**: the one-line field and the code editor. Three
libraries answer it as well: the Text Editor's page, Write's editor and
Mail's composer. Outside those, the keystroke arrives and nothing happens.
The Terminal cannot select anything at all. A file copied in Tracker cannot
be pasted on the desktop, because Tracker keeps its own private clipboard
in each window. Whatever does get copied is cut off at 1900 bytes, because
the text travels inside a message.

The plan has four parts:

- **The clipboard redone**: no cap, and three kinds of thing it can hold -
  text, a picture, files. The bytes go in a region, and only control goes
  in a message.
- **The UI kit gives every window the Edit items** and a selection on every
  text view and list.
- **Every window answers**, even one with nothing to give: it says so
  instead of staying silent.
- **A suite and a static check** that fail when an application answers
  nothing.

Of the 71 applications, **8 answer today, 15 answer in part and 48 answer
nothing** (*The inventory*). 26 of those 48 have nothing to give - the
games, the demos and the system's own strips - and the kit's notice is all
they need.

---

## What exists, read from the code

- **The clipboard is one string in the window manager.** It lives in
  `user/bin/programs/wm.lua`, in the block that starts *The clipboard.*:
  `handlers.clip_put` keeps the first `CLIP_MAX = 1900` bytes of
  `req.text`, and `handlers.clip_get` returns them. The client side is in
  `user/lib/wmproto.lua`. `wmproto.copy(text)` cuts the text to
  `wmproto.CLIP_MAX = 1900` *before* sending it, because `MSG_BYTES` is 2048
  and a message too large to serialise raises in the caller. It returns how
  many bytes were taken and how many were dropped. `wmproto.paste()`
  returns the text. Both files argue that a copy is one-shot, so a message
  is the right shape and the cap is "the honest edge of it". That argument
  is answered under *A region, for a copy that happens once*.
- **The keys are the window manager's.** `EDIT_BINDINGS` in `wm.lua` maps
  Control-A, C, X and V to `selectall`, `copy`, `cut` and `paste`.
  `user/lib/wm/keys.lua` posts `{ type = <kind> }` to the focused window,
  after the Control-W prefix has had its turn. Control-W Q ends the
  desktop. Control-W C sends a literal Control-C through, "which nothing
  needs yet". **Since `keys.md` K5** (14 December 2026) the keys reach the
  window as keys and the kit makes the intent (`window:key_in`); the
  prefix is gone, and Super+Control+Q ends the desktop.
- **The kit routes the intent.** In `user/lib/ui.lua`, the window's run
  loop sees an event named in `EDITS` and calls `window:dispatch_edit`.
  That calls `:edit(kind)` on the focused widget and falls back to the
  window's `on_edit`. Only two widgets have an `edit` method. `ui.field`
  copies the selection, or the whole field when nothing is selected. It
  refuses a `secret` field, and on paste it keeps only the first line.
  `ui.editor` copies the selection, and shrinks the highlight to what fit
  when the cap cut the copy. A `read_only` editor refuses paste and cut.
  Both stand on `textbuf.lua`, which already holds the lines, the caret and
  the selection for the field, the editor and `docview.lua`.
- **Three libraries answer it themselves.** `docview.lua` (the Text
  Editor's page, and Mail's composer through it), `textedit.lua`
  (`ed:edit(kind)`, which Write reaches through `sink:edit` in `writer.lua`)
  and `mailcompose.lua`. The Text Editor also writes its own right-click
  Cut, Copy, Paste and Select all (`page:on_context` in `texteditor.lua`),
  which is a copy the kit should own.
- **Two applications handle it in their own loops.** `pdfview.lua` handles
  `copy` and `selectall` events with a selection of its own
  (`act.copy`). It also prints the first 80 characters of what was copied
  to the system log, so the log keeps what the clipboard held - a finding,
  fixed in C6. `jetski.lua`'s right-click offers *Copy link*, *Copy image
  address* and *Copy* of the page's selection, all through
  `wmproto.copy`. Control-C and Control-V do not reach the page, because
  JetSki has no `on_edit`.
- **JetSki's WebKit pasteboard is an empty stub (Until 0.12.468.)**
  `runtime/ports/webkit/Source/WebCore/platform/kosmos/PasteboardKosmos.cpp`
  holds nothing and says so: `hasData` is false and every `write` is
  dropped. `EditorKosmos.cpp`'s `writeSelectionToPasteboard` and
  `pasteWithPasteboard` are empty too. `docs/w7.md` lists "copy and paste
  through the window manager's clipboard" as still owed.
- **Tracker has a clipboard of its own.** In `tracker.lua`, `clipboard`
  is a local list of paths. Its Cut and Copy are reached only from the
  right-click menu (`filemenu.lua`). Control-C on a file does nothing,
  because `ui.columns` has no `edit` and Tracker has no `on_edit`. The
  Desktop is Tracker in backdrop mode (`desktop.lua`) - another process
  with another such local - so a file copied in a window cannot be pasted
  on the desktop.
- **The Terminal answers nothing.** `terminal.lua` draws its scrollback
  with a `ui.view`, so there is no anchor and no selection. Its typed line
  takes keys in `on_key` and has no `on_edit`, so a paste is dropped. Its
  console server answers `POLL` with "no Control-C", so nothing in it has
  ever been interrupted. `roadmap.md`'s *Selection in the terminal* says the
  honest fix is to lift selection out of `ui.editor` rather than write it
  twice. `docs/shortcuts.md` already promises that "Control C stops it" in
  the Terminal, and that the Terminal's own keys are Control-Shift. Neither
  is built.
- **Control-Shift with a letter reaches an application.** `hal/keys.c`
  sends it as CSI u, `ESC [ 99 ; 6 u` for Control-Shift-C. That has been
  true since 7 October, for the IDE's Find in Project. So either answer to
  the Terminal's question under *Control-C in the Terminal* can be built.
- **Drag and drop already has kinds.** `handlers.drag` in `wm.lua` carries
  `kind` and a string `payload`. Tracker drags `"files"` as paths joined by
  newlines (`tracker.lua`, `ui.drag`). The clipboard uses the same
  vocabulary, so a dragged thing and a copied thing are one shape.
- **Off the machine**: `vncd.lua` reads RFB's ClientCutText, refuses one
  over a megabyte and throws the rest away ("not used yet"). It never sends
  ServerCutText. `docs/linux.md` lists "Copy and paste text between Linux
  and Kosmos" for L5. The sandbox monitor has no virtio-console: `vmm` has
  block, fs, input, net and gpu devices only. `docs/screens.md` (Remote
  Screen) lists "the clipboard both ways" as after its first version.
- **22 application files never call `win:run()`.** One of them, the
  Desktop, only starts Tracker. The other 21 run their own loop on
  `wmproto.poll`, among them Paint, Camera, Maps, Groove, Linux, Solar
  System, Quake, the eight GL demos (through `gldemo.lua`), Flight and
  Quake III. None of them calls `dispatch_edit`, so a fix that lives only
  in the kit misses all 21.
  That is why the window manager learns what a window gives from its
  header (*Every window answers*).

---

## Feature set

What "every app" means, concretely:

1. **Control-C, X, V and A work in every window**, and so do the Edit
   items. Every window has **Cut, Copy, Paste and Select All**:
   - in Astra's dots menu, under a separator;
   - in Pewter's menu bar, as an **Edit** menu between the application's
     first menu and its second;
   - on a right click on any text, any list row and any picture.

   The kit writes them once, from one list. Each item is greyed when it
   cannot act: Copy and Cut with nothing selected, Paste when the clipboard
   holds nothing this window takes. A window never writes them by hand.
   The Text Editor's own copy goes.
2. **Text where there is text.** Every field, every editor and every
   read-only text pane selects with the pointer: a drag, a double click
   for a word, a triple click for a line, Shift-click to extend. Every one
   copies what is selected. This covers About, Reader, Log Viewer, Get
   Info, Xavier's answers, Mail's message, the errors in *Did Not Start*,
   System Benchmark's numbers and the PDF Viewer. Where there is a caret,
   Paste goes in at the caret.
3. **The selection in a list.** A row of a list, a table or a tree copies
   as its text: a table's columns separated by tabs, one row a line, so it
   pastes into Sheets later and into a Text Editor now. Examples: a
   process in System Monitor, a package in Packages, a notification, a
   message's sender and subject in Mail, a track's *Artist - Title* in
   Music. An application can say better: Music's track also carries its
   file (*Files*), and Mail's message its address.
4. **A picture in a picture.** Copy in the Photo Viewer, Paint, Camera
   (the frame shown), the Video Player (the frame shown), Cafesa3D's
   rendered view and Maps' view copies pixels. Paste in Paint puts a
   picture in as a selection to place. Paste in Mail's composer and in
   Write puts it in the text. The screenshot keys are unchanged
   (Super-Shift-3 still saves into Captures).
5. **Files in Tracker and on the desktop.** Cut, Copy and Paste of files go
   through the desktop's clipboard rather than Tracker's private one. A
   file copied in one Tracker window pastes in another, on the desktop,
   into Mail's composer (as an attachment) and into Open and Save. Pasted
   into a text field, it pastes its path.
6. **Numbers in the Calculator.** Copy copies the display. Paste reads a
   number, or a sum such as `12*7`, and presses its keys.
7. **What an application holds of its own**, through the same keys:
   - Cafesa3D's objects (Copy, then Paste places a duplicate - the scene's
     own text form, with a plain-text description beside it);
   - Automations' steps, as their sentence and their own form;
   - Groove's clip, in its own form, later;
   - Maps' place, as its name and coordinates.

   One kind, `text/plain`, always comes with anything an application holds
   of its own, so the thing pastes somewhere.
8. **The Terminal selects and pastes** (step C4). A drag selects the
   scrollback. Copy copies it. Paste puts text into the typed line, and
   never runs it by its newlines (decision 4). Control-C copies when there
   is a selection and interrupts the program when there is none
   (decision 3).
9. **JetSki's pages copy and paste.** Control-C copies the page's
   selection, Control-V pastes into a form, and a page's own Copy button
   (`document.execCommand("copy")`, the clipboard API) reaches the desktop's
   clipboard. A page reads the clipboard only on a paste a person made, as
   WebKit already requires.
10. **A window with nothing to give says so.** Control-C in Doom or the
    Clock makes a small notice appear for a second and a half, near the
    top of the window and in the look's own colours: *Nothing to copy
    here*. The same notice says *Nothing selected* when Copy finds no
    selection, and *Doom does not take text* when a paste has nowhere to
    go. The Edit items are greyed in the same cases, so the menu said it
    before the key did. Silence is never an answer (decision 2).
11. **No size limit.** A selection of a 40 MB log copies whole. The only
    bound is the machine's memory. A copy that cannot get pages is refused
    and the notice says so: *Not enough memory to copy 40 MB*.
12. **Between this machine and others**, as later steps:
    - text both ways with a VNC viewer connected to `vncd`;
    - with Remote Screen when it is built;
    - with the Linux sandbox's Wayland desktop;
    - and, last, with the Mac running QEMU's window (C10).
13. **Multi-line text pasted into a one-line field** comes in with each
    line break turned into a space, with the ends trimmed (decision 5).
    Today the field keeps only the first line.

---

## The inventory

Every file in `user/bin/apps/*.lua` and `user/installed/*/*.lua` with
`-- kosmos: application` - 71 of them - and what a person would copy from
each and paste into it.

**A** means it answers today. **P** means it answers in part, mostly
through its fields. **N** means it answers nothing. Where it says *notice*,
that application has nothing to give, and the kit's or the window manager's
*Nothing to copy here* is the whole of its work.

### Text a person types (7: A 3, P 2, N 2)

| Application | Copy from it, paste into it | Today | Missing |
|---|---|---|---|
| Text Editor (`texteditor`) | text | **A** - `docview`, and a right-click menu written by hand | the cap; its hand-made menu replaced by the kit's |
| Kosmos Write (`writer`) | text, later a picture | **A** - `textedit` via `sink:edit` | the cap; a picture pasted (C6); rich text is Part 3 |
| Kosmos IDE (`ide`) | code; a file's path from the tree | **A** - `ui.editor` and fields | the cap; a path from the tree (`ui.tree`) |
| Mail (`mail`) | a message's text, an address; text, a picture and files into the composer | **P** - the composer answers (`mailcompose.lua`) | the list and the reading pane answer nothing; files as attachments (C5), pictures inline (C6) |
| Xavier (`assistant`) | an answer; a question pasted in | **P** - its fields | the conversation has no selection (C3) |
| Terminal (`terminal`) | scrollback; text into the typed line | **N** | everything (C4) |
| Calculator (`calc`) | the display; a number or a sum pasted in | **A** (0.12.467) | - |

### Forms - windows made of fields (11: A 3, P 8)

| Application | Copy from it, paste into it | Today | Missing |
|---|---|---|---|
| Connect to Server (`connect`) | an address, a name | **A** - three `ui.field`s | the Edit items (C2) |
| Launcher Editor (`launcheredit`) | a program, its arguments | **A** - fields | the Edit items |
| Launcher (`launchpad`) | what was typed | **A** - its field | the Edit items |
| Automations (`automations`) | a step | **P** - eight fields | a step from the list (C7) |
| Passwords (`passwords`) | a user name, a password | **A** (0.12.467) - and a `secret` field still refuses copy | - |
| Network (`network`) | this machine's address, a VPN's key | **P** - fields | the addresses are labels with no selection (C3) |
| Servers (`servers`) | an address, a port | **P** - fields | the list's rows (C2) |
| Sandboxes (`sandboxes`) | a sandbox's address | **P** - fields | the cards' words |
| Preferences (`preferences`) | a name typed | **P** - its field | labels (C3) |
| Shortcuts (`shortcuts`) | a key's words | **P** - its search field | a row, as "Super+T - Open a Terminal" (C2) |
| Widget Gallery (`gallery`) | anything, to show it works | **P** - field | its list (C2) |

### Text to read (11: A 2, P 1, N 8)

| Application | Copy from it | Today | Missing |
|---|---|---|---|
| About This Machine (`machine`) | the report | **A** - a read-only `ui.editor` | the cap |
| PDF Viewer (`pdfview`) | the selection | **A** - its own selection and loop | the cap; the copied text no longer printed to the log (C6) |
| JetSki (`jetski`) | the page's selection, a link; text into forms | **A** (0.12.468) | a picture out of a page and into one |
| About Kosmos (`about`) | the version, a licence | **N** - `ui.text` has no selection | C3 |
| Reader (`reader`) | a manual's text | **N** | C3 |
| Log Viewer (`logview`) | lines of the log | **N** - draws its own `ui.view` | C3; the second most wanted after the Terminal |
| Get Info (`info`) | a path, a size | **N** | C3 |
| Did Not Start (`launchfail`) | the error | **N** | C3 - the one text a person wants to paste somewhere |
| LLM Monitor (`llmmon`) | a model's name, numbers | **N** | C3 |
| System Benchmark (`sysbench`) | the report | **A** (0.12.467) | - |
| Window Latency (`wmlatency`) | its numbers | **N** - own loop | the numbers (C7) |

### Lists (9: P 3, N 6)

| Application | Copy from it, paste into it | Today | Missing |
|---|---|---|---|
| Tracker (`tracker`) | files; files pasted into a folder | **P** - fields; files through the right click only, held in a local of its own | Control-C, X and V on files; the desktop's clipboard (C5) |
| Desktop (`desktop`, Tracker in backdrop mode) | files | **P** - as Tracker, with *another* private clipboard | the same (C5) |
| Music (`music`) | a track (its words and its file) | **P** - its search field | rows (C2), files (C5) |
| Packages (`packages`) | a package's name | **N** | rows (C2) |
| System Monitor (`sysmon`) | a process, a number | **N** | rows, numbers (C2, C3) |
| Scheduler (`scheduler`) | a thread's row | **N** | rows (C2) |
| Drives (`drives`) | a drive's name, its size | **N** | rows (C2) |
| Notifications (`notifications`) | a notification's words | **N** | C3 |
| Sound Mixer (`mixer`) | - | **N** | *notice* |

### Pictures and screens (8: P 1, N 7)

| Application | Copy from it, paste into it | Today | Missing |
|---|---|---|---|
| Cafesa3D (`cafesa3d`) | an object; the rendered picture; its script | **A** (0.12.467) | an object into another window |
| Paint (`paint`) | the canvas or a part of it; a picture pasted in | **A** - whole, and pasted as a layer (0.12.464) | a part of it, with selections (`photoedit.md`) |
| Photo Viewer (`photo`) | the picture | **A** | - |
| Camera (`camera`) | the frame shown | **A** (0.12.465) | - |
| Video Player (`video`) | the frame shown | **A** (0.12.465) | - |
| Maps (`maps`) | a place, the view as a picture | **A** (0.12.467) | - |
| Groove (`groove`) | a clip, in its own form | **N** - own loop | later; *notice* until then |
| Linux (`linux`) | text both ways with Linux | **A** (0.12.471) | - |

### Games and demos (17: N 17, all *notice*)

Doom, Quake, Quake III Arena, Super Nintendo, Flight, Falling Blocks, 3D
Cube, Plasma, Solar System, and the eight GL demos (Bounce, Cube, Gears,
Mech, Morph 3D, Spin, Teapot, Textures). A game has nothing to copy, and a
game takes Control-C as a key - so these declare `nothing`, and the window
manager answers for them without posting an intent the game would have to
ignore (decision 6 says whether a game that asks for raw keys gets
Control-C as a key instead).

### The system's own windows (8: N 8, all *notice*)

The Deskbar, Pewter's menu bar, Desktops (`chooser`), Clock, Shut Down
(`power`), and the development windows Adopt Test, Stuck Window and Hello
Window. The Deskbar and the menu bar never have the focus long enough to be
asked, but they declare `nothing` all the same so that the static check
holds for every file.

### Totals

| Kind | Apps | A | P | N | *notice* only |
|---|---|---|---|---|---|
| Text a person types | 7 | 3 | 2 | 2 | 0 |
| Forms | 11 | 3 | 8 | 0 | 0 |
| Text to read | 11 | 2 | 1 | 8 | 0 |
| Lists | 9 | 0 | 3 | 6 | 1 |
| Pictures and screens | 8 | 0 | 1 | 7 | 0 (Groove's for now) |
| Games and demos | 17 | 0 | 0 | 17 | 17 |
| The system's own | 8 | 0 | 0 | 8 | 8 |
| **All** | **71** | **8** | **15** | **48** | **26** |

So **63 need work**. 26 of them need only a header line and the notice
that comes with C2. The other 37 get most of what they need from the kit:

- C2 gives every list its rows, and the Edit items;
- C3 gives every read-only text a selection;
- C5 and C6 cover the 13 that hold files or pictures;
- C7 is about ten applications' own answers.

Even the 8 that answer today pick up the cap's removal, the Edit items and
the notice.

---

## The architecture

### At a glance

```
 every window (Lua, the UI kit)                         Terminal   JetSki (UI process)
   Edit items, ui.selection on text and lists,            |            |  WebKit's Pasteboard
   the notice; `-- kosmos: copies/pastes` in the header   |            |  through the UI process
        |  wmproto.copy{ kind, bytes } + a region cap      |            |
        |  wmproto.paste(kind)  -> a region of its size     |            |
        v                                                  v            v
 +------------------------------ the window manager (wm.lua) ------------------------------+
 |  the clipboard: per kind, a region of its own, its size, who copied it, a serial         |
 |  the keys: Control-A/C/X/V -> an intent, or the notice for a window that gives nothing   |
 |  `clipboard` event to every window when it changes (kinds and sizes, never bytes)        |
 |  a pulse to a program that watches (vncd)                                                |
 +------------------------------------------------------------------------------------------+
        |  sys.region_copy: copier's region -> wm's, wm's -> paster's   (C, never Lua bytes)
        v
   Nebula: regions, capabilities, pulses
                                    vncd (RFB cut text)    Linux window <-> vmm's virtio-console
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The clipboard's state | **the window manager**, as now (`wm.lua`, *The clipboard.*) - per kind a region, its size, a serial | changed |
| The bytes | **a region per kind**, held by the window manager; filled and emptied with `sys.region_copy` | changed (was a Lua string) |
| The client door | **`wmproto.copy` and `wmproto.paste`** - the one module that knows the window manager's messages (`ui.md` 16.11) - and two new ones, `wmproto.copy_kinds` and `wmproto.paste_into`, for a picture or files | grows |
| Regions | `regions.lua` (`make`, `free`) | there |
| The Edit items, the notice, greying | **the UI kit**: one list of four items, put into the dots menu, the right-click menu and Pewter's Edit menu (`ui.menu_controls` publishes them for Automations too) | new in a kit that has a door |
| Selection with the pointer | **`ui.selection`**, lifted out of `ui.editor` over `textbuf.lua` - press, drag, word, line, Shift-click, the highlight - used by `ui.editor`, `ui.text`, the Terminal and every read-only pane | **new, one copy** |
| Rows as text | **`ui.list`, `ui.columns`, `ui.tree`, `ui.cards`** gain `edit`: the selected rows' words, tab-separated | changed |
| What a window gives | **its header**: `-- kosmos: copies text picture files` / `-- kosmos: copies nothing`, and `pastes ...`, read by `filetypes.lua`'s header reader, the one that already reads `needs` and `opens` | new header words |
| A picture | gfx's own 32-bit `0xAARRGGBB`, packed, with its width and height - `gfx.wrap` takes it as `wmproto.screen` does; PNG only at the edges (JetSki, Linux, VNC) through the image kits already there | new kind |
| Files | paths joined by newlines, the drag's `"files"` payload (`handlers.drag`), and a cut flag | new kind |
| The Terminal's selection and paste | `terminal.lua` on `ui.selection`; the interrupt through the console's `POLL` | changed |
| JetSki's pasteboard | `PasteboardKosmos.cpp`, `EditorKosmos.cpp`, through WebKit2's pasteboard strategy to the UI process, which uses `wmproto` | changed |
| VNC | `vncd.lua`: ClientCutText into the clipboard, ServerCutText out | changed |
| Linux | a **virtio-console** port in `vmm` (new device), its bytes through a region the Linux window relays; a small guest script on `wl-paste --watch` and `wl-copy` | new device |
| The suite | `tools/run_clipboard.py`, on the display harness | new |
| The static check | `tools/clipcheck.py`, beside `tools/luaglobals.py` in the host's `lua.ok` | new |

### A region, for a copy that happens once

*Control by message, data by shared memory* says that **a stream** of data
never travels in a message. A copy is not a stream: it happens because a
person asked. So `wm.lua`'s comment is right that the rule, as written,
allows a message. What it does not say is what the message costs. **The cap
is the cost.** `MSG_BYTES` is 2048, so a message-shaped clipboard is a
clipboard of 1900 bytes, for ever - one paragraph of a log, half a page of
code. `CLAUDE.md` and Diego both say no hard limits anywhere
(19 September: "make sure we don't have caps"). A cap that comes from the
transport's shape rather than the machine's size is the kind they mean.

The other ways out are worse:

- **Chunking** the text across many messages makes a protocol with partial
  states. The window manager would have to hold half a copy while the
  copier sends the rest, and a copier that dies halfway leaves it there.
- **Raising `MSG_BYTES`** moves the cap and makes every message on the
  system bigger.

**A region has neither problem**: one message says "this region, this many
bytes, of this kind", and the size is what the machine can give.

And the audio server's lesson applies even to something one-shot. When a
copy is a Lua string, the bytes pass through the interpreter on both sides:
a Lua string in the copier, the serialiser, a Lua string in the window
manager, and a Lua string in the paster. For 40 MB that is the collector in
three processes, one of which is the window manager, on the frame path.
With a region, **the window manager never holds the bytes in Lua at all.**
It holds a capability and a number, which is what `wm.lua`'s comment already
says it wants ("the window manager holds the bytes and stays ignorant of
them"). A picture never becomes a string anywhere.

**One path, for every size.** A short copy could still go as a message,
and it would save a page. It would also mean the region path runs only for
large copies and is tested by almost nothing. *An operation with one caller
is untested* (`CLAUDE.md`): a 12-byte copy takes the same path as a
40 MB one, so every copy in every suite tests the path that matters.

### Who holds what, and the handshake

The window manager owns one region for each kind the clipboard holds. A
copy hands it a region **to copy from**, never to keep. If it kept the
copier's region, two processes would hold the same writable bytes, and the
copier could change the clipboard after the copy. The window manager copies
the bytes into a region of its own, which nobody else can reach.

```
copy    the copier:  r = regions.make(n); fill r (C, or sys.region_write)
                     fs.send(wm, { type = "clip_put", kinds = {...} }, r.cap)
        wm:          a region of n bytes of its own; sys.region_copy(its, 0, r.cap, 0, n)
                     the copier's cap released; serial + 1
                     a `clipboard` event to every window, a pulse to each watcher
        the copier:  regions.free(r)

paste   the paster:  { kind, bytes } = fs.send(wm, { type = "clip_size", kind = k })
                     r = regions.make(bytes)
                     fs.send(wm, { type = "clip_get", kind = k }, r.cap)
        wm:          sys.region_copy(r.cap, 0, its, 0, bytes)
        the paster:  reads r (gfx.wrap for a picture; a string for text it puts in a textbuf)
```

That is `wmproto.screen` and `wmproto.watch`'s handshake: the size first,
then the region is made to fit it, then it is handed over. Several kinds in
one copy - text and a picture, files and their paths as text - are one
region laid out as a short table of contents: `kinds` gives each kind's
offset and length, so one copy is still one message and one region.

**Lua, still, where Lua is the consumer.** A widget that pastes text into a
`textbuf` ends up with a Lua string, because a `textbuf`'s lines *are* Lua
strings. That bound is the paster's own memory, not a protocol's. A
`textbuf` with 40 MB of lines is a problem of the editor's, not the
clipboard's. A picture is pixels in a region from end to end. A list of
files is a string of paths.

**What `wmproto` keeps.** `wmproto.copy(text)` and `wmproto.paste()` keep
their names and their meaning - text in, text out - and every caller today
keeps working. The first returns `bytes, 0` from now on, so `ui.editor`'s
shrinking highlight becomes code nothing reaches, and it is deleted in C1.
The new doors are for the other kinds:

- `wmproto.copy_kinds{ text = ..., picture = surface, files = paths }`
- `wmproto.paste_into(kind)`, which returns a region for a picture.

### The clipboard changed: an event, and a pulse for those that are not windows

Greying Paste needs each window to know whether the clipboard holds
something it takes, without asking on every repaint. *Nothing on the
desktop waits on a server*, and *a window draws what it has already heard*.

**For windows, the window manager already holds the queue.** It posts
`{ type = "clipboard", kinds = "text picture", serial = n }` into every
window's events, as it posts `changed` for a folder that pulsed
(`pulses.md` P4). That costs one small table per window per copy, and no
kernel pulse at all, because the window manager *is* the one that changed
it. The event carries the kinds and their sizes, never a byte: a window
learns that it could paste, not what.

**For a process that is not a window** - `vncd`, which must send
ServerCutText when the clipboard changes - the shape is `pulses.md`'s own.
It asks the window manager for a code (`clip_watch`, as `watch_code` is
for folders), and the window manager pulses it, never waiting. The process
then asks for the text on its own time. The Linux window is a window and
gets the event.

### Who may read it

**Today any process with `/Running/wm` can call `clip_get` at any moment**,
and every application is handed `/Running/wm`. So a program sitting in the
background can read a password the moment it is copied. *What you were not
handed, you cannot reach* (`CLAUDE.md`, *Secure*) suggests a tighter rule
(decision 8):

- **A window reads the clipboard only on a paste a person made.** The
  window manager answers `clip_get` only from the focused window, and only
  within a second of the window manager posting it a `paste` intent or the
  pointer pressing in it (the kit's Paste item). That is WebKit's
  user-activation rule, made system-wide.
- **A program declares `kosmos: needs clipboard`** to read it otherwise -
  `vncd` - and is told about changes by the pulse
  above. That is the same consent shape as `needs audio` and `needs
  desktop`.
- **Writing needs no such gate**, but it is refused from a window that is
  not focused and has had no input for a second, so a background program
  cannot replace what you copied.

### Every window answers: the header, the kit and the window manager

The kit answers for the 50 applications on `win:run()` (the Desktop
counted, since it is Tracker). The window manager answers, using what
their header says, for the 21 that run their own loop. One rule covers both:

- **Each application says what it gives and takes, in its header**:
  `-- kosmos: copies text files` and `-- kosmos: pastes text files`, or
  `-- kosmos: copies nothing`. The header is read by the header reader
  that already reads `needs`, `opens` and `section` (`filetypes.lua`),
  and the window manager reads it when it launches the window.
- **A window that copies nothing is never sent the intent.** The window
  manager shows the notice itself, and passes the key to the window as a
  key when the window asked for raw keys (decision 6). Since K5 a kit
  window with a loop of its own whose keys are all its own - the Linux and
  Windows screens, the Super Nintendo - says `win.takes_keys`, and the kit
  leaves its Control keys alone. Doom, the GL demos
  and Solar System need one header line and nothing else.
- **A window on the kit answers every intent**: `dispatch_edit` ends in
  the notice when neither the focused widget nor `on_edit` took it. So
  *Nothing selected* in Tracker with nothing chosen, and *Calculator does
  not take pictures*, cost no application a line.
- **A window with its own loop that copies something** handles the four
  event types itself, as `pdfview.lua` does today. It reaches the notice
  through `ui.notice(win, text)`, the kit's function, painted with
  `ui.paint_view` into a direct window's surface.

**The notice** is the kit's. It is a rounded plate the window's width less
48, in the look's `theme.sunken` and `theme.text`, 12 px under the header,
for 1.5 s, painted on the press. *Instant feedback*: it says it at the
moment of the key, from what the window already knows, and never waits.
The window manager draws the same plate for a `copies nothing` window. The
window manager owns every pixel, and it is the only one that knows.

### A selection on every text: `ui.selection`, one copy

`textbuf.lua` already holds the *model* of a selection - two carets, the
anchor and the cursor - for the field, the editor and `docview`. What
`ui.editor` has and nothing else has is the *pointer half*:

- a press turned into `(line, byte)` through the monospace cell;
- a drag extending it;
- the second press for a word and the third for a line;
- the highlight painted under the glyphs;
- copy and select-all.

The roadmap's *Selection in the terminal* says to lift that out rather
than write it a second time, and that is the plan. **`ui.selection`** is a
small object over a `textbuf` and a *place-from-point* function:

- `ui.editor` gives it monospace cells, as now;
- `ui.text`, `ui.wrapped` and a read-only pane give it the wrapped lines'
  measured runs (`gfx.width`);
- the Terminal gives it its scrollback's runs.

The editor becomes the first user of the lifted code, unchanged in
behaviour and held to its own tests (`tools/test_textbuf.lua` and the
display harness's editor phase). The read-only views are the second user.

Two more selections stay where they are, and say why in their files:

- **Write's** (`textedit.lua`) is rich text over `pageset`, and its places
  are a paragraph and an offset in a run of styles. It shares the four
  verbs, not the geometry.
- **The PDF Viewer's** selects runs of a page that `pdf` laid out, not
  lines of text.

Both answer `edit(kind)` exactly as now. There are three selections
because there are three kinds of text, not two copies of one.

**As built (C3, 0.12.280).** `ui.selection` in `ui.lua` is that object, and
it is used in three ways:

- **Over a `textbuf`**, `ui.selection(buf)`: the editor. Its press and drag
  went into `sel:press` and `sel:drag` and nothing else changed; the
  second press for a word is the editor's rule, and a third for a line is
  not built.
- **Over lines a view hands it**, `sel:set(lines, joins)`: `ui.text`,
  Reader and the Log Viewer, which already had their text as lines.
  `joins[n]` says what a wrapped line's end was - a space where a
  paragraph was broken to fit, nothing where a log line was cut at the
  width - so a copied paragraph is one line again. A press is turned into
  a place by `ui.column_at`, which measures (the faces are proportional).
- **Over what a view drew**, `sel:begin()` and `sel:put(...)` in place of
  `g:text`, then `sel:pointer` for the mouse: Get Info, Did Not Start,
  About's facts, the Notifications history, Xavier's conversation, and
  every `ui.cards` - whose labels draw through the cards' selection and
  pass the pointer to them (`passes`), so Network's addresses, Preferences
  and every settings card select. A piece shortened to fit says what it
  stands for (`whole`), and a selection touching it copies that: Get
  Info's path copies whole. Two pieces on one row join with a tab.

The highlight is the caret's own two colours, `ring` behind `sunken`,
drawn over the text: the editor's *a selection is a widened cursor*, so no
look needed a new colour. A drag where the pointer dragged the text before
- `ui.text`, the Log Viewer - now selects; the wheel, the arrows, the page
keys and the scroll bar still scroll, and a drag past the edge scrolls a
line on the way. The Log Viewer holds still while something is selected,
as it does when scrolled up.

### Rows

`ui.list`, `ui.columns`, `ui.tree` and `ui.cards` gain the `edit` method:

- **Copy** copies the selected rows' words, a line a row, the columns
  separated by tabs, in the order shown.
- **Select All** selects every row, where the list allows more than one.
- **Paste** and **Cut** go to the window's `on_edit`, because only the
  application knows what a row pasted into its list would mean. Tracker
  knows; System Monitor does not.

A list whose rows are files - Tracker, the desktop, Music, Open and Save -
gives the application a `rows_copied` hook. The application adds the
`files` kind beside the text.

### Control-C in the Terminal

Control-C has two meanings at a prompt - copy, and stop the program - and
Kosmos's keys already gave it to copy everywhere (`ui.md` 16.11). Two
answers are in use elsewhere:

- **Windows Terminal's**: Control-C copies when there is a selection and
  interrupts when there is none, and the copy clears the selection, so the
  next Control-C interrupts. Control-V pastes. A person who never thinks
  about it gets what they meant both times.
- **GNOME Terminal's and Konsole's**: Control-Shift-C copies and
  Control-Shift-V pastes, always, and Control-C is always the interrupt.
  This is predictable, but a person who pressed Control-C to copy gets a
  stopped program instead.

Recommended (decision 3): **Windows Terminal's**, with Control-Shift-C and
Control-Shift-V working as well, always - they reach the window as CSI u
(`hal/keys.c`), and `shortcuts.md` already says the Terminal's own keys are
Control-Shift.

The Terminal answers the `copy` intent itself, in its `on_edit`. With a
selection, it copies. Without one, it answers the console's `POLL` with
"Control-C" set. That is the interrupt the shell's rework reads through
`ns.interrupted` (`docs/shell.md`). **Control-A, in the Terminal only, is the line editor's start of
line** (readline's, which `docs/shell.md`'s editor binds). Select All is
Control-Shift-A and the menu.

### Pasting text where a line ends

- **A one-line field**: line breaks become spaces, and runs of whitespace
  at either end are trimmed. That is Chrome's address bar, and it is better
  than the first line alone, which loses an address that wrapped (decision
  5).
- **The Terminal's typed line**: the text goes in whole, its line breaks
  shown as lines of the typed command, and **nothing runs until Return** -
  zsh's and bash's bracketed paste. The shell's parser already takes a
  multi-line list (`docs/shell.md`). A pasted `rm -r /Home` followed by a
  newline does not run because of the newline (decision 4).
- **A secret field** takes a paste (a password from Passwords), and never
  gives a copy, as now.

### JetSki: the pasteboard joined

WebKit2's web process never reaches the clipboard itself, and it should
not: in Kosmos the web process is not handed `/Running/wm`, and a private
window's network process is not handed `/Home` (`private.md`). WebKit2
already solves this for every port. The web process's `Pasteboard` goes
through the platform pasteboard strategy to the UI process, which holds
the real pasteboard.

So:

- `PasteboardKosmos.cpp` implements `Pasteboard` on that strategy, for
  plain text, URLs and, later, images as PNG.
- `EditorKosmos.cpp`'s `writeSelectionToPasteboard` and
  `pasteWithPasteboard` fill and read it, as GTK's and WPE's do.
- The UI process is JetSki's window, so **the pasteboard meets `wmproto`
  in `jetski.lua`'s process**, the one that is handed `/Running/wm`.
- JetSki gains an `on_edit` that hands the four intents to the focused
  page (`web.edit(kind)`) when the address field does not have the focus.

The clipboard API's reads (`navigator.clipboard.readText`, a paste
event's data) are allowed by WebKit only during a user gesture, and the
user gesture is the person's paste. That is the same rule the window
manager keeps (*Who may read it*).

### Off the machine

- **VNC** (`vncd.lua`). ClientCutText becomes a `clip_put` of text. It is
  Latin-1 in RFB 3.8, so it is converted to UTF-8, and the megabyte bound
  goes, since the region takes it. ServerCutText is sent when the pulse
  says the clipboard changed, as text, from the viewer's own connection.
  `vncd` declares `needs clipboard`. Remote Screen
  (`docs/screens.md`), when it is built, does the other side the same way.
- **The Linux sandbox.** A Wayland compositor's clipboard (`cage`'s) is
  reached from inside the guest by `wl-paste --watch` and `wl-copy`
  (Alpine's `wl-clipboard`). There is no virtio-console in `vmm` today, so
  a small one is the new piece: one port, one queue each way, its bytes
  through the Linux window's existing region.

  *As built in 0.12.471*: `cage` has no data-control protocol, so
  `wl-paste --watch` is refused there, and nothing in Linux can watch its
  clipboard. `wl-copy` and `wl-paste` still work, by taking the keyboard
  for a moment. So the window asks when a person acts: Kosmos's text goes
  in when Ctrl V, Shift Insert or the right button is pressed in Linux, and
  the press waits until it is there; Linux's comes out just after its copy
  keys, or after a choice in its menu. The Linux window therefore needs no
  `needs clipboard`, and the clipboard's ordinary rule holds for it.

  The guest's first-run script installs `wl-clipboard` and a ten-line
  script that copies each change out and each Kosmos clipboard in, framed
  as a length and the text. The Linux window relays between that ring and
  `wmproto`, so `vmm` never talks to the window manager. Text first;
  pictures are what `docs/linux.md` already leaves out.
- **QEMU's window on the Mac.** QEMU has a clipboard of its own for a
  guest: the `qemu-vdagent` character device with `clipboard=on`, on a
  virtio-serial port named `com.redhat.spice.0`, which QEMU's display
  joins to the host's pasteboard. Reaching it means three things in
  Kosmos:
  - a virtio-serial (virtio-console with multiple ports) driver;
  - the SPICE agent's clipboard messages (grab, request, data, release);
  - a small process between them and the window manager.

  That is a driver and a protocol for a convenience under QEMU only - the
  machines Diego uses do not run in QEMU. Recommended (decision 9): later,
  after everything else, and checked against QEMU's source before it is
  designed further.

### What is C and what is Lua

- **C**: every byte moved - `sys.region_copy` in the window manager,
  `sys.region_write` and `sys.region_read` where Lua hands text in and
  out, `gfx.wrap` and the blit for a picture, the PNG coding at the edges
  (the image kits that exist), JetSki's pasteboard, `vmm`'s
  virtio-console.
- **Lua**: the window manager's clipboard state (capabilities and
  numbers), the kit's Edit items, `ui.selection`, the notice, every
  application's answer, `vncd`'s two messages, the Linux window's relay.

Nothing here is a loop over bytes in Lua. Turning line breaks into spaces
for a field is `gsub` over what the person is pasting into one line, and
that is bounded by what one line can show.

### Data: a region or a message

- **The bytes always go in a region**: text, a picture, files, every size,
  one path.
- **Messages carry control only**: `clip_put` with its kinds and lengths,
  `clip_size`, `clip_get`, the `clipboard` event (kinds and sizes), the
  pulse to a watcher, and the four intents.

### The busiest path: pasting 40 MB of log into the Text Editor

```
 Log Viewer: Select All, Copy
   -> ui.selection: the selected range                        a few comparisons
   -> regions.make(40 MB); sys.region_write the log's lines   one pass, C
   -> clip_put + cap; wm: its region, sys.region_copy         one memcpy, ~10 ms on the M700
   -> clipboard event to each window                          a table each
 Text Editor: Control-V
   -> clip_size, regions.make, clip_get + cap; sys.region_copy  one memcpy
   -> sys.region_read into one string; textbuf:replace         the time is here
```

**Where the time goes**: the transfer is two memcpys of the size, which is
milliseconds even at 40 MB. The real cost is the `textbuf` taking the
string apart into lines, in Lua, once - and that is the editor's paste,
which a typed 40 MB would cost too. A picture's paste has no Lua step at
all: the region is wrapped as a surface and blitted. The window manager's
part is the same for 12 bytes and 40 MB - one region allocated, one copy,
one event per window - and none of it is in the composing pass.

---

## The permanent test

### A suite: `tools/run_clipboard.py` (`x86-clipboard`)

One boot under the display harness, as `tools/run_gallery.py` boots and
opens windows (`wm deskbar,<names>`, `tile`). It drives a window the way
`tools/run_controls.py` does: Telnet, a program typed and run, and
`/Running/<name>` found by its title. The keys are pressed through QEMU's
own input (`Guest.sendkey`, `run_screenshot.py`), so the real path is tested:
Control-C on the keyboard turned into the intent, not the intent faked.

1. **Every application answers.** The suite lists `/Kosmos/Apps`,
   skipping the ones that need an argument to open (Get Info, Did Not
   Start) and opening those with one. For each, it launches it, raises it,
   presses Control-A, Control-C, Control-X and Control-V, and reads the
   window manager's one line per intent from the log:
   `wm: edit copy -> Doom: nothing` or `... -> Text Editor: done`.
   **Silence fails**, and so does an answer that contradicts the
   application's header. That is about 71 windows at under a second each,
   split in two halves that run side by side, inside the budget.
2. **What answers is what was given.** In about a dozen seeded cases, the
   copied thing is held to its source:
   - the Text Editor on a known file: Select All, Copy, and `wmproto.paste`
     over Telnet equals the file's bytes;
   - **one megabyte** of it, against the old 1900;
   - a Log Viewer line;
   - a Tracker file copied in a window and pasted on the desktop, landing
     in the folder;
   - a picture copied in the Photo Viewer and pasted into Paint, its
     pixels compared;
   - the Calculator's display;
   - a Terminal selection;
   - Control-C in the Terminal with nothing selected interrupting a
     `sleep`;
   - a multi-line paste into a field becoming one line;
   - a paste into the Terminal not running.
3. **The rules hold.** A program in the background calling `clip_get` is
   refused, and one declaring `needs clipboard` is not. A `clipboard` event
   reaches an open window carrying no bytes. Paste is greyed in the menu
   while the clipboard is empty, read through `controls`.
4. **Controls**, each the system broken in one place and watched to fail:
   - `CLIP_MAX` put back - the megabyte check fails;
   - `dispatch_edit`'s notice removed - the silence check fails;
   - Doom's header line removed - the static check and check 1 both
     fail;
   - the focus rule removed - the background read succeeds and fails the
     check.

### A static check: `tools/clipcheck.py`

The suite learns of a silent application when it boots. `clipcheck.py`
learns of it before anything is built, the way `tools/luaglobals.py`
learns of a missing global. It runs in the host's `lua.ok`, beside
`luaglobals.py`.

For every file with `-- kosmos: application`, it fails the build when:

- there is **no `copies` line** - every application says what it gives,
  even if that is `nothing`;
- a file says `copies text` and has no path to answer it: no widget with
  `edit` (`ui.field`, `ui.editor`, `ui.text`, a list), no `on_edit`, and no
  handling of the `copy` event in its own loop;
- a file says `copies nothing` and builds a `ui.field` or a `ui.editor`,
  which would be lying;
- it writes Cut, Copy and Paste items by hand - the kit's are the only
  ones.

The rule is a header and a grep-shaped check, not an analysis of the
program. It is exact about the one thing it claims, as `luaglobals.py` is,
and it is what makes "every app" hold for the 72nd.

---

## Steps

Each leaves a permanent test, and only x86-64 runs them for now
(`CLAUDE.md`). The core first. Each step after it is a set of applications
moved onto it.

- **C1. The clipboard in a region, with kinds, and no cap.**
  - `wm.lua`: per kind a region, `clip_put`, `clip_size`, `clip_get`, the
    `clipboard` event, `clip_watch`'s pulse, and the read and write rule.
  - `wmproto.copy` and `paste` on it, keeping their meaning, plus
    `copy_kinds` and `paste_into`.
  - `CLIP_MAX` gone from both files, and `ui.editor`'s shrinking highlight
    with it.
  - `ui.md` 16.11 corrected rather than added to.

  **Test**: the suite's megabyte check, the background read refused, the
  event's shape. **Control**: `CLIP_MAX` put back.

  **Built** (0.12.278, `testing.md` 18.1183). What was built differs from
  the plan in four places:
  - **One region per copy.** The plan said "a region per kind" in one place
    and "one region laid out as a short table of contents" in another.
    The second is what was built: one copy is one region and one message
    whatever it holds, `kinds` naming each kind's offset and length.
  - **The read rule is stamped when the window collects the event**, not
    when the window manager posts it. A window busy for more than a second
    under the gate's load would otherwise have its own paste refused.
  - **A request names its process's windows.** `wmproto` remembers every
    handle it has polled and sends them with `clip_put` and `clip_get`, so
    no caller passes a window. A press on a menu counts, because a menu's
    events are its owner's.
  - **`opt/kosmos/cliptest`** lets every process read and write, for the
    suites that copy or read from a script beside an application (Chat's
    W8, the PDF viewer, Remote Terminal). The C1 checks themselves boot
    without it.
- **C2. Every window answers.**
  - The `copies` and `pastes` header words, and `clipcheck.py`.
  - The kit's Edit items in the dots menu, the right click and Pewter's
    Edit menu, greyed from the `clipboard` event and the focused widget's
    selection.
  - The notice, from `dispatch_edit` and from the window manager for a
    `copies nothing` window.
  - `edit` on `ui.list`, `ui.columns`, `ui.tree` and `ui.cards`.
  - Line breaks to spaces in `ui.field`.
  - Every one of the 71 headers written.
  - The Text Editor's hand-made menu removed.

  **Test**: `run_clipboard.py` check 1 over every application.

  **Built** (0.12.279, `testing.md` 18.1184). What was built differs from
  the plan in these places:
  - **A fourth header word, `copies keys`**, for decision 6. The window
    manager posts `rawkey` to every window in front, so it cannot tell a
    game from what it reads; the header says it instead. Doom, Quake,
    Quake III, the Super Nintendo, Flight and Linux declare it, and get
    Control-C, X, V and A as keys with no notice.
  - **The plate is `window:notice(text)`**, a method. `ui.notice` was
    already the kit's dialog with a title and a sentence.
  - **A window with its own loop is answered by the kit too.**
    `direct_event` takes the intents the application does not name in
    `win.takes_edits` - PDF Viewer names copy and select-all, Mail
    select-all, the composer all four - and answers them as `win:run`
    does. Its plate is drawn by the window manager (`wmproto.notice`,
    `clip_notice`), which takes it only for a window sent an intent or
    pressed in within the second, so nobody writes over another program's
    window.
  - **The window manager reads `copies` when it launches a program**: from
    `binfs` for the image, from the file's opening comment for an
    application installed on the disk. A window started some other way has
    no entry, and is sent the intent; the kit answers.
  - **`ui.cards` had no `edit`** in C2; its children answered. Since C3 its
    words select, and it answers for them. `ui.columns` answers through
    its list.
  - **Hand-written rows stay in five files**, each until the step that
    gives the kit what they copy: Tracker (C5, files, until 0.12.452), the Terminal, Remote
    Terminal and Chat (C4, a grid's selection), and PDF Viewer (C6). They
    are `clipcheck.py`'s `BY_HAND`. Pewter's Edit menu went with Pewter.
  - **A right click no application answers opens the Edit rows** at the
    pointer, the field or editor under it given the focus first.
  - **Drives, Scheduler and System Monitor say `copies nothing`** until C3:
    their rows are drawn by tables of their own, which have no `edit` yet.
  - **Check 1 runs over the 52 applications in the image**, in four parts
    side by side (`x86-clipboard-1` to `-4`). Eleven are left out, each with
    its reason in `run_clipboard.py` (the strip, the backdrop, the window
    that never answers on purpose, Shut Down). The eight installed on the
    disk are held by `clipcheck.py` alone.
- **C3. A selection on every text.** `ui.selection` lifted out of
  `ui.editor`, the editor its first user, then:
  - `ui.text` and `ui.wrapped`;
  - About, Reader, Log Viewer, Get Info, Did Not Start, Xavier's
    conversation, Mail's reading pane, Notifications, LLM Monitor, System
    Monitor's numbers and Network's addresses.

  **Test**: the display harness's editor phase unchanged; a Log Viewer
  line and a Reader paragraph copied by a drag.

  **Built, in two halves.** C3a (0.12.280): `ui.selection`, the editor on
  it, `ui.text`, `ui.cards` and its labels, Reader, the Log Viewer, About,
  Get Info, Did Not Start, the Notifications history and Xavier's
  conversation (the architecture's *As built*). `tools/run_select.py`
  (`x86-select`) drags over a Reader paragraph and over the Log Viewer's
  rows through QEMU's tablet and has the guest check the clipboard (it
  boots with `cliptest`); with the joins taken out, both fail.
  **C3b** (0.12.470, `testing.md` 18.1371): System Monitor and LLM Monitor
  had come to select through `sel:through` already. Mail's reading pane:
  a text message selects on the page engine's own places, and an HTML one
  copies through WebKit (C8), whole. Whichever was pressed last, the
  message or the list, answers Copy and Select All; the list used to answer
  both. The notification banners stay a click: a banner is pressed to act.
- **C4. The Terminal.**
  - Selection over the scrollback on `ui.selection`.
  - Paste into the typed line, bracketed.
  - Control-C copying or interrupting (decision 3), Control-Shift-C and V,
    Control-A for the line editor, the console's `POLL` interrupt.
  - With the shell's hook-up (`docs/shell.md`, *For the main session*),
    which it follows.

  **Test**: a selection copied; Control-C stopping a running program; a
  pasted line not run.
- **C5. Files.**
  - Tracker's and the desktop's private clipboard replaced by the
    desktop's `files` kind, with paths as `text` beside it.
  - Control-C, X and V on files, and Cut then Paste as a move between two
    processes.
  - Files pasted into Mail's composer as attachments, into Open and Save,
    and into a field as paths.
  - Music's tracks.

  **Test**: a file copied in Tracker pasted on the desktop.

  **Built** (0.12.452, `testing.md` 18.1352). A press on the desktop now gives
  it the keys, which it never had. A script may copy and paste within one
  Tracker window, which keeps the list it last copied. The read rule (decision 8)
  is as it was, so a script's paste from another window is refused. The Open and Save window takes the
  files as their paths.
- **C6. Pictures.**
  - The `picture` kind.
  - Copy in the Photo Viewer, Paint, Camera, Video, Cafesa3D's render and
    Maps' view.
  - Paste in Paint (a placed selection), in Mail's composer and in Write.
  - The PDF Viewer's log line no longer carrying what was copied.

  **Test**: a photo pasted into Paint, its pixels compared.

  **Built** (0.12.464 to 0.12.466, `testing.md` 18.1365 to 18.1367): the kind, the Photo Viewer's copy, Backlog's paste, and
  Paint both ways (0.12.464): a paste is a layer above the chosen one, or a
  new document its size with nothing open; a copy is the whole picture with
  its transparency. Camera's frame, Video's, Maps' view and Cafesa3D's
  render are copied since 0.12.465, and the PDF Viewer's log line says only
  how much was copied. Mail's composer attaches a copied picture as a PNG,
  kept beside the draft; Write puts it in after the caret's paragraph, and
  puts copied picture files in as they are. Both take the text instead
  when a copy has text beside its picture.
- **C7. Applications' own answers.**
  - Calculator (copy the display, paste as keys).
  - Cafesa3D's objects, Automations' steps and Maps' place, each with its
    `text` beside it.
  - Passwords' Copy password, cleared after a while (decision 7).
  - System Benchmark's and Window Latency's numbers.

  **Test**: each in the suite's seeded cases.

  **Built** (0.12.467, `testing.md` 18.1368). A copy may say it is `secret`:
  the window manager holds it for 30 seconds and tells every window when it
  goes. Cafesa3D keeps the object itself and puts its name on the clipboard,
  so it is pasted within one window. System Benchmark copies its report, and
  Ctrl C no longer closes it. An automation is copied whole, by Copy as
  Script, which was there already; a step of one is not chosen on its own, so
  it has no Copy. Window Latency closes itself as soon as it has measured,
  and says its numbers at the prompt.
- **C8. JetSki.** The pasteboard on WebKit2's strategy to the UI process,
  `EditorKosmos.cpp` filled, `on_edit` to the page, and pasting into a
  form. **Test**: in `x86-jetski`, text copied from a page and pasted into
  a page's `<textarea>` and into the Text Editor, and the reverse.

  **Built** (0.12.468, `testing.md` 18.1369), but for pictures: a picture
  copied by a page is its address. WebKit already had the messages, so patch
  0052 only puts Kosmos on the branches that use them. The UI process keeps
  what a page copied, its HTML and own types included, and hands JetSki the
  text for the window manager's clipboard. On a person's Paste, JetSki reads
  the clipboard and gives the page the text; the page may read until that
  paste is done, and at no other time. HTML is pasted while the clipboard
  still holds the text that came with it, so it stays within one JetSki.

- **C9. VNC.** `vncd`'s ClientCutText into the clipboard and ServerCutText
  out, through `needs clipboard` and the pulse. **Test**: the VNC suite's
  client sends cut text and reads it back pasted, and is sent the text of
  a copy.

  **Built** (0.12.469, `testing.md` 18.1370). No pulse was needed: `vncd`
  asks what changed on the screen on every pass, and the clipboard's number
  comes with that answer. Only a viewer that may use the machine shares the
  clipboard, and a copied password is never sent. Remote Screen does the
  other side: what the other computer copied is taken while the window has
  the keyboard and Control is on, and this one's text is sent just ahead of
  the Ctrl V or Super V that pastes it. Latin-1 is all the protocol has, so
  other letters arrive as "?".

- **C10. Linux, and then QEMU's window.**
  - The virtio-console in `vmm`, the guest's `wl-clipboard` script, and
    the Linux window's relay. **Built in 0.12.471** (`vmmclip.c`,
    `sandboxclip.lua`, `testing.md` 18.1372): text to 1 MB.
  - Then, if decision 9 says yes, virtio-serial and the SPICE agent's
    clipboard for QEMU on the Mac.

  **Test**: a word copied in Kosmos and pasted into the guest's Wayland
  client, and the reverse.

---

## Not here, and why

- **A clipboard history** (macOS's Paste, Windows' Win-V). It is useful,
  and a clipboard that keeps everything copied is also a store of every
  password ever copied. It would need its own design: what is kept, for
  how long, what is never kept (anything copied from a `secret` field or
  Passwords). Kept for later, as an application on top of C1's pulse,
  rather than inside the window manager.
- **Numbered clipboards.** BeOS had them. `wm.lua` already says why there
  is one: "almost nothing used more than the first; a second one can be
  added the day something wants it". Nothing wants it yet.
- **Rich text.** Write's styles, Mail's HTML and a page's markup copy as
  plain text in this design. A rich kind (`text/html`, or Write's own
  form) is a kind more in C1's table, and the work is in each reader and
  writer, so it waits for Sheets and Present, when there are three rich
  editors to agree on one form.
- **Drag and drop beyond what exists.** Files already drag between Tracker,
  the desktop, the Photo Viewer and JetSki (`handlers.drag`, `on_drop`).
  Dragging text and pictures is the same kinds with a different gesture,
  and it can share the region path - after this, not inside it.
- **The selection clipboard** (X11's middle-click paste). It is a second
  clipboard by another name, and the reason above applies.
- **A clipboard that survives a restart.** It lives in the window
  manager's memory. When the desktop starts again it is empty, and so it
  is after a reboot. Keeping it would mean writing whatever was copied -
  perhaps a password - to the disk.

---

## Decisions, for Diego - a recommendation first in each

1. **Where the Edit items are.** *Recommended*: all three, from the kit's
   one list - the dots menu (a separator, then Cut, Copy, Paste, Select
   All), a right click on any text, row or picture, and an Edit menu in
   Pewter's menu bar. Or: the right click only, keeping the dots menu for
   the application.
2. **A window with nothing to give.** *Recommended*: the Edit items
   greyed, and a short notice for 1.5 s on the key - *Nothing to copy
   here*, *Nothing selected*, *Doom does not take text* - drawn by the kit,
   or by the window manager for a window that declared `copies nothing`.
   Or: greyed items and silence on the key.
3. **Control-C in the Terminal.** *Recommended*: Windows Terminal's -
   copy with a selection, interrupt without one, with Control-Shift-C and
   Control-Shift-V always copy and paste, and Control-A the line editor's.
   Or: GNOME's - Control-C always the interrupt, and Control-Shift-C and V
   the only copy and paste.
4. **Pasting into the Terminal.** *Recommended*: the text goes into the
   typed line whole and nothing runs until Return (bracketed paste). Or:
   each line runs as it arrives, as a terminal without bracketed paste
   does.
5. **Several lines into a one-line field.** *Recommended*: line breaks
   become spaces and the ends are trimmed. Or: the first line only, as now.
6. **A game and Control-C.** *Recommended*: a window that declares
   `copies nothing` and reads raw keys (Doom, Quake, the Super Nintendo)
   gets Control-C, X, V and A as keys, with no notice, because a game's
   keys are its own. Every other `copies nothing` window gets the notice.
   Or: the notice everywhere, games included.
7. **Copying a password.** *Recommended*: Passwords gets *Copy password*
   and *Copy user name*. A copied password is taken off the clipboard after
   30 seconds if it is still what the clipboard holds, and is marked so
   that a clipboard history, if one is ever made, never keeps it. Or: no
   Copy in Passwords, and the password typed by hand.
8. **Who may read the clipboard.** *Recommended*: a window reads it only
   on a paste a person made (the focused window, within a second of the
   intent or of a press in it). A program reads it otherwise only with
   `needs clipboard` (`vncd`). Writing is refused from a window
   without the focus. Or: as now, any process with `/Running/wm`, at any
   time.
9. **The Mac's clipboard under QEMU.** *Recommended*: last, after C10's
   Linux bridge, and only text - it is a driver and a protocol for a
   machine Kosmos is developed on rather than used on. Or: sooner, for the
   comfort of copying between this Mac and the QEMU window during work.
10. **Pictures and files in the first round.** *Recommended*: text in C1
    to C4, files in C5 and pictures in C6, in that order - text is what
    people copy, and files are what Tracker already half does. Or:
    pictures before files.

---

## Decided (29 November 2026)

Diego: "Agreed on both, go with your proposals" - all nine decisions above,
as recommended.
