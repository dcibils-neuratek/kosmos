# Covers, found on the network

*`roadmap.md`, Covers fetched for Music. The window is `covers.html`; the
diagram is `covers-architecture.png`, from `covers-architecture.html`.
Agreed on 6 December 2026, every question as recommended: "covers as
recommended".*

Diego, 6 December 2026: "can you add to the music app a way to grab album
and music covert art so it shows the actual art of the album and song
instead of a colroed square".

Music shows a cover when the files carry one (an MP3's `APIC`, a FLAC's
`PICTURE` block) or when a `cover.jpg` or `folder.jpg` sits beside them
(`library.lua`, `FOLDER_COVERS`). Everything else gets a square of colour
with a letter on it. On the M700 that is every song Diego has copied in:
`basket-case.mp3` has no tags at all.

## What a person can do

1. **Find covers** for the whole library, from Music's dots. Each album
   with no picture is looked up, and the grid fills in as they arrive. A
   line under the header says how far it got: *Finding covers: 12 of 40*.
2. **Find a cover** for one album, from its right click or from the album
   opened, where the coloured square has a *Find cover* button over it.
3. **Choose between candidates** when the answer is not certain: a sheet
   with up to six pictures, each with the release it came from (title,
   artist, year, country), and *None of these*. Certain means one release
   whose title and artist match what the files say.
4. **A song on its own** - a file with no album tag, or a folder of
   unrelated songs like `/Home/Music` itself - is looked up by its title and
   artist, or by its file name when it has neither, and gets its own cover.
5. **Use a picture of your own**: drop a JPEG or PNG on the large cover,
   or *Choose picture...* in the album's dots.
6. **Remove a fetched cover**, back to the coloured square, and it is not
   fetched again for that album.
7. **See where a cover came from** in the album's Info: the file, the
   folder, or "MusicBrainz release 'Dookie' (1994)".

What is never done: nothing is sent anywhere until a person asks (Q1), no
picture is written into a music file, and no account is needed.

## The architecture

### At a glance

```
 Music (app, Lua)                Video, Tracker's previews, the launcher pad
     |                                (later users, same door)
     |  covers.find(album) / covers.find_song(song)
     v
 Covers kit  user/lib/covers.lua  (new, Lua)
     |  1. what to ask: tags, else the file name, cleaned
     |  2. MusicBrainz search: release, or recording -> its release
     |  3. Cover Art Archive: the front picture, 500 px
     |  4. checked as a picture, saved, the Library told
     |
     +-- http.lua        HTTPS, as Mail and Packages use it (exists)
     +-- json.lua        the replies (exists)
     +-- the image kit   a JPEG decoded once, to know it is one (exists)
     +-- the file system the picture written (exists)
     v
 library.lua   picks it up as it picks up cover.jpg today (grows: one
               more place to look, the covers folder)
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| Which albums have no picture | the Library kit, `library.lua`: `a.cover` is nil | as it is |
| What to search for | the tag reader's title, artist, album, year; else the file name, with `-`, `_`, track numbers and "(official video)" taken out | **new**, in the Covers kit |
| The release found | MusicBrainz's search, `/ws/2/release` and `/ws/2/recording`, as JSON | **new**, in the Covers kit |
| The picture | the Cover Art Archive, `/release/<id>/front-500`, a redirect to archive.org followed once | **new**, in the Covers kit |
| HTTPS | `http.lua` | as it is |
| JSON | `json.lua` | as it is |
| Knowing the bytes are a picture | the image kit, as `media.cover` decodes covers today | as it is |
| Where it is kept | an album's own folder as `cover.jpg` when the folder is that album (Q2); else `/Home/Library/Covers/<key>.jpg` | **new** place, read by the Library |
| What was looked up and the answer | `/Home/Library/Covers/found.json`: the key, the release id, *none*, or *removed* - so an album is asked about once | **new** |
| Telling the window | the folder's pulse, as a new `cover.jpg` already reaches Music (`win:watch_folder`) | as it is |
| The candidates sheet | the UI kit's sheet and a grid of `media.cover` pictures | the sheet exists; the grid is Music's albums grid, reused |

**Nothing here is a second copy.** HTTPS, JSON, picture decoding and the
folder's pulse all exist. The one new piece is the lookup, and it is a kit
because Video's films, Tracker's preview of an MP3 and the launcher pad's
"now playing" want the same answer for the same file.

### What crosses, and how

- **To MusicBrainz**: the album's title and artist, or a song's title and
  artist, and nothing else - no file names when there are tags, no paths,
  no machine name. The agent line is `Kosmos/<version>` and the project's
  public address, which MusicBrainz asks every client to send.
- **MusicBrainz allows one request a second**, and the kit keeps to it: 40
  albums take about a minute and a half, the pictures coming in as they
  are found.
- **A picture** is about 50 to 150 KB at 500 pixels, written once, and from
  then on read like any `cover.jpg`. The Library never fetches anything.

### C and Lua

All of it is Lua. It is requests, JSON and choosing a best match - no loop
over bytes. The JPEG is decoded by the image kit, which is C, as every cover
already is.

### The busiest path

Find covers on a library of 40 albums: 40 searches at one a second, 40
pictures of about 100 KB, written to the disk. About 90 seconds, nearly all
of it MusicBrainz's limit. Music's window keeps drawing throughout: the kit
runs on Music's clock a step at a time, as the library's refresh does
(`lib:step`), and never inside a repaint.

## Steps

1. **C1 - the kit**: search, choose, fetch, save, remember; a host test
   held to recorded MusicBrainz and Cover Art Archive replies, and a guest
   suite against a local server answering as they do.
2. **C2 - Music**: *Find covers* in the dots, *Find cover* on an album,
   the progress line, the Library reading the covers folder.
3. **C3 - candidates**: the sheet, and *None of these* remembered.
4. **C4 - your own picture**: drop and *Choose picture...*; *Remove cover*.

## Diego's questions - answered 6 December, as recommended

- **Q1. When does it ask the network?** Only when you press *Find covers*
  or *Find cover* (recommended), or by itself for every new album, with a
  switch in Music's settings to turn it off.
- **Q2. Where does a cover go?** Into the album's own folder as `cover.jpg`
  when the folder holds one album, so every application and another
  computer reading the folder see it (recommended); or always into
  `/Home/Library/Covers`, leaving the music folders untouched.
- **Q3. A song alone** - the `basket-case.mp3` case: its own cover, from
  the release its recording first appeared on (recommended), or the
  coloured square until it has an album tag.
- **Q4. Uncertain matches**: the candidates sheet (recommended), or take
  MusicBrainz's best score and let *Remove cover* undo it.
- **Q5. Covers for files the tags are wrong in**: leave them (recommended
  for now), or a tag editor after this - `player.md` decision 4 said tags
  are read and never written.
