# Preview

Any file, shown. The space bar shows it in a panel over Tracker, which is
Quick Look and is built; opening the file shows the same thing in a window.
Drawn in `preview.html`, and agreed on 27 December 2026 with the answers
recorded in `roadmap.md` (*Viewer*). V1 to V4 built.
The diagram is `preview-architecture.png`, drawn from
`preview-architecture.html`.

## What a person can do

- **Look at a file in two ways**: Space in Tracker for the panel, Open or a
  double click for the window. A button in the panel turns it into the window
  at the same page or moment.
- **Go through the folder** with the arrows, Tracker's selection following.
- **Zoom** a picture, a page or text, and fit it again.
- **Find words** in a PDF, a document, text and code, and **copy** them.
- **Play** a song or a film, with its place and its length.
- **See what a ZIP holds**, and extract it.
- **Open it in** its full application.
- **See which formats Preview opens**: File Types, in the three dots.
- It never changes a file.

| Kind | Shown today by Space | Release 1 | After |
|---|---|---|---|
| Pictures | yes | the window | |
| PDF | yes | the window, find, copy | |
| Songs | MP3, WAV | the window | FLAC and the rest Music plays |
| Films | MP4, M4V, MOV | the window | |
| Markdown | | yes | |
| Text and code | | yes, code in its colours | |
| Word documents | | yes | |
| ZIP | | its list, and Extract | |
| 3D models | | | GLB, glTF, OBJ, STL, FBX, then 3DS |
| Anything else | icon and facts | the same | a format from a package |

A double click opens Markdown and Word documents in Preview. The rest keep
their applications, a ZIP is unpacked as now, and Preferences changes any of
them. Reader goes.

## Translators and viewers

**A translator turns a file's bytes into a kind** that Kosmos knows: a
picture, a document, a model. **A viewer shows a kind.** A new format of a
known kind is a translator alone.

One library, `formats.lua`, finds both and is asked by every program:

    local formats = use("/Kosmos/Libraries/formats.lua")
    formats.kind("/Home/Lamp.3ds")     -- "model", or nil
    formats.list()                     -- every format, its kind, where from

Translators come from four places, asked in this order:

1. Kosmos: `/Kosmos/Libraries/translators/`;
2. a package: `/Home/System/Translators/<Name>/`;
3. an application that says `-- kosmos: translates paint` in its header, from
   the `Translators/` in its own folder;
4. a person: `/Home/Translators/`.

Preferences can choose another where two read one format.

**Only Kosmos's own run inside the program that asks.** The rest run in a
process that is handed the file's bytes in a region and one to answer in, and
nothing else: no `/Home`, no network, no window. What it answers is a declared
shape, checked before it is used, and a translator that dies or takes too long
is a file that cannot be shown. This is what makes a format from a stranger's
package safe to look at.

## What it is made of

| Piece | Supplied by | New |
|---|---|---|
| The view both ways in use | `preview.lua` | each kind moves to a file in `viewers/` |
| Pictures | `ui.image`, `pictures.lua`, the decoders | |
| PDF | `pdf.lua`, the PDF Kit | |
| Songs, films | `media.lua`, `video.lua` | |
| Markdown, text | `docview.lua`, as Text Editor draws it, read only | |
| Code | `ui.editor`, read only | |
| Word documents | `docxread.lua`, `pageset.lua`, `pagedraw.lua`, as Write | |
| ZIP | `zip.entries`, `zip.extract` | |
| Models | the 3D Kit; Cafesa3D's glTF reader, moved out of it | |
| Which application opens a file | `filetypes.lua` | |
| Finding translators | Cafesa3D's own finder, moved out of it | `formats.lua` |
| The window | the UI kit's header, `ui.dots`, find bar | `preview` in `/Kosmos/Apps` |

All of the new code is Lua; the loops over pixels and bytes are in the kits
already. A file's bytes go to a decoder in a region, and a page, a frame or a
model is a surface lent to the painter by name, as Quick Look does now.

**The busiest path** is a film, which is `video.lua`'s and is unchanged by
this. Next is holding an arrow through a folder of photographs: a picture is
decoded when the key rests, off the window's own thread (`window:ask`,
`nowait.md`), and one overtaken by the next is dropped.

## The steps

1. **V1**: `preview.lua` split into viewers with nothing seen to change, and
   `formats.lua` with Kosmos's own. **Built, 0.12.475** (`testing.md` 18.1376).
2. **V2**: the window: header, arrows, zoom, Open in, the panel's button.
   **Built, 0.12.476** (`testing.md` 18.1377).
3. **V3**: Markdown, text and code; Reader removed. **Built, 0.12.477**
   (`testing.md` 18.1378), with selecting and copying their words, which was V5's.
4. **V4**: Word documents; ZIP. **Built, 0.12.478** (`testing.md` 18.1379).
5. **V5**: find and copy everywhere there are words; File Types. **Built, 0.12.479**
   (`testing.md` 18.1380).

And a panel inside Tracker's window, the same view beside the list, asked for on 27
December and agreed as drawn: `trackerpreview.html`. Songs and films wait there for
play, the panel starts hidden, and it is Release 1's. **Built, 0.12.480**
(`previewpane.lua`, `testing.md` 18.1381). A film shows its facts there, as in Quick
Look: Tracker is not in `media.elf`, where the film decoders are.

Release 1 ends there. Then:

6. **V6**: models: the glTF reader out of Cafesa3D, turned and moved with the
   mouse, 3DS.
7. **V7**: translators in a process of their own, then an application's and a
   package's; Formats in Packages; PSD (`photoedit.md`, decision 5).

## Not settled

- What a translator that takes too long is given: proposed, ten seconds, with
  the file's name and a Stop button after one.
- Whether the Open window shows a preview from V2 or with its own rework
  (`openpanel.md`).
