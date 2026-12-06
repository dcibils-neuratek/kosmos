<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# News: the day's stories from the publications a person follows

Diego, 6 December 2026: "we need a news app like the apple news app", and
"i think we designed one a while back but didnt do it". He sent Apple News
on macOS twice: the Today page, with its sidebar and its cards, and an
article open in the reader.

Written on 6 December 2026 for Diego to agree. **Nothing is built.** The
windows are drawn in `docs/news.html`; the diagram is
`docs/news-architecture.png`, drawn from `docs/news-architecture.html`; the
sources, every feed address checked, are in `docs/news-sources.md`.

**In short.** News is a window with Apple News' shape: a sidebar of Today,
the Library, Sections and what you follow; a Today page of large picture
cards, a numbered list of the most covered stories and a row per section;
and an article opened in a clean serif reading column, with the
publication's name at the top, the headline, the lead picture and the text.

Apple has editors and a paid service behind its app. Kosmos has neither, so
**the stories come from the publications' own feeds** - RSS, Atom and JSON
Feed, which most newspapers, broadcasters, magazines and blogs publish for
exactly this. The person chooses what to follow, from a starter catalogue
of checked feeds - Uruguay's papers and broadcasters first on Diego's
machine, then the Río de la Plata, Latin America and the international
outlets by section - or by typing a site's address. News sorts the
stories into sections and ranks them on this machine, from things only
this machine knows. When a story is opened and its publisher allows it,
News fetches the page, takes the article out of it and sets it in
Kosmos's own reading column; otherwise it shows the feed's headline and
summary, and Open goes to the publisher's page in JetSki. **No Kosmos server is
involved, and nobody learns what was read** except the publisher whose page
was fetched.

Two pieces of it belong to the system, because other applications want
them (*Who else uses the pieces*):

1. **The feed library**, `feeds.lua`: a feed read in any of the four
   formats, a site's feed found from its address, OPML read and written,
   and a feed asked for again only when it changed. Music's podcasts,
   Automations' "a feed has something new" and Xavier want it.
2. **The Article Kit**, `user/kits/article/`, in C: a web page's article
   found and taken out of its page, Readability's way, as Markdown with its
   facts (headline, byline, date, lead picture). Xavier summarising a link,
   Automations saving a page and, later, JetSki's reader mode want it.

---

## What was looked for first

Diego remembered a News design. **There is none in the tree.** Searched on
6 December 2026: every file in `docs/` and `book/` for news, RSS, Atom,
feed reader, newsreader, JSON Feed, reader mode and Readability; the
history in `docs/state-history.md`; and `git log --all` for those words in
commit messages and in the names of files deleted since. What turned up:

- **The roadmap's line from today** (`roadmap.md`, *A News app - WANTED 6
  December 2026*), which this document answers.
- **`docs/player.md`**, Music's design, which leaves podcasts out because
  "subscriptions are a feed reader, which does not exist". This is that
  feed reader, and the feed library is what podcasts will stand on.
- **Kosmos Mobile's prototype** (`docs/mobile.html`, 25 October), where
  "news" means mail and messages held for *the post*, a batch delivered at
  times the person chooses. It has no reader. It does have one idea worth
  keeping, and News keeps it: **nothing is endless**. Today has a last line
  that says it is the last.
- The book's logbook mentions that libxml2 reads "feeds, SVG pictures and
  XSLT" for WebKit, which is WebKit's own business and is used here by
  nothing.

So this starts from Apple's two screenshots and from what Kosmos already
supplies.

---

## Feature set

### Today

1. **Today, the first page**: the date and when News last looked, then
   - **Top Stories**: one large card and four smaller ones, each with the
     publication's mark, the headline, how long ago and who wrote it, and a
     picture where the story has one;
   - **Most Covered**: up to nine stories as a numbered list in three
     columns - the stories the most publications you follow wrote about in
     the last twelve hours (decision 7);
   - **a row per section** you read: Technology, Science, World and the
     rest, four cards each, the sections in the order you read them;
   - **a row per topic** you follow (below);
   - **the end**: "You're up to date - nothing new since 7:40", and the
     page stops there.
2. **A card opens its story** with a click or Return. Its ⋯ button (and a
   right-click) offers Save Story, Share…, Open in JetSki, Show Channel,
   Less From This Channel and Mute Channel.
3. **Read stories are dimmed** wherever they appear, and a story already
   seen at the top of Today moves down the next time.
4. **Today is ready when the window opens.** The stories and their
   pictures were fetched in the background, so opening News draws the
   whole first screen from the disk and asks the network nothing.
5. **It works offline**: everything fetched is kept, and the articles of
   the top stories are fetched ahead, so a train without signal still has
   today's news to read.

### Reading a story

6. **The reader**: the window shows the article in place of Today, with a
   back button. At the top, the publication's mark; then the headline in
   the serif's bold, the summary under it in the sans, the date, a
   Follow button for the channel; the lead picture with its caption and
   credit; the byline; and the text in a serif column about 66 characters
   wide, centred, with its sub-headings, quotations, lists and pictures.
7. **The tools** in the header: thumbs up and thumbs down (they teach
   Today, below), text size, Save, Share and Open in JetSki, and ⋮.
8. **Text size**: seven steps from 85% to 160%, remembered; the column
   widens with the text so a line stays about 66 characters.
9. **Pictures appear as they arrive**, each in a box of its final size,
   tinted with its own average colour, so nothing below it jumps.
10. **Links in the article open in JetSki**; hovering one shows its
    address at the foot of the window.
11. **Select and copy** the text, as anywhere in Kosmos.
12. **When the article cannot be taken out** - a page that is all script,
    a paywall, a video page - the reader shows what the feed gave (the
    summary and the picture) and a button, Continue in JetSki. News never
    works around a paywall.
13. **Next and previous story** with the arrow keys (Alt-Right, Alt-Left),
    in Today's order.

### Following

14. **Follow a channel** - a publication, a section of one, or a blog -
    from its Follow button, from the Add Channel sheet, or by typing its
    site's address there. News finds the feed in the page
    (`<link rel="alternate">`) or at the usual places (`/feed`, `/rss`,
    `/atom.xml`), and shows the channel's name, mark and newest stories
    before you follow it.
15. **The starter catalogue**: about a hundred real feeds carried in the
    image, by region, section and language, each fetched and checked
    (`docs/news-sources.md`). Add Channel opens on it, the person's region
    first. The person adds to it and removes from it; it is a file they own
    (`/Home/News/Catalogue`).
16. **The region and the languages**, chosen at the first start: a region
    (Uruguay on Diego's machine) preselected from the machine's own time
    zone and never guessed from the network, and Spanish, English or both.
    The region gets a section of its own at the top of the sidebar, two of
    the five Top Stories when it has them, and its row straight after Most
    Covered; the first start offers its channels already ticked, so Today
    is never empty (decision 2).
17. **Follow a topic**: a word or a few - "Raspberry Pi", "Uruguay",
    "fusion" - gathers every story that mentions it, from every channel
    you follow, into a row of its own and a sidebar entry.
18. **A channel's page**: its stories newest first, its mark and
    description, Following, the section it is filed under (changeable),
    and Mute.
19. **Sections** are News's own list: the region's (Uruguay), World,
    Politics, Business, Technology, Science, Health, Sports, Culture, Food. A catalogue channel says its
    section; one you add by address is filed by its feed's categories, and
    you can move it.
20. **Mute a channel** hides it everywhere without unfollowing; **Less From
    This Channel** lowers it in Today.
21. **Import and export** the list of channels as OPML, the file every
    feed reader on every system reads, so a person brings their list from
    elsewhere and takes it away.

### The Library

22. **Saved Stories**: Save keeps the article whole, text and pictures, as
    a file in `/Home/News/Saved` (decision 5). It opens in News, and also
    in Reader and Text Editor, and the system's Search finds it by its
    words.
23. **History**: the stories opened in the last 30 days, newest first,
    with Clear History in ⋮. It never leaves the machine.

### Search

24. **The search field** in the header (Ctrl-F) finds, as the letters are
    typed, grouped: **Channels** (followed and in the catalogue),
    **Topics**, and **Stories** (their headlines, summaries, and the text
    of every article fetched), with accents and case ignored by Search's
    one rule (`docs/search.md`).
25. **A web address typed there** offers to follow the feed found at it.
26. **A search can be followed as a topic** with one press.

### Around the system

27. **Banners for a topic**, when the person asks for them on that topic:
    "Three new stories about fusion". None by default (decision 9).
28. **Automations**: a trigger, *a channel or topic has a new story*, and
    a step, *save a page as an article*.
29. **JetSki**: on a page that has a feed, ⋮ offers Follow in News.
30. **Settings**: how often to look (15 minutes to 4 hours, 30 by
    default), whether to fetch the top articles ahead (on), how long to
    keep stories (30 days), and the Blocking lists used for pictures
    (JetSki's, `docs/adblock.md`).

### Not here, and why

- **Editors' picks, News+ and magazines**: Apple pays for those. A feed is
  what a publication gives every reader.
- **Puzzles, audio stories, Shared with You**: no source for them here.
  Shared with You needs a messages application Kosmos does not have.
- **Local news found from a location**: the region is chosen by the
  person. Narrowing it to a city from Weather's place (`roadmap.md`,
  Weather) is a later step.
- **The wire agencies' own wires**: AFP, Reuters, AP, EFE and DPA publish
  no public feed (`docs/news-sources.md`); their stories arrive through the
  papers that carry them.
- **Comments, accounts, sign-in to a publication**: a subscriber reads in
  JetSki, which keeps the publication's sign-in.

---

## Where the stories come from

**Publishers' feeds.** A feed is a file a site keeps at an address of its
own, listing its newest stories: a headline, a link, a date, a summary,
often a picture and an author, sometimes the whole text. Three formats are
in use and News reads all of them:

| Format | What it is | Read by |
|---|---|---|
| **RSS 2.0** | the common one; `<item>`s in a `<channel>`; pictures as `<enclosure>` or `media:content`; full text in `content:encoded` | the XML Kit, then `feeds.lua` |
| **RSS 1.0** (RDF) | older, still published by some; the same items in RDF | the same |
| **Atom 1.0** (RFC 4287) | the IETF's; `<entry>`s with `<content type="html">` | the same |
| **JSON Feed 1.1** | the same ideas in JSON | `json.lua`, then `feeds.lua` |

Dates come as RFC 822 (`Sun, 06 Dec 2026 09:12:00 -0300`) in RSS and RFC
3339 in Atom and JSON Feed. Both are read, and a date that cannot be read
takes the time the item was first seen.

**What a feed does not give, and what News does about it:**

- **A section.** The catalogue says each channel's section; a channel added
  by address is filed by its items' `<category>` words against a small
  table, Technology for "tech", "gadgets" and so on, and otherwise under
  the section the person picks when following it.
- **Importance.** Apple's editors decide what leads; here Today ranks on
  this machine (*Today's order*, below).
- **Often, the article.** Many feeds give a summary and a link. News then
  fetches the page and takes the article out (the Article Kit). When the
  feed carries the whole text, News uses it and fetches no page at all, so
  one server fewer learns the story was read.

**The sources, checked.** `docs/news-sources.md` is the list, every
address fetched on 6 December 2026: what each feed carries (whole text,
summary or headline), whether it has pictures, its section, region and
language. In short:

- **Wire agencies**: AFP, Reuters, AP, EFE and DPA have **no public feed**
  (403, a closed service, or "No feed available"); Télam's news service is
  gone. ANSA in English, Europa Press, Noticias Argentinas and UN News do
  publish one.
- **Uruguay**: El País (latest, politics, world, and Ovación for sports),
  El Observador and Referí, la diaria, Montevideo Portal, Subrayado,
  Telemundo (Teledoce), Telenoche, Tenfield (whole text), Brecha (whole
  text), Caras y Caretas and MercoPress all have working feeds. Búsqueda,
  Presidencia, Radio Sarandí's news, El Espectador and the AUF have none
  that could be found.
- **The Río de la Plata**: Clarín, La Nación and Infobae (whole text),
  Página/12, Perfil, Ámbito, Olé, Noticias Argentinas.
- **Latin America in Spanish**: BBC Mundo, DW Español, France 24 Español,
  RFI, El País América, UN News. CNN en Español has none.
- **International by section**: BBC, The Guardian, NYT, NPR, Al Jazeera,
  DW, France 24, El País; Ars Technica, The Verge, Wired, Rest of World,
  Xataka; Nature, Quanta, NASA, ScienceDaily; WHO; BBC Sport, Marca.

**The starter catalogue** is a file in the image, `news/catalogue`, in
`tabletext` as `/Home/Preferences` is: one entry per feed with its name,
home, feed address, region, language, section, `reader` field and the date
it was last checked. It is copied to `/Home/News/Catalogue` at the first
start and is the person's from then on: Add to Catalogue and Remove from
Catalogue change it, and a newer image's entries are merged in without
bringing back one the person removed. Which publications go in is Diego's
to approve (decision 2); each one's terms are read before it does.

**Terms.** Where a publisher's feed gives a headline, a summary and a
link, News shows those and Open goes to the publisher's page in JetSki,
unless the publisher's terms allow the reader view; that is the catalogue
entry's `reader` field, `"feed"` until the terms are read and `"page"`
once they allow it. A feed that carries the whole text is read whole in
News, since the publisher put it there to be read. Only `"page"` entries
and whole-text feeds are fetched ahead. A channel a person adds by address
works in the reader on the page they open, as a browser's reader mode
does.

---

## Today's order

Everything here is computed on this machine from what this machine knows.
Nothing is sent anywhere to rank it.

**A story's score** is the sum of:

- **how new it is**, falling by half every six hours;
- **how many channels you follow carried it**: stories about the same
  event are grouped by the words their headlines share (the rare words,
  weighted; two headlines sharing four of them are one event), and an
  event three publications covered ranks above one only one did. The
  group is shown as one card, with "and 2 more" opening the others;
- **what you did**: a thumbs up on a story lifts its channel and section,
  a thumbs down lowers them, a story opened and read past half-way lifts
  them a little, and Less From This Channel lowers it by a fixed step;
- **a picture**, a small lift for the top five places, because a card
  without one looks broken in a large slot;
- **the region**: a story from a channel of the person's region scores as
  if it were three hours newer.

**Top Stories** are the five highest, no more than two from one channel,
and two of them from the region when two regional stories score in the
top twenty.
**Most Covered** is the nine groups with the most channels in the last
twelve hours (decision 7 names it). **Each section's row** is its four
highest, not already shown above.

**Why this story** in a card's ⋯ menu says which of these put it there:
"Covered by 3 channels you follow · Technology, which you read often".

---

## Architecture

```
 News (the window, Lua)  --------------------------------------------.
   reads /Home/News/Today, draws cards; reader: Markdown ->           |
   richtext -> pageset (endless) -> pagedraw, as Mail's plain text    |
      |  win:ask: files read by the window's worker                   |
      |  a pulse from newsd when Today changed                        |
      v                                                               |
 newsd (News's background half, Lua, LOW band)                        |
   on its own clock: feeds.lua, ranking, pictures, articles ahead     |
      |            |                 |                 |              |
      |            |                 |                 +-- notify.lua -> banners
      |            |                 +-- Article Kit (C, new): page -> Markdown
      |            +-- gfx (C): decode, scale, JPEG out (one new door)
      +-- feeds.lua (Lua, new) -- XML Kit (C, expat) / json.lua
      +-- http.lua (feeds) and the Network Kit's download (pictures,
          pages), over the TLS Kit
                    |
                    v
   publishers' feed servers, their pages, their picture hosts
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| A feed fetched, again only if it changed | `http.lua`'s `get` and `get_many` (eight at once, nothing waits on one); it gains `opts.headers` for `If-None-Match` and `If-Modified-Since`, and hands back `ETag` and `Last-Modified` | **grows**, a few lines |
| HTTPS | the TLS Kit, BearSSL, Mozilla's roots | there |
| A picture or a page fetched without its bytes becoming a Lua string | the Network Kit's `net.download` into a region (`download.c`), written to a file with `fs.write_from_at` | there |
| XML read | the XML Kit, `use("/Kosmos/Kits/xml")`, expat; names by namespace URI, so `dc:creator` is found whatever prefix a feed chose; no external entities are ever fetched | there |
| JSON read | `json.lua` | there |
| **Feeds read, found and remembered** | **`feeds.lua`** | **new library** |
| HTML parsed into a tree | hubbub and libdom, NetSurf's, in the image today for the Web Kit (`WEB_LIBS` in the Makefile) | there; kept (decision 4) |
| **An article taken out of a page** | **the Article Kit**, `user/kits/article/` | **new kit** |
| A picture decoded | `picture_decode.c`: PNG, JPEG, GIF and WebP, safe on any thread | there |
| A picture made smaller and written as JPEG | gfx's scaling; JPEG written by `stb_image_write`, which `stb_impl.c` already compiles for PNG. The door `surface:jpeg(quality)` is new | **one door** |
| Text measured and set into lines, with pictures, hyphenation and drop caps | `pageset.lua` with `{ endless = true }`, the page as tall as its text, which Mail's plain text already uses; `pagedraw.lua` draws it | there |
| Styled text | `richtext.lua` | there |
| Markdown read | `mdstyle.lua` and `markdown.lua`; they gain links and pictures (`[a](b)`, `![caption](src "credit")`), which Reader wants too | **grows** |
| The serif and the sans | IBM Plex Serif (regular, italic, bold, bold italic) and IBM Plex Sans, in `assets/fonts` | there |
| Trackers kept out of an article's pictures | `filters.lua`, JetSki's EasyPrivacy rules (`docs/adblock.md`): a picture whose address a rule blocks is never fetched; a 1-by-1 picture is dropped whatever its address | **grows**: a call that answers one address, beside `convert` |
| A window that never waits | `win:ask` (`docs/nowait.md`): every file read by the window's worker | there |
| A worker's news in a window | pulses, `sys.pulse` (`docs/pulses.md`), as `maild` tells Mail | there |
| Banners | `notify.lua` and the notification server | there |
| Links opened | `weblink.lua`, into JetSki | there |
| The sidebar, header, ⋮, cards, sheets | the UI kit and the window manager, as the HIG says (`docs/hig.md` 1.1) | there; a card row is new to the kit if no other window has one by then |
| Search's matching | `index.match`, the one rule (`docs/search.md`); until Search lands, the same fold in `text.lua` | as it lands |
| Saved Stories found by the system's Search | `textof.lua` reads Markdown already | there |
| Share | the clipboard (Copy Link), Mail's composer (Send by Mail), Chat (Send to a Conversation) | there |
| Settings | `prefs.lua`, a News page in the application's own settings sheet | there |

### The feed library - `feeds.lua`, Lua, new

`use("/Kosmos/Libraries/feeds.lua")`. **It holds no connection and keeps
no clock**; it is handed bytes and answers tables, or handed a channel and
answers the request to make. So the same code runs in `newsd`, in Music's
podcast half when there is one, and on the Mac in a host test.

```
feeds.parse(bytes, address)  -> channel, items      any of the four formats
feeds.discover(html, address) -> { feed addresses } <link rel="alternate">, then guesses
feeds.request(channel)       -> headers             If-None-Match, If-Modified-Since
feeds.merge(channel, items, reply) -> new, changed  by guid, then link, then title+date
feeds.opml_read(bytes)       -> { channels }        OPML 1 and 2
feeds.opml_write(channels)   -> bytes
feeds.next_look(channel)     -> seconds             the feed's <ttl> and Cache-Control,
                                                    never sooner than 15 minutes; doubling
                                                    after a failure, up to a day
```

A channel is `{ address, title, home, mark, section, language, etag,
modified, last, failures }`; an item is `{ guid, link, title, summary,
content, author, date, picture, categories }`, every field held to its type
and length, as `richtext` holds a paragraph: a feed is somebody else's
file, and a 40 KB headline is cut to 300 characters before anything sees
it.

**Why Lua.** The bytes are expat's, in C, in the XML Kit. What is left is
mapping elements onto fields, which is the "structure-shaped code" that
costs about 2% in Lua. If a profile ever says otherwise, the loop moves into
C behind the same `use` line.

### The Article Kit - `user/kits/article/`, C, new

`use("/Kosmos/Kits/article")`, one door.

```
article.extract(html, address [, options]) -> markdown, facts | nil, why
  facts: title, byline, published, site, lead = { src, width, height, caption },
         language, words, json_ld (the page's JSON-LD, as text)
article.text(html) -> plain text                 for Search and Xavier
```

**How it finds the article** is Mozilla's Readability, which Firefox's
reader view uses, rewritten in C over hubbub's tree: scripts, styles,
forms and navigation removed; elements whose class or id says comment,
share, related, promo, sidebar or footer removed unless they hold a lot of
text; each paragraph scored by its length and commas, the score given to
its parent and half to its grandparent; the highest-scoring element taken,
with its siblings that score near it; then cleaned of blocks that are
mostly links. Pictures are kept with their captions; `srcset` is read for
the size nearest the column, and `data-src` for pictures a page loads
late. Every address is made absolute.

**The facts** come from the page's JSON-LD (`NewsArticle`: headline,
author, datePublished, image), its Open Graph tags, `<meta name=author>`
and `<time datetime>`, in that order. The kit hands JSON-LD back as text
and `json.lua` reads it, so the kit has no JSON parser of its own.

**What comes out is Markdown**: headings, paragraphs, emphasis, links,
lists, quotations and pictures. No raw HTML passes through, so nothing in
an article can run, style itself or reach anywhere the reader did not
choose. That is the kit's security as much as its format.

**Bounds**: at most 5 MB of HTML, 200,000 nodes and a depth of 512 are
read; past them the kit says so and stops. It allocates with `malloc` and
frees everything before it returns. `tools/test_article.c` runs it on the
Mac (*Steps*, N4).

**Why C.** A page is 100 KB to 2 MB of HTML and thousands of nodes, and
the scoring walks them several times. That is the kind of loop CLAUDE.md
keeps out of Lua, and the tree is hubbub's, in C, already.

**Why a kit.** Xavier wants a link's article to summarise; Automations
wants "save this page"; Search's `textof` takes the tags out of a mail
message's HTML part today, and `article.text` is the one copy of that;
JetSki's reader mode, if Diego wants one, wants exactly this. One door
from the start, and News is its first user.

### `newsd`, News's background half - Lua, new

A program as `maild` is to Mail and `chatd` to Chat: started by the window
manager when News first opens and at login after that, in the LOW band, so
it takes only what the desktop does not want. **Every wait is here.** One
loop over `fs.poll` steps each fetch as a coroutine; nothing waits on one
publisher.

On its clock, for each channel whose `next_look` has come:

1. **Fetch the feed** through `http.get_many`, eight at once, with the
   channel's `If-None-Match` and `If-Modified-Since`. Most answers are
   304, a few hundred bytes.
2. **Merge** the new items into the store (`feeds.merge`).
3. **For each new item with a picture**: download it into a region and a
   file, decode it, scale it to the card's size (720 by 405, cropped to
   16:9 around its centre; twice that at a 200% scale), write it as JPEG
   at quality 80, about 35 KB, and note its average colour for the
   placeholder. The original is not kept.
4. **Rank** (*Today's order*) and write `/Home/News/Today`.
5. **Fetch ahead** the articles of Top Stories and of each section's row,
   about 20, when Settings allow (decision 6) and only for channels whose
   catalogue entry says `reader = "page"`: the page downloaded, the
   Article Kit run, the Markdown kept in the cache with its lead picture.
6. **Pulse the window**, if it is open, once.
7. **Topics with banners on**: a banner when new stories match, at most
   one per topic an hour.

It answers `/Running/newsd` in tables, as `maild` does: `status` (what each
channel is doing), `look` (look now: the refresh button), `follow`,
`unfollow`, `article` (fetch this story's article now, for a story opened
that was not fetched ahead).

### News, the window - Lua, new

The window reads, draws and asks. It never fetches a feed. Reading a file
goes through `win:ask`, so the window is never stopped by the disk; a
pulse from `newsd` makes it read Today again on its next pass.

**The reader** turns the article's Markdown into a `richtext` document -
headings, body, quotation, caption and list styles in IBM Plex Serif and
Sans - and sets it with `pageset` on a page as wide as the column and as
tall as the text, as Mail sets a plain-text message, then draws it with
`pagedraw`. The headline block above it (mark, headline, summary, date,
Follow, lead picture, byline) is the same document's first paragraphs in
their own styles, so it scrolls with the text.

### What is kept, and where

| What | Where | Kept |
|---|---|---|
| Channels followed, with section, mute and the Less step | `/Home/News/Following.opml` (OPML 2.0; `category` holds the section) | until unfollowed |
| A channel's state: ETag, Last-Modified, last look, failures | `/Home/News/Channels/<id>`, a small file of `key=value` lines | with the channel |
| Stories | `/Home/News/Stories/<channel id>`, one file per channel, its items newest first, tab-separated fields, rewritten when it changes | 30 days (Settings) |
| Today, ready to draw | `/Home/News/Today`: about 200 rows of what a card shows - headline, channel, age, picture file, colour, group size - and the page's sections | rewritten each look |
| Topics | `/Home/News/Topics` | until removed |
| What you did | `/Home/News/Signals`: thumbs, reads, Less, per channel and section | a year, decaying |
| History | `/Home/News/History` | 30 days |
| Saved Stories | `/Home/News/Saved/<headline>.md`, its pictures in a folder beside it | until deleted |
| Card pictures, channel marks | `/Home/Cache/News/Pictures/`, `/Home/Cache/News/Marks/` | 30 days, as Maps keeps its tiles in `/Home/Cache/Maps` |
| Articles fetched | `/Home/Cache/News/Articles/<story id>.md` | 14 days |

**Sizes**, estimated for 40 channels: stories about 2 MB, pictures about 35
KB each and some 300 a day, so about 10 MB a day and 300 MB at 30 days;
articles 5 to 20 KB each. Settings shows the total and Clear Cache. The
cache is the first thing a full disk takes back.

### Data: a region or a message

- **Feed bodies** arrive whole through `http.lua`, as one Lua string handed
  to the XML Kit once. A feed is 20 to 500 KB, fetched every half hour at
  most: a one-shot payload, and the same path Packages' index takes.
- **Pictures and pages** go from the connection into a region and a file
  through `net.download`, and from the file into the decoder through
  `regions.lua`, so their bytes never become Lua strings.
- **Between `newsd` and the window**: a pulse saying Today changed, and
  files. Nothing streams as messages.
- **An article's Markdown**, 5 to 50 KB, crosses once into the window's
  `richtext`: a one-shot payload.

### What is C and what is Lua

C: the XML Kit, the Article Kit, decoding, scaling and writing pictures,
TLS and the network, setting and drawing text. Lua: `feeds.lua`, ranking,
`newsd`'s policy, the window. Every loop over bytes is in C; what Lua
decides is which story, where it goes and when to look again.

### The busiest path: opening Today with 200 stories and their pictures

**Nothing on this path touches the network.** It is all disk, layout and
pictures, and every number below is an estimate for the M700, to be
measured at N3 and written here.

1. **The window opens** and its worker reads `/Home/News/Today`: one file,
   about 80 KB, read by `diskfs` in C. *About 5 ms.*
2. **Its rows are split** into cards, 200 lines of tab-separated fields.
   *About 2 ms in Lua.*
3. **The first frame** lays out what is visible at 1920 by 1080 - the
   five Top Stories, Most Covered and the first section's row, about 17
   cards - each headline measured and wrapped with the sans, and draws
   each picture's box filled with its colour. *About 15 ms*, most of it
   text measured and drawn in C.
4. **Pictures** for the visible cards are decoded from their JPEGs, already
   the card's size, on a thread of the window's own (the Thread Kit), and
   each is drawn as it is ready. A 720 by 405 JPEG is *about 4 ms*; 17 of
   them on two threads are *about 35 ms*.
5. **Scrolling** decodes the next screen's pictures ahead and lets go of
   surfaces two screens away, so the window holds about 60 decoded pictures,
   about 70 MB at 720 by 405, and never 200.

So: **the first frame in about 25 ms, every visible picture in under
100 ms**, against a target of 100 ms and 200 ms. Where the time goes is
picture decoding, which is why `newsd` writes each one at the size it is
drawn: decoding the publisher's 2400-pixel original would be about ten
times as long, every time the window opens.

**The refresh**, in `newsd` in the background, is network-bound: 40
channels, mostly answered 304, eight at once, then perhaps 30 new pictures
downloaded, decoded and written (*about 30 ms each*), and the ranking over
about 1,200 recent stories, grouped by an index of headline words (*about
30 ms in Lua*). It takes seconds and nobody waits for it.

**Opening a story** fetched ahead is the file read, the Markdown made a
document and set: *about 20 ms* for a 1,500-word article. One not fetched
ahead adds the publisher's page over the network and the Article Kit,
*about 10 to 40 ms* for the kit on a 300 KB page; the reader shows the
feed's headline, summary and picture at once and sets the text when it
comes.

### Privacy: which servers learn what

| Who | Learns | Never learns |
|---|---|---|
| **A feed's server** | this machine's address, that something here follows the feed, how often it looks, and Kosmos's name and revision (`http.agent()`) | which stories were read |
| **A publisher's page server** | that this machine fetched that story's page: when it was opened, or when it was fetched ahead (decision 6) | anything about this person: no cookies are ever sent, no scripts run, no sign-in |
| **A picture's host** | that this machine fetched that picture. No `Referer` is sent | which page or story it was for |
| **Trackers in an article** | nothing: a picture an EasyPrivacy rule blocks is never fetched, and 1-by-1 pictures are dropped | |
| **The DNS resolver** | the names of the publishers and their picture hosts | |
| **Kosmos, or any server of ours** | nothing. There is none in the path | |
| **The network in between** | the names in TLS's handshake, and when | the stories |

**What stays on the machine**: what is followed, what was read, thumbs,
topics, history and saved stories. Nothing of it is ever sent. A person
who wants publishers not to see their address uses the VPN
(`docs/vpn.md`), and News goes through it like everything else.

### Security

- **A feed and a page are hostile until read.** expat refuses external
  entities and the billion-laughs shapes; hubbub is an HTML5 parser built
  for the web; the Article Kit has the bounds above; `feeds.lua` holds
  every field to its type and length.
- **Only `http` and `https`** are fetched, redirects at most five; a feed
  over 4 MB and a picture over the decoder's largest side are refused.
- **Nothing in an article runs**: Markdown is all that reaches the reader.
- **`newsd` is handed** the network, `/Home/News`, `/Home/Cache/News` and
  the notification server, and nothing else of `/Home`, the way JetSki's
  network process is kept from `/Home` in private mode (`docs/private.md`).
  Whether `kosmos: needs` can say "this folder only" today is to be checked
  at N2; if not, N2 adds it.

---

## Who else uses the pieces

| Piece | Who else wants it | When |
|---|---|---|
| `feeds.lua` | **Music's podcasts** (`player.md` leaves them out for want of exactly this); **Automations**' trigger *a feed has something new*; **Xavier** reading today's headlines; **JetSki**'s Follow in News | podcasts when Music's turn comes; the trigger at N8 |
| The Article Kit | **Xavier** summarising a link; **Automations** saving a page as Markdown; **Search**'s `textof` for HTML (`article.text`, one copy); **JetSki's reader mode** | `textof` when Search lands; the others when they are built |
| `surface:jpeg` | **the Screen Recorder**'s thumbnails, **Photo**'s export, **Gallery**'s cache, Maps' tiles | whenever one of them needs it |
| Markdown with links and pictures | **Reader**, which today shows neither | at N5 |
| `filters.lua`'s one-address answer | **Mail**'s held pictures, for trackers once allowed | at N5 |

---

## Steps

Each leaves a permanent test, each with a control that fails it alone.
**`tools/newspeer.py`** is the fake world: a Python HTTP server on the Mac,
reached by the guest as `10.0.2.2` as `run_tiles.py`'s is, serving feeds in
all four formats (and broken ones), article pages, pictures, and a
tracker's 1-by-1 picture, answering `ETag` and 304, adding an item when
told, failing when told, and logging every request so a suite can say
what was asked and what was not. Its publications are invented: The
Harbour Light, Meridian Post, Circuit Weekly.

- **N1. `feeds.lua`.** Parsing the four formats, dates in both shapes,
  namespaces by URI, discovery, OPML both ways, merging by guid, the next
  look. **Test**: `tools/test_feeds.lua` on the Mac, over feeds written
  for it and a set of real feeds saved once into `tools/feeds/` (invented
  publications; the shapes of real ones). It needs the XML Kit's core on
  the Mac, which `tools/test_xml.c` already builds; a small host door for
  it is part of N1. **Control**: a feed whose Atom namespace is bound to
  an unusual prefix (`<a:entry>`) must give the same items as the plain
  one; a `--prefix-names` switch that matches by prefix fails exactly that
  check.
- **N2. `newsd`.** Following, the clock, conditional requests, eight at
  once, failures doubling, a 301 updating the stored address, the store's
  files, `/Running/newsd`. **Test**: `x86-news`, a guest suite, follows
  three channels on `newspeer.py`, looks twice and checks in the peer's
  log that the second look was answered 304 with no body; tells the peer
  to add an item and finds it in the store; makes a channel fail and sees
  its next look move out. **Control**: `newspeer.py --ignore-etag` sends
  the whole feed every time, and the suite fails on the bodies it counts.
- **N3. Pictures and Today.** `surface:jpeg`, the card pictures, the
  ranking, `/Home/News/Today`, and the window's Today page with its
  sidebar, Top Stories, Most Covered, section rows and its end. **Test**:
  in `x86-news`, the window opens on Today from the disk with the peer
  stopped, every visible picture drawn; the time from launch to the first
  frame and to the last picture written to the log and held to 100 and
  200 ms on the M700 (QEMU's number only watched for change); the screen
  compared beside `docs/news.html`. `tools/test_newsrank.lua` on the Mac
  holds the grouping and order to fixed stories. **Control**: two
  headlines written to be the same event and one not; a ranker with
  grouping off puts three cards where two belong.
- **N4. The Article Kit.** **Test**: `tools/test_article.c` on the Mac,
  natively, over Mozilla Readability's own test pages (about 130 saved
  pages and the article each should give, fetched into `build/downloads`
  and checked by their sums, as test262 is) and pages of our own for
  JSON-LD, `srcset`, late pictures and captions: the words must match the
  expected article's to 90% on at least 90% of the pages, and every fact
  page must give its facts. **Control**: scoring switched off
  (`ARTICLE_NO_SCORE`) takes the whole body, navigation and all, and the
  match falls below the line.
- **N5. The reader.** Markdown with links and pictures in `mdstyle.lua`,
  the reader's styles, the headline block, text size, pictures arriving
  into fixed boxes, links into JetSki, copy, and trackers kept out.
  **Test**: in `x86-news`, a story opens from the peer's page; the column
  is drawn in the serif; Larger Text widens it; the peer's log shows the
  tracker's picture **never requested**; a link opens JetSki at its
  address; the screen compared beside the mockup. **Control**: with
  Blocking's lists off the tracker's picture is requested, and the check
  fails.
- **N6. Following, the region and the catalogue.** Add Channel with the
  catalogue, an address discovered, channel pages, sections, topics, Mute
  and Less, OPML import and export, the first start's region, languages and
  ticked channels, Add to and Remove from Catalogue. The real catalogue is
  written from `docs/news-sources.md`, each publisher's terms read and its
  `reader` field set, and `tools/news_sources.py` written to check every
  entry again before a release (by hand; it needs the internet). **Also
  tested**: with the region Uruguay, two of Today's five Top Stories come
  from the peer's channels marked `uy` when they exist, and none when the
  region is none; a catalogue entry removed by the person stays removed
  after a newer catalogue is merged. **Test**: in `x86-news`, a
  site address on the peer is typed and its feed found; an OPML file is
  imported and its channels appear filed in their sections; a topic
  gathers the stories that name it. **Control**: a page whose feed link is
  relative (`href="/feed.xml"`) must be found; discovery that does not
  resolve against the page's address fails it.
- **N7. The Library and Search.** Save as Markdown with its pictures,
  History and Clear History, the header's search over channels, topics
  and stories, Share, Open in JetSki, next and previous. **Test**: a story
  saved is a `.md` that Reader opens, and that `textof` reads; a search
  for a word only in an article's text finds it; Clear History leaves the
  file empty. **Control**: a word with an accent in the article searched
  without it (`Montevideo` in "montevídeo"'s place) must match, and a
  search that does not fold fails it.
- **N8. Around the system.** Banners for topics, the Automations trigger
  and step, JetSki's Follow in News, Settings and the cache's size.
  **Test**: a topic with banners on gets one banner for three new stories
  and none for the next ten minutes; an automation on *a channel has a new
  story* runs once per new story. **Control**: the peer adds the same item
  twice with one guid; a merge by link alone gives two banners.

---

## Decisions - agreed

**Agreed 6 December 2026, all eleven as recommended** (Diego: "all recomendations are yes").

1. **Where the stories come from.** *Recommended*: **publishers' feeds,
   followed by the person, with a starter catalogue in the image.** It is
   what every independent reader does (NetNewsWire, Feedly, Reeder), it
   needs no server of ours, and nobody but each publisher learns anything.
   *Alternatively*: **a Kosmos news server** that collects feeds and ranks
   them for every Kosmos machine, which makes Today the same for everyone
   and lets ranking use what other people read, at the price of running a
   server and of it learning what every Kosmos user reads. *Or*: **only
   what the person adds**, no catalogue, which starts every person on an
   empty page.

2. **The starter catalogue and the region.** *Recommended*: **the
   checked list in `docs/news-sources.md`, Spanish and English, with the
   region chosen at the first start** and Uruguay first on Diego's
   machine: its section at the top, two of five Top Stories, its channels
   ticked at the first start, then the Río de la Plata, Latin America and
   the international outlets by section. Diego strikes or adds entries
   before N6; each one's terms are read then and its `reader` field set.
   *Alternatively*: **no region weighting**, the region only a section
   like any other; *or* **the region guessed from the network's address**,
   which would mean asking a server where this machine is, and is not
   recommended.

3. **How an article is drawn.** *Recommended*: **Kosmos's own text
   engine** - the Article Kit's Markdown set by `pageset` and drawn by
   `pagedraw`, as Mail sets plain text. It opens at once, works on every
   image and both architectures, costs a few megabytes, and looks like
   Kosmos: the same serif as Write, the same text size steps. What it
   gives up: an article's own fonts and layout, and tables or embedded
   charts beyond what Markdown carries (a table becomes Markdown's table;
   an embedded chart becomes its picture or its link). *Alternatively*:
   **a WebKit view**, the cleaned article as HTML with News's stylesheet,
   scripts off, as Mail will show HTML: richer layout, but WebKit's image
   (208 MB read, 270 MB more memory, x86-64 only today) for every reader.

4. **Where extraction runs.** *Recommended*: **the Article Kit in C, over
   hubbub and libdom**, which are in the image already. When Mail moves to
   WebKit (`docs/mailweb.md`), NetSurf's layout leaves the image; hubbub
   and libdom stay, for this kit, at a few hundred kilobytes.
   *Alternatively*: **Readability.js itself, run in WebKit's
   JavaScriptCore**, which is the reference implementation but needs the
   WebKit image for every story. *Or*: **only what the feed carries**, no
   page fetched at all: the most private, and a summary of two lines for
   most stories.

5. **How a saved story is kept.** *Recommended*: **a Markdown file with a
   small header** (headline, publication, address, date, byline) and its
   pictures in a folder beside it: Reader, Text Editor and Search read it
   already, it is plain text a person can open in fifty years, and it is
   what the reader draws anyway. *Alternatively*: **a Write document**,
   which keeps styles exactly but needs Write to read; *or* **News's own
   format**.

6. **Fetching articles ahead.** *Recommended*: **on, for about 20 stories a
   look** (Top Stories and each section's first cards), so a story opens
   in 20 ms and reads offline. The cost: those publishers see a fetch for
   stories the person may not open. A switch in Settings turns it off.
   *Alternatively*: **off**, every article fetched when opened, a second
   or so each on a good connection.

7. **The list under Top Stories.** Apple calls it Trending and fills it
   from what its readers read. Kosmos cannot know that and should not try.
   *Recommended*: **Most Covered**, the stories the most channels you
   follow wrote about in twelve hours, named for what it is.
   *Alternatively*: keep the name **Trending** with the same meaning; *or*
   **Latest**, the newest nine.

8. **One background worker for every feed.** *Recommended*: **`newsd`,
   News's own**, now, with everything generic in `feeds.lua`, so a second
   follower costs only its own policy. When Music's podcasts are built,
   `newsd` becomes `feedd`, the one fetcher for every feed whichever
   application follows it, and the question of a C server with a declared
   shape is asked then, with two users in front of it. *Alternatively*:
   **`feedd` from the start**, a system server in C speaking
   `feedproto.h`, designed for users that do not exist yet.

9. **Banners.** *Recommended*: **none by default; per topic when asked**,
   at most one per topic an hour. A feed has no "breaking" flag, and a
   banner per story from 40 channels would be noise. *Alternatively*:
   per channel as well.

10. **When to build it.** *Recommended*: **after the agreed queue**: the
    Release 1 work on Wi-Fi and Bluetooth, then Remote Terminal, Transfer,
    Chat and Mail, then Write's next steps (`roadmap.md`), with the design
    agreed now so nothing is lost. *Alternatively*: **N1 to N5 in Release
    1**, as an application people trying Kosmos would open on the first
    day; about a week of steps, none touching Nebula, a driver or a server.

11. **The name.** *Recommended*: **News**, as Kosmos names Mail, Music and
    Maps for what they are. *Alternatively*: a name of its own.

---

## Sources

- RSS 2.0 Specification, RSS Advisory Board (2009 revision).
- RSS 1.0 (RDF Site Summary) Specification, 2000.
- RFC 4287, The Atom Syndication Format; RFC 5005, Feed Paging.
- JSON Feed Version 1.1, jsonfeed.org.
- OPML 2.0 Specification, opml.org.
- RFC 9110 and RFC 9111, HTTP semantics and caching: `ETag`,
  `If-None-Match`, `Last-Modified`, `If-Modified-Since`, 304.
- Mozilla's Readability (`github.com/mozilla/readability`), Apache 2.0:
  the algorithm the Article Kit follows and the test pages N4 runs.
- schema.org `NewsArticle`; the Open Graph protocol.
- Apple News on macOS, Diego's two screenshots of 6 December 2026, for
  the shape of the windows.
