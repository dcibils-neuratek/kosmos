<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Text Editor: a review, and what to do before Release 1

Diego, 1 December 2026: "where is our reworked and updated text editor?",
"the current one is really bad", "we had many agreed items that werent
done". This is the review he asked for. It holds the agreement of 28
September (`docs/texteditor.html`, roadmap 6zs) against the code as it is
today, lists what else is wrong, and proposes an order of work for Release 1
(`docs/release1.md` section 4).

The code read: `user/bin/apps/texteditor.lua` (561 lines), `user/lib/docview.lua`
(the page, 1314), `user/lib/mdstyle.lua` (Markdown, 316), `user/lib/textbuf.lua`
(the buffer and undo, 828), the parts of `user/lib/ui.lua` they use,
`user/lib/panel.lua`, `user/lib/wm/pointer.lua` and `user/bin/apps/reader.lua`.
Line numbers are from 0.12.188. Nothing was run; where a point needs a run
to confirm it, it says so.

**The short version.** The agreed design is mostly built, and the base is
sound: one buffer with tested undo, styled Markdown with the marks kept, a
column of the right width. What makes it feel bad is a handful of
everyday things that are missing or wrong. Tab throws the focus out of the
document. Closing a window throws away unsaved work. Double-click does not
select a word. Control-I and Control-click do nothing. And there are two
ways to lose a file's contents without being asked.

---

## 1. What was agreed and what was built

### The window and its menus

| Item | Agreed | Built? | Where | Notes |
|---|---|---|---|---|
| Header as title bar: name, words, Edited | yes | yes | `texteditor.lua:128-135, 423-430` | Shows "34 words · Edited", as `uireview.md` later asked |
| Text \| Markdown switch | yes | yes | `texteditor.lua:412-418` | Not remembered per file: a `.txt` switched to Markdown opens as Text again |
| Save button | yes | yes | `texteditor.lua:426` | |
| Document icon opens Tracker | drawn | yes | `texteditor.lua:421` | Hard to discover; also in the menu |
| Column about 70 characters, centred, no line numbers | yes | yes | `docview.lua:164, 228-237` | |
| Find and replace under the header, Escape closes | yes | yes | `texteditor.lua:320-406, 542` | The first Escape empties the field (`ui.lua:2869`), the second closes |
| Menu: New Window, Open…, Open Recent, Save As… | yes | yes | `texteditor.lua:438-465` | Save added too |
| Menu: Wrap Long Lines, Monospaced Text, Text Size | yes | yes | `texteditor.lua:449-460` | Mono kept on the file as an attribute |
| Menu: Show in Tracker | yes | yes | `texteditor.lua:462` | |
| Right click: Cut, Copy, Paste, Format, Select All | yes | yes | `texteditor.lua:510-528` | Format only in Markdown, as agreed |
| Format submenu: Bold, Italic, Code, Link…, H1-H3, List, Checklist, Quote | yes | yes | `texteditor.lua:480-508` | Hints missing for Italic and Heading 1-3; "Link" asks for nothing |
| One window per document | yes | yes | `texteditor.lua:278-279` | The same file can be open in two windows (section 2) |
| New document is Markdown in `/Home/Documents` | yes | yes | `texteditor.lua:68, 234-238` | Folder made if missing |
| Format follows the name; Save As gives the other ending | yes | yes | `texteditor.lua:61-68, 214-226, 250-254` | |
| Untitled says "not saved" | drawn | no | `texteditor.lua:128-135` | Says "0 words"; harmless |

### The keys

| Key | Agreed | Built? | Where | Notes |
|---|---|---|---|---|
| Ctrl S, Ctrl N, Ctrl O, Ctrl F | yes | yes | `texteditor.lua:536-539` | |
| Ctrl Z | yes | yes | `docview.lua:1087` | |
| Ctrl Shift Z (redo) | yes | **no** | `docview.lua:1089` | Only Ctrl Y redoes. Whether the keyboard sends Shift with Control-Z I did not check |
| Ctrl Shift S (Save As) | in the menu drawing | **no** | `texteditor.lua:444, 535-555` | Neither bound nor hinted |
| Ctrl B, Ctrl E, Ctrl K | yes | yes | `texteditor.lua:546-548` | Markdown only, as agreed |
| Ctrl I (italic) | yes | **no** | `texteditor.lua:545-552` | Control-I is byte 9, which is Tab; it reaches `ui.lua:10953` and moves the focus out of the page |
| Ctrl 1, 2, 3 | yes | yes | `texteditor.lua:549-551` | |
| Tab, Shift Tab indent a list item | yes | **no** | `docview.lua:1131-1135`, `ui.lua:10953` | docview has no `takes_tab`, so Tab moves the focus to the next control. `textbuf:indent` and `outdent` exist (`textbuf.lua:646-668`) and are unused here |
| Ctrl =, Ctrl − | yes | yes | `texteditor.lua:540-541` | |
| Return continues a list; on an empty item ends it | yes | yes | `docview.lua:1091-1108`, `mdstyle.lua:287-314` | Wrong when the caret is in the mark (section 2) |
| Formatting keys do nothing in plain text | yes | yes | `texteditor.lua:545` | |

### What Markdown it understands

| Written | Agreed | Built? | Where | Notes |
|---|---|---|---|---|
| `#` `##` `###`, larger, marks in the margin | yes | yes | `mdstyle.lua:227-234`, `docview.lua:845-857` | `####` to `######` are drawn as level 3 |
| `**bold**` `*italic*` in the family's faces | yes | yes | `mdstyle.lua:107-168` | `__bold__` works, `_italic_` does not |
| `` `code` `` and fences | yes | yes | `mdstyle.lua:59-78, 210-217` | |
| `-` and `1.` lists, hanging, levels by indent | yes | yes | `mdstyle.lua:247-265` | Levels can only be made by typing spaces |
| `- [ ]` ticks when clicked, ticked struck through | yes | yes | `docview.lua:1255-1276, 788-791` | Ctrl Return ticks too (not in the mockup) |
| `>` quote, bar and italic | yes | yes | `docview.lua:814-815` | |
| `[text](place)` in the accent, place faint | yes | yes | `mdstyle.lua:80-99`, `docview.lua:733` | |
| Ctrl-click opens a link | yes | **no** | `docview.lua:1242-1294` | No handler. Mouse events carry no modifiers at all (`wm/pointer.lua:402, 432`), so the window cannot know Control was held |
| `---` rule | yes | yes | `mdstyle.lua:223-225` | |
| Tables, images left as text | yes | yes | | |

### The "To decide" answers

| # | Decision, as agreed | Built? | Where |
|---|---|---|---|
| 1 | Text Editor replaces Editor; `wm editor` finds it | yes | `init.lua:947`. The icon is a drawn page and pencil (`tools/icons.py:306`); the mockup said it keeps StyledEdit's |
| 2 | Marks styled as written, kept faint | yes | `docview.lua:733` |
| 3 | Marks of headings and lists hang in the margin | yes | `docview.lua:336-378` |
| 4 | 70-character column, no line numbers | yes | `docview.lua:164` |
| 5 | One window per document | yes | `texteditor.lua:276-298` |
| 6 | New document Markdown in `/Home/Documents`; format follows name | yes | above |
| 7 | Opens `txt md conf log`; `.lua` to the IDE; Run gone | yes | `texteditor.lua:6`, `filetypes.lua:71` |
| 8 | Reader stays, Open with offers it | yes | `reader.lua:6`. `.md` goes to Text Editor by `filetypes.PREFERRED`, so `apps-review.md`'s "comes down to the file-type order" is out of date |
| 9 | Plain text first, then Markdown | yes | roadmap 6zs |
| - | Known for later: closing loses changes | **no** | `ui.lua:11392` calls `on_close` and closes regardless; `texteditor.lua` has no `on_close` |

So of about forty agreed items, five were not built: Control-I, Tab and
Shift-Tab on a list, Control-click on a link, Control-Shift-Z, and asking
before a close. Control-Shift-S was in the menu drawing and is missing too.

---

## 2. What is wrong beyond the agreement

### Ways to lose work

1. **Closing a window loses unsaved changes.** `ui.lua:11392` closes after
   `on_close` whatever it returns, and `texteditor.lua` sets no `on_close`.
   This is R1-8 in `release1.md`.
2. **A file that could not be read is overwritten by Save.** When `fs.read`
   fails on a file that exists, `body` stays `""` and the header says
   "could not read it" (`texteditor.lua:99-109, 430`). The path is kept, so
   Control-S writes a single newline over the file (`texteditor.lua:193-196`).
   I did not find what `fs.read` refuses (very large files, perhaps), so
   which files reach this path is unconfirmed. The path to it is plain.
3. **Save As replaces an existing file without asking.** `panel.lua:218-235`
   checks for an empty name and a slash, then finishes. This is the kit's,
   so Write and every other saver share it.
4. **The same file can be open in two windows.** Opening it again launches
   another window (`texteditor.lua:266-279`), and the last one saved wins.

### Typing and the caret

5. **Tab leaves the document.** Covered above. It is the worst one to feel:
   press Tab in a list and the next letters go to a header control.
6. **Return with the caret inside a list mark makes a broken line.** With the
   caret at the start of `- milk`, Return inserts `"\n- "` at the caret
   (`docview.lua:1100-1105`), giving an empty line and then `- - milk`.
   `md.continue` reads the whole line and never asks where the caret is
   (`mdstyle.lua:287`).
7. **Inside a code block, Return continues a list.** `md.continue` calls
   `md.line(s, false)` (`mdstyle.lua:290`), so a `- x` line inside a fence
   is taken for a list item. `set_lead` has the same blind spot
   (`docview.lua:516`).
8. **Only ASCII can be typed** (`docview.lua:1131`). This is the system's
   state today (`keys.md`: "a typed one cannot exist"), and pasted `é`
   works. When `keys.md` lands, docview needs widening along with `ui.field`
   and `ui.editor`.
9. **Formatting does not toggle.** Control-B on `**word**` adds four more
   stars (`docview.lua:491-507`), and the selection is gone afterwards, so a
   second format on the same words needs a new selection. Link with a
   selection leaves the caret after `)`, outside the parentheses where the
   address goes.

### The mouse

10. **No double-click word, no triple-click line.** `docview.lua:1278-1291`
    only places and drags. The IDE's editor does double-click with
    `textbuf:word_at` (`ui.lua:7766`, `textbuf.lua:569`), and docview has
    the same buffer.
11. **No Shift-click to extend a selection.** The window does not know Shift
    is down: press events carry no modifiers (`wm/pointer.lua:402, 432`), and
    `dispatch_mouse` passes only action, x and y (`ui.lua:11124`). This is
    the same missing piece as Control-click.
12. **Dragging past the top or bottom scrolls only while the pointer moves.**
    The caret row is followed on each move event (`docview.lua:1289-1290`,
    `follow` at 424), so holding still below the window stops the scroll.
    Suspected from the code; I did not watch it happen.

### Speed on a long document

13. **Every keystroke rebuilds the row list for the whole document.** A key
    raises `version`, and `layout` walks every line, making a table per row
    (`docview.lua:274-315`). Unchanged lines come from a cache, but the row
    tables and the cache keys (`line .. "\1"` for lines in a code block,
    line 290) are new each time. The cache is emptied after about four
    edits per line (`docview.lua:281`) and the next key re-measures the
    whole document.
14. **The word count is recounted on every keystroke** over every line
    (`docview.lua:548-560`, called from `texteditor.lua:167-169` through
    `describe`). With the find bar open, every keystroke also re-searches
    the whole document (`docview.lua:610`).
15. **The buffer already says which line changed and docview throws it away.**
    `textbuf` keeps `changed_from` "for a colourer" (`textbuf.lua:65, 173`),
    and `after_edit` resets it to `math.huge` without using it
    (`docview.lua:410-412`).

None of this is measured. On a page of notes it costs nothing; on
`docs/roadmap.md` (14,753 lines) it is several thousand tables and a full
word count per key, which would be felt. That file is a good test
document. Scrolling is cheap: a wheel does not change `version`, and only
visible rows are drawn (`docview.lua:874-931`).

### Find and replace

16. **Always case-insensitive, and only for ASCII letters** (`line:lower()`,
    `docview.lua:590-593`). No whole word, no case switch, nothing across a
    line break. The selected text is not offered as what to find.
17. **It is a second copy of a search that already exists.** `textbuf` has
    `find` with a case option, `matches` and `replace_all`
    (`textbuf.lua:737-828`), and docview writes its own (`docview.lua:585-709`).
    And `findbar.lua:22-24` names "the Text Editor's `textbuf:find`" as one
    of its users while Text Editor builds its own bar out of fields
    (`texteditor.lua:322-406`). The premise calls a second copy a defect.

### Files

18. **A file opened from Tracker does not go into Open Recent** until it is
    saved. `remember` runs in `open_document` and `save`, and never on the path
    the window starts with (`texteditor.lua:101-109`).
19. **Windows-style line endings.** `split` breaks on `\n` only
    (`textbuf.lua:35-46`), so each line keeps its `\r`, which is drawn, sits
    under the caret at End, and is deleted by a Backspace without showing.
    Saving keeps them. Tab characters in a file are drawn as they are. How
    `gfx.text` draws `\r` and `\t` I did not check.
20. **Every window opens at 110, 70** (`texteditor.lua:116`), so New Window
    lands exactly on top of the old one, unless the desktop cascades.
    Unconfirmed.
21. **Copying is cut at 1900 bytes** (R1-7 in `release1.md`). That is the
    clipboard's, and Text Editor shares it.

### Markdown edge cases

22. `_italic_` is not italic; only `*` makes italic (`mdstyle.lua:140-168`).
23. Backslash escapes (`\*`) are not understood.
24. Bold inside link text (`[**x**](u)`) is not bold, because the link claims
    the bytes first (`mdstyle.lua:88, 125`).
25. A closing `*` after a space still closes italic (`*foo *`,
    `mdstyle.lua:157`).
26. **Two Markdown readers.** Reader uses `markdown.lua`, which nothing else
    uses, and Text Editor uses `mdstyle.lua`.

---

## 3. What a first session expects

A person who knows TextEdit, Notepad, iA Writer or Typora tries these in
the first ten minutes. In order of how soon they would notice:

- **Close asks "Save changes?"** Every one of them does. Kosmos does not.
- **Tab indents.** In Notepad it inserts a tab; in a Markdown editor it
  nests the list item. Here it leaves the page.
- **Double-click a word, triple-click a paragraph, Shift-click to extend.**
  All three are muscle memory. None works.
- **Control-I for italic,** beside Control-B. Here it is Tab.
- **Click a link to follow it.** Typora and iA Writer open it with
  Command-click.
- **Typing an accent.** This one is the whole system's, and waits on `keys.md`.
- **Nothing lost after a crash or a power cut.** TextEdit and iA Writer keep
  a copy as you type. Write has kept copies and recovery (O4, in
  `writer.lua` around 1087-1240); Text Editor has none.
- **A reading view.** Typora hides the marks; iA Writer has a preview.
  That is the Reader question (section 4d).
- **Replacing a file asks first.**

What they would not miss for Release 1: spelling (Write's O3 is not built
either), export to PDF or HTML, line and column in the header, go to line,
focus or typewriter modes.

---

## 4. Suggestions

Sizes: S is an afternoon, M a day or two, L more. Each names the piece it
belongs in. Per the premise, the view, buffer and Markdown pieces are kits,
and the app should stay a thin layer over them.

### (a) To match what was agreed

- **a1. Tab and Shift-Tab indent a list item** (S, `docview.lua`). docview
  says `takes_tab`. On a list, quote or checklist line, Tab calls
  `textbuf:indent` and Shift-Tab `textbuf:outdent` (two spaces, which is
  what `mdstyle` counts a level as, `mdstyle.lua:242`). Elsewhere Tab
  calls `textbuf:tab`. Control-Tab still moves the focus (`ui.lua:10953`).
- **a2. Control-I makes italic** (S, after `keys.md` K2). Until the keyboard
  can tell Control-I from Tab, nothing in the app can. Note that a1 makes
  Control-I indent in the meantime. Add the Ctrl I hint to the Format menu
  when it works.
- **a3. Control-click opens a link** (M, the desktop and `ui.lua`). The window
  manager puts the held modifiers on each mouse event (`wm/pointer.lua`),
  and `dispatch_mouse` passes them on. The same change gives Shift-click
  (b6). In the meantime (S): an **Open Link** item in the right-click menu
  when the click is on a link. A relative `.md` opens in Text Editor, a web
  address in JetSki.
- **a4. Control-Shift-Z redoes, Control-Shift-S saves as, and the Format menu
  shows every key it has** (S, `docview.lua:1089`, `texteditor.lua:444, 496,
  500-502`). Keep Control-Y too.
- **a5. Link… puts the caret inside the parentheses** (S, `docview.lua:491`),
  ready for the address.

### (b) To fix what is broken

- **b1. Closing with changes asks** Save, Don't Save, Cancel (S-M). The
  kit's half is R1-8: `ui.lua` lets `on_close` refuse. Text Editor's half
  is a few lines on `page.dirty`.
- **b2. A file that could not be read is never written over** (S,
  `texteditor.lua`). The window says why, the page is read-only, and Save
  goes to Save As.
- **b3. Save As asks before replacing a file** (S, `panel.lua`). For every
  application at once.
- **b4. Return in a list mark, and in a code block** (S, `mdstyle.lua` and
  `docview.lua:1100`). `md.continue` is told the caret's byte and whether a
  fence is open; with the caret in the mark, Return makes a plain new line
  above.
- **b5. Double-click a word, triple-click a line** (S, `docview.lua`), as
  `ui.editor` does it with `textbuf:word_at`. A paragraph is a line here,
  so the triple click is the whole line.
- **b6. Shift-click extends** (S once a3's modifiers exist).
- **b7. Typing stays cheap on a long document** (M, `docview.lua`). Measure
  first, with `docs/roadmap.md` open, on the M700 and under `-icount`
  (CLAUDE.md, *Measure before naming a bottleneck*). If it shows: re-lay
  only from `changed_from` down while the rows keep their heights, and keep
  the word count by line so a key recounts one line.
- **b8. One search** (M, `textbuf.lua`). docview finds with `textbuf:matches`
  and replaces with `textbuf:replace_all`, gaining the case switch on the
  way. Then decide about the bar (question 6).
- **b9. Open Recent from the first open** (S, `texteditor.lua:101`).
- **b10. Line endings** (S, `textbuf.lua` or `texteditor.lua`). Read `\r\n`
  as line breaks, remember that the file had them, and write them back the
  same way. Confirm first how a `\r` draws.

### (c) To improve

- **c1. A kept copy as you type, and recovery** (M). Write's (O4) lives in
  `writer.lua`; it moves to a kit first, then Text Editor is its second
  user.
- **c2. Formatting toggles off** (S, `docview.lua:491`). Control-B on bold
  words takes the stars away, and the words stay selected.
- **c3. Find starts from the selection, and has Case and Whole word** (S,
  with b8).
- **c4. Markdown:** `_italic_`, `\*` escapes, bold inside a link, and sizes for
  levels 4 to 6 (S, `mdstyle.lua`, with `tools/test_mdstyle.lua`).
- **c5. Opening a file that is already open focuses its window** instead of opening
  a second (S-M; the desktop has to answer which window holds which file).
- **c6. New windows step down and right** from the last (S).
- **c7. Accents** when `keys.md` lands: docview takes code points as
  `ui.field` and `ui.editor` will (S, `docview.lua:1131`).

### (d) Reader folded in as a read view

- **d1. A read mode in docview** (M, `docview.lua`). The page is read-only,
  the marks are hidden (the mockup's second toggle, "only on the caret's
  line", with no caret), and a click on a link follows it. This is the
  view's, so any application can show Markdown with it.
- **d2. Text Editor gets Read and Edit** (S). Files under `/Kosmos`, where the
  guides live, open in Read; everything else in Edit, as today. The switch
  sits in the menu, so the header keeps its three controls.
- **d3. Reader goes** (S). `wm reader` finds Text Editor the way `wm editor`
  does (`init.lua:947`), Reader's `opens md` goes, and `markdown.lua`, used
  by nothing else, is deleted. One Markdown reader in the system.

### Recommended order

1. **b1, b2, b3**: no way left to lose a document. Small, and the one
   fault nobody forgives.
2. **a1, a4, a5, b4, b9**: the keys behave. One revision with
   `tools/test_docview.lua` and the editor suite.
3. **b5, and a3's menu item**: the mouse behaves as far as it can without the
   desktop.
4. **b7, measured first**, then **b8**.
5. **a3 in full with b6**: modifiers on mouse events, a desktop change, so
   the whole gate runs.
6. **d1 to d3**, if question 1 says fold.
7. **c1 to c6**, as time allows. **a2 and c7** land with `keys.md`.

Steps 1 to 3 together are about two days and fix most of what makes it feel
bad.

### Built, the night of 1 December 2026

Diego: "Go Ahead with all you can build and your recommendations".

- **Step 1, all of it.** b1: closing a window with changes asks Save,
  Don't Save or Cancel. It is one sheet in the kit for every application
  (`ui.lua`, `window:ask_before_closing` and `try_close`). The desktop
  holds its one-second grace while the sheet is up: the window sends
  `keep` (`wm.lua`). Super+Q used to remove the window at once and now
  asks the way the close box does (`wm/keys.lua`). Text Editor and the IDE
  use it. Write draws its own pixels, so a view's sheet cannot go over it;
  it keeps a recovery copy as you type instead. b2: a file that could not
  be read sends Save to Save As, and choosing the same name again is
  refused. The page is not made read-only, which the suggestion asked for.
  b3: the save panel asks "Replace X?" before writing over a file, and
  refuses a folder's name.
- **Step 2.** a1: Tab and Shift-Tab indent and outdent a list, checklist or
  quotation line, and a selection of lines together. Elsewhere Tab spaces
  to the next stop. a4: Control-Shift-Z redoes and Control-Shift-S saves
  as, with the hint shown on Save As. a5: Link (`page:link()`) puts the
  caret inside the parentheses. b4: Return in a list mark makes an empty
  line above, and inside a code fence it continues nothing. b9: a file is
  in Open Recent from its first open.
- **Step 3, the double and triple click (b5).** Two clicks select a word
  and three the line. The Open Link menu item (a3's stopgap) is not built
  yet.
- **From (c) and (b).** c2: bold, italic and code come off again when the
  selection already has them. c4: `_italic_`, `\*` escapes, and faces for
  headings 4 to 6. b10: `\r\n` files read clean and are written back with
  `\r\n`.
- Mail's composer uses the same page, so it would now take Tab too. It is
  given `takes_tab = false`, and Tab still moves between its fields.

Held by `tools/test_docview.lua` (90 checks), `test_mdstyle.lua` (74),
`test_textbuf.lua` (110), and the editor suite's close sheet: Super+Q on an
edited page asks, the desktop leaves it standing past its second, Cancel
keeps the page, Don't Save closes it (`tools/run_editor.py`).

---

## 5. Questions for Diego

1. **Does Reader fold into Text Editor?** `uireview.md` (line 290) records
   "Reader stays, with an empty state", and `apps-review.md` action 8 says
   merge. *Recommended: fold it (section 4d).* One application opens
   Markdown, and the second parser goes.
2. **What does Tab do outside a list?** *Recommended: two spaces to the next
   stop (`textbuf:tab`), the same as the IDE.* A real tab character is the
   other choice, and the column would then need tab stops drawn.
3. **Control-I before `keys.md` K2?** *Recommended: wait for K2.* Italic stays
   in the Format menu until then. Borrowing another key for italic would be
   one more thing to undo later.
4. **Modifiers on mouse events for Release 1?** It is a change to the
   desktop and the kit, and it gives Control-click and Shift-click to every
   application. *Recommended: yes, after steps 1 to 3, with the Open Link
   menu item first.*
5. **Kept copies for Text Editor?** *Recommended: yes, after Release 1's
   must-haves, by moving Write's into a kit.*
6. **One find bar?** `findbar.lua` is drawn into a surface for Write; Text
   Editor's is made of kit fields. *Recommended: share the search now (b8)
   and keep Text Editor's bar for Release 1.* Then decide whether the bar
   becomes one kit widget both use, and correct `findbar.lua`'s comment in
   the meantime.
7. **The icon.** The mockup says Text Editor keeps StyledEdit's; it wears a
   drawn page and pencil (`tools/icons.py:306`). *Recommended: keep the
   drawn one if that was deliberate, and correct the mockup.*
