-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The feed library on the Mac (`user/lib/feeds.lua`, `docs/news.md` N1).
--
--   build/host/test_xml tools/test_feeds.lua tools/feeds [--prefix-names]
--
-- Run by `test_xml`, which hands the XML Kit's Lua door to this script as
-- `XML_KIT`, exactly as the image links it. Over the feeds in
-- `tools/feeds/`, written for this test in the shapes real feeds have -
-- the publications are invented (The Harbour Light, Meridian Post, Circuit
-- Weekly, Science Letters, Plaza Portal):
--
--   - RSS 2.0 with no namespaces and its pictures as `<enclosure>`; with
--     Google's sitemap images, Media RSS at three widths, and HTML in its
--     descriptions; WordPress's whole text in `content:encoded`; a picture
--     only inside the description, beside a tracker's 1-by-1;
--   - RSS 1.0 (RDF), RSS 1.0's vocabulary the default namespace;
--   - Atom with HTML, XHTML and plain text constructs, a relative link,
--     and a date that does not read;
--   - JSON Feed 1.1 and 1.0;
--   - windows-1252, a malformed feed, an entity bomb, an external entity,
--     a page that is not a feed;
--   - dates in both shapes, addresses resolved, fields held to their
--     lengths, merging by guid, link and title, 304, the next look, OPML
--     both ways and discovery.
--
-- **The control** is the Atom feed again with its namespace bound to `a:`
-- (`circuit-weekly-prefixed.atom`): it must give exactly what the plain one
-- gives. `--prefix-names` reads names by the prefix a feed wrote, and fails
-- exactly that check. Without the switch, the test also runs every feed
-- that way itself and requires that the prefixed Atom is the only one it
-- changes - so the control is held every run, not only when remembered.

local dir = arg[1] or "tools/feeds"
local prefix_names = arg[2] == "--prefix-names"

local loaded = {}

use = function(path)
  if path == "/Kosmos/Kits/xml" then return XML_KIT end

  local lib = path:match("^/Kosmos/Libraries/(.+)$")

  if lib then
    loaded[lib] = loaded[lib] or dofile("user/lib/" .. lib)
    return loaded[lib]
  end

  error("no " .. path .. " on the Mac")
end

local feeds = use("/Kosmos/Libraries/feeds.lua")

feeds.PREFIX_NAMES = prefix_names

local checks, failed = 0, 0

local function ok(what, cond, detail)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local function read(name)
  local f = assert(io.open(dir .. "/" .. name, "rb"))
  local s = f:read("a")

  f:close()
  return s
end

local function parse(name, address)
  return feeds.parse(read(name), address or ("https://feeds.example/" .. name))
end

local function list(t) return table.concat(t or {}, "|") end

--------------------------------------------------------------------------
-- Dates.
--------------------------------------------------------------------------

local DATES = {
  { "Sun, 06 Dec 2026 09:12:00 -0300", 1796559120 },
  { "Sun, 06 Dec 2026 12:12:00 +0000", 1796559120 },
  { "Sun, 06 Dec 2026 12:12:00 GMT", 1796559120 },
  { "06 Dec 2026 12:12:00 Z", 1796559120 },
  { "Sun,  6 Dec 2026 07:12:00 EST", 1796559120 },
  { "Sun, 06 Dec 2026 12:12 UT", 1796559120 },
  { "Sun, 06 Dec 26 09:12:00 -0300", 1796559120 },
  { "Sun, 06 Dec 2026 12:12:00", 1796559120 },        -- no zone: UTC
  { "Fri, 31 Dec 1999 23:59:59 +0000", 946684799 },
  { "Sat, 28 Feb 2026 20:00:00 -0300", 1772319600 },
  { "2026-12-06T09:12:00-03:00", 1796559120 },
  { "2026-12-06T12:12:00Z", 1796559120 },
  { "2026-12-06t12:12:00z", 1796559120 },
  { "2026-12-06T12:12:00.250Z", 1796559120 },
  { "2026-12-06 12:12:00+00:00", 1796559120 },
  { "2026-12-06T17:42:00+0530", 1796559120 },
  { "2026-12-05", 1796428800 },
  { "  2026-12-05  ", 1796428800 },
  { "yesterday", nil },
  { "2026-13-01T00:00:00Z", nil },
  { "Sun, 06 Foo 2026 12:12:00 GMT", nil },
  { "", nil },
}

for _, d in ipairs(DATES) do
  local got = feeds.date(d[1])

  ok(("the date %q is %s"):format(d[1], tostring(d[2])), got == d[2], got)
end

ok("a date that is not text is nil", feeds.date(42) == nil and feeds.date(nil) == nil)

--------------------------------------------------------------------------
-- Addresses read against others (RFC 3986 5.4's examples, and a feed's).
--------------------------------------------------------------------------

local BASE = "http://a/b/c/d;p?q"
local RESOLVE = {
  { "g", "http://a/b/c/g" }, { "./g", "http://a/b/c/g" }, { "g/", "http://a/b/c/g/" },
  { "/g", "http://a/g" }, { "//g", "http://g" }, { "?y", "http://a/b/c/d;p?y" },
  { "g?y", "http://a/b/c/g?y" }, { "#s", "http://a/b/c/d;p?q#s" }, { "g#s", "http://a/b/c/g#s" },
  { ";x", "http://a/b/c/;x" }, { ".", "http://a/b/c/" },
  { "./", "http://a/b/c/" }, { "..", "http://a/b/" }, { "../g", "http://a/b/g" },
  { "../..", "http://a/" }, { "../../g", "http://a/g" }, { "../../../g", "http://a/g" },
  { "/./g", "http://a/g" }, { "g/../h", "http://a/b/c/h" }, { "g;x=1/../y", "http://a/b/c/y" },
  { "https://other.example/x", "https://other.example/x" },
}

for _, r in ipairs(RESOLVE) do
  local got = feeds.resolve(BASE, r[1])

  ok(("%q against %s is %s"):format(r[1], BASE, r[2]), got == r[2], got)
end

ok("an address on a site with no path gains its slash",
   feeds.resolve("https://site.example", "feed.xml") == "https://site.example/feed.xml")
ok("javascript: is not a web address",
   feeds.web_address("https://site.example/", "javascript:alert(1)") == nil)

--------------------------------------------------------------------------
-- RSS 2.0, the shape with no namespaces at all.
--------------------------------------------------------------------------

do
  local ch, items = parse("harbour-light.rss", "https://harbour-light.example/rss/latest")

  ok("The Harbour Light is read", ch ~= nil, items)
  ch, items = ch or {}, items or {}
  ok("its channel: title, home, format",
     ch.title == "The Harbour Light - Latest" and ch.home == "https://harbour-light.example"
     and ch.format == "rss", ch.title)
  ok("three items", #items == 3, #items)

  local a = items[1] or {}

  ok("the first item's title", a.title == "Port authority opens the new north quay to container ships", a.title)
  ok("its link and guid", a.link == "https://harbour-light.example/city/port-authority-opens-the-new-north-quay"
     and a.guid == a.link, a.link)
  ok("its date, RFC 822 in UTC", a.date == 1796587180, a.date)
  ok("its picture, the enclosure, query and all",
     a.picture == "https://imgs.harbour-light.example/dims4/default/6922d08/crop/1000x625+0+0/resize/1200x750!/quality/90/?url=https%3A%2F%2Fstore.example%2Fquay.jpeg",
     a.picture)
  ok("its author, RSS's <author> holding a name", a.author == "Nora Lindqvist", a.author)
  ok("its summary, plain", a.summary == "The quay, three years in the building, took its first ship on Sunday morning, a day ahead of the timetable.", a.summary)
  ok("its category", list(a.categories) == "City", list(a.categories))
  ok("no content when the feed gave a summary only", a.content == nil)
  ok("an entity in a title decoded", (items[3] or {}).title == "Fish & chips prices up 12% since spring",
     (items[3] or {}).title)
  ok("an item without a picture has none", (items[3] or {}).picture == nil)
end

--------------------------------------------------------------------------
-- RSS 2.0 with five namespaces, Google's images and Media RSS.
--------------------------------------------------------------------------

do
  local ch, items = parse("meridian-post.rss")

  ch, items = ch or {}, items or {}
  ok("Meridian Post: title, language, its ttl in seconds, self",
     ch.title == "Meridian Post" and ch.language == "es" and ch.ttl == 3600
     and ch.self == "https://meridianpost.example/feeds/articles/", ch.ttl)

  local a, b = items[1] or {}, items[2] or {}

  ok("a CDATA title with accents", a.title == "Se suspendieron los playoffs del fútbol femenino", a.title)
  ok("a guid that is not a link is the guid, and the link is <link>",
     a.guid == "meridianpost.example.161872" and a.link == "https://meridianpost.example/deporte/2026/12/playoffs/")
  ok("a date at -0300", a.date == 1796559120, a.date)
  ok("the picture from Google's sitemap image, by namespace",
     a.picture == "https://meridianpost.example/media/photos/cache/playoffs_1440w.webp", a.picture)
  ok("a summary from HTML, tags out, blocks spaced",
     a.summary == "La Mesa Ejecutiva paró la definición hasta que el Tribunal resuelva una protesta. "
                  .. "La suspensión se mantendrá hasta que el Tribunal se pronuncie. Continuar leyendo...",
     a.summary)
  ok("two categories, CDATA", list(a.categories) == "Fútbol femenino|Deporte", list(a.categories))
  ok("Media RSS: the widest picture, the video passed over",
     b.picture == "https://meridianpost.example/media/clasico_1440.jpg", b.picture)
  ok("dc:creator is the author", b.author == "Lucía Ferreira", b.author)
end

--------------------------------------------------------------------------
-- WordPress's whole text, and the Syndication module's period.
--------------------------------------------------------------------------

do
  local ch, items = parse("harbour-weekly.rss")

  ch, items = ch or {}, items or {}
  ok("hourly, twice: a look every half hour", ch.ttl == 1800, ch.ttl)

  local a = items[1] or {}

  ok("the whole text kept as content", a.content and #a.content > 5000
     and a.content:find("<p>Paragraph 59 of", 1, true) ~= nil, a.content and #a.content)
  ok("the summary is the description, its entity decoded",
     a.summary == "Que el domingo el partido volvería a ser la primera fuerza lo habían previsto los sondeos […]",
     a.summary)
  ok("the CDATA creator", a.author == "Bárbara Sch", a.author)
end

--------------------------------------------------------------------------
-- A picture only in the description, and a guid for a link.
--------------------------------------------------------------------------

do
  local ch, items = parse("plaza-portal.rss")

  ch, items = ch or {}, items or {}
  ok("the channel's mark from <image>", ch.mark == "http://services.plaza.example/rss.gif", ch.mark)

  local a, b = items[1] or {}, items[2] or {}

  ok("the picture from the description's <img>, not the tracker's 1-by-1",
     a.picture == "https://images.plaza.example/news/_W620/905778.jpg", a.picture)
  ok("a tracker's 1-by-1 alone is no picture", b.picture == nil, b.picture)
  ok("a permalink guid stands for a missing link",
     b.link == "https://www.plaza.example/auc.aspx?984392", b.link)
  ok("a two-digit year and a named zone", b.date == 1796554800, b.date)
  ok("RSS's author: the name in brackets", b.author == "Redacción Plaza", b.author)
end

--------------------------------------------------------------------------
-- RSS 1.0, in RDF, its vocabulary the default namespace.
--------------------------------------------------------------------------

do
  local ch, items = parse("science-letters.rdf")

  ok("Science Letters is read", ch ~= nil, items)
  ch, items = ch or {}, items or {}
  ok("the RDF channel", ch.format == "rdf" and ch.title == "Science Letters"
     and ch.home == "https://scienceletters.example/" and ch.language == "en", ch.title)
  ok("its mark from the RDF image", ch.mark == "https://scienceletters.example/rss.png", ch.mark)
  ok("two items, outside the channel as RDF has them", #items == 2, #items)

  local a, b = items[1] or {}, items[2] or {}

  ok("the guid is rdf:about", a.guid == "https://scienceletters.example/articles/d41-0001", a.guid)
  ok("Dublin Core's date alone", a.date == 1796428800, a.date)
  ok("Dublin Core's creator", a.author == "Davina Castell", a.author)
  ok("content:encoded kept", a.content and a.content:find("doi:10.0000/d41-0001", 1, true) ~= nil)
  ok("a description and a date-time", b.summary == "Reefs off the coast recovered in four years."
     and b.date == 1796373000, b.date)
end

--------------------------------------------------------------------------
-- Atom, and the same Atom with its namespace bound to `a:`.
--------------------------------------------------------------------------

local function atom_view(name)
  local ch, items = parse(name, "https://circuitweekly.example/rss/index.xml")

  if not ch then return "unread: " .. tostring(items) end

  local out = {}

  for _, k in ipairs({ "format", "title", "home", "self", "mark", "language", "description", "ttl" }) do
    out[#out + 1] = tostring(ch[k])
  end

  for _, it in ipairs(items) do
    out[#out + 1] = table.concat({ tostring(it.guid), tostring(it.link), tostring(it.title),
                                   tostring(it.date), tostring(it.author), tostring(it.picture),
                                   tostring(it.summary), tostring(it.content), list(it.categories) }, "\n")
  end

  return table.concat(out, "\n--\n"), ch, items
end

do
  local plain_view, ch, items = atom_view("circuit-weekly.atom")

  ch, items = ch or {}, items or {}
  ok("Circuit Weekly: an Atom channel", ch.format == "atom" and ch.title == "Circuit Weekly"
     and ch.home == "https://circuitweekly.example" and ch.language == "en-US", plain_view:sub(1, 200))
  ok("the icon, its &amp; read", ch.mark == "https://platform.circuitweekly.example/rss-large.png?w=150&h=150&crop=1",
     ch.mark)
  ok("three entries", #items == 3, #items)

  local a, b, c = items[1] or {}, items[2] or {}, items[3] or {}

  ok("an HTML title, its character reference decoded",
     a.title == "A shop for assistants, inside the phone’s store", a.title)
  ok("the published date at -05:00", a.date == 1796584319, a.date)
  ok("categories by term, the same one once", list(a.categories) == "AI|Phones", list(a.categories))
  ok("the picture from the content's <img>, its &amp; read",
     a.picture == "https://platform.circuitweekly.example/uploads/store.jpg?quality=90&strip=all", a.picture)
  ok("the author's name", a.author == "Terrence O’Byrne", a.author)
  ok("a text title with < in it", b.title == "Why 2 < 3 matters for chips", b.title)
  ok("a relative link made absolute", b.link == "https://circuitweekly.example/chips/1051070/two-less-than-three",
     b.link)
  ok("XHTML content made HTML again",
     b.content == '<p>Smaller <em>is</em> faster.</p><img src="pictures/die.png" width="640"></img>', b.content)
  ok("XHTML's relative picture against the entry's link",
     b.picture == "https://circuitweekly.example/chips/1051070/pictures/die.png", b.picture)
  ok("a summary made from the content when there is none", b.summary == "Smaller is faster.", b.summary)
  ok("a date that does not read is nil", c.date == nil and c.title == "Third entry, no date that reads", c.date)

  local prefixed_view = atom_view("circuit-weekly-prefixed.atom")

  -- **The control**: names by URI, so `a:` reads as the plain one does.
  ok("the Atom feed with its namespace bound to a: gives the same channel and items",
     prefixed_view == plain_view, prefixed_view:sub(1, 300))
end

--------------------------------------------------------------------------
-- JSON Feed.
--------------------------------------------------------------------------

do
  local ch, items = parse("meridian-post.json", "https://meridianpost.example/feed.json")

  ok("JSON Feed 1.1 is read", ch ~= nil, items)
  ch, items = ch or {}, items or {}
  ok("its channel", ch.format == "json" and ch.title == "Meridian Post - JSON"
     and ch.home == "https://meridianpost.example/" and ch.mark == "https://meridianpost.example/icon.png"
     and ch.language == "es-UY", ch.title)

  local a, b = items[1] or {}, items[2] or {}

  ok("an item: id, url, title, date", a.guid == "mp-2001" and a.link == "https://meridianpost.example/2026/12/rambla/"
     and a.title == "La rambla tendrá ciclovía en 2027" and a.date == 1796559120, a.date)
  ok("its summary, content, tags, 1.1's authors",
     a.summary == "Doce kilómetros, de punta a punta." and a.content:find("separados", 1, true)
     and list(a.categories) == "Ciudad|Movilidad" and a.author == "Martín Sosa", a.author)
  ok("a relative image against the item's url", a.picture == "https://meridianpost.example/media/rambla.jpg",
     a.picture)
  ok("content_text kept as text, escaped as HTML, and the feed's author",
     b.content == "Inumet emitió una alerta &lt;amarilla&gt; para el sur."
     and b.summary == "Inumet emitió una alerta <amarilla> para el sur."
     and b.author == "Redacción" and b.date == 1796544000, b.content)

  local ch1, old = parse("circuit-notes.json")

  ch1, old = ch1 or {}, old or {}
  ok("JSON Feed 1.0: a number for an id, author as an object, a fraction of a second",
     (old[1] or {}).guid == "42" and (old[1] or {}).author == "Ada Mbeki"
     and (old[1] or {}).date == 1796122800, (old[1] or {}).date)
  ok("a 1.0 item's picture from its HTML", (old[1] or {}).picture == "https://notes.circuitweekly.example/p.jpg")
  ok("JSON that is not a feed is said", select(2, feeds.parse('{"a":1}', "x")) == "JSON, but not a JSON Feed")
end

--------------------------------------------------------------------------
-- Encodings, and what is refused.
--------------------------------------------------------------------------

do
  local ch, items = parse("plaza-cp1252.rss")

  ok("windows-1252 made UTF-8", ch and items[1] and items[1].title == "Café “Central” reabre"
     and items[1].summary == "Con menú nuevo – y precios viejos.", items and items[1] and items[1].title)

  local nope, why = parse("broken.rss")

  ok("a malformed feed is refused with where", nope == nil and tostring(why):find("line", 1, true), why)

  nope, why = parse("bomb.rss")
  ok("an entity bomb is refused", nope == nil, why)

  local ext, eitems = parse("external.rss")

  ok("an external entity is never fetched", ext and ext.title == "Outside[]" and #eitems == 1,
     ext and ext.title)

  nope, why = parse("page.html")
  ok("a web page is not a feed", nope == nil and tostring(why):find("not", 1, true), why)

  nope, why = feeds.parse(string.rep(" ", feeds.MAX_BYTES + 1), "x")
  ok("more than 4 MB is refused whole", nope == nil and tostring(why):find("more than", 1, true), why)

  ok("nothing is not a feed", feeds.parse("", "x") == nil and feeds.parse(nil, "x") == nil)

  -- A 40 KB headline, cut to 300 characters on a character's edge.
  local long = string.rep("ñ", 20000)
  local lc, li = feeds.parse("<rss><channel><title>T</title><item><title>" .. long
                             .. "</title><link>https://x.example/a</link></item></channel></rss>", "x")

  ok("a 40 KB headline cut to 300 characters, none broken",
     lc and li[1] and utf8.len(li[1].title) == 300 and #li[1].title == 600,
     li and li[1] and #li[1].title)

  ok("a title of invalid bytes kept as what is valid",
     feeds.cut("ab\255cd", 10) == "abcd", feeds.cut("ab\255cd", 10))

  local many = { "<rss><channel><title>M</title>" }

  for i = 1, feeds.MAX_ITEMS + 50 do
    many[#many + 1] = ("<item><title>%d</title><link>https://x.example/%d</link></item>"):format(i, i)
  end

  many[#many + 1] = "</channel></rss>"

  local mc, mi = feeds.parse(table.concat(many), "x")

  ok("at most a thousand items taken", mc and #mi == feeds.MAX_ITEMS, mi and #mi)
end

--------------------------------------------------------------------------
-- Merging, by guid, then link, then title and date; and 304.
--------------------------------------------------------------------------

local function reply(status, head, body, now)
  return { status = status, head = "HTTP/1.1 " .. status .. " X\r\n" .. (head or ""), body = body,
           now = now }
end

local function rss(items)
  local out = { "<rss><channel><title>Merge</title><link>https://m.example/</link>" }

  for _, it in ipairs(items) do
    out[#out + 1] = "<item>"
    if it.guid then out[#out + 1] = "<guid isPermaLink=\"false\">" .. it.guid .. "</guid>" end
    if it.link then out[#out + 1] = "<link>" .. it.link .. "</link>" end
    if it.title then out[#out + 1] = "<title>" .. it.title .. "</title>" end
    if it.date then out[#out + 1] = "<pubDate>" .. it.date .. "</pubDate>" end
    out[#out + 1] = "</item>"
  end

  out[#out + 1] = "</channel></rss>"
  return table.concat(out)
end

do
  local channel = { address = "https://m.example/feed" }
  local stored = {}
  local first = rss({
    { guid = "g1", link = "https://m.example/1", title = "One", date = "Sun, 06 Dec 2026 10:00:00 GMT" },
    { link = "https://m.example/2", title = "Two", date = "Sun, 06 Dec 2026 11:00:00 GMT" },
    { title = "Three", date = "Sun, 06 Dec 2026 09:00:00 GMT" },
    { title = "Undated" },
  })
  local new, changed = feeds.merge(channel, stored,
                                   reply(200, 'ETag: "v1"\r\nLast-Modified: Sun, 06 Dec 2026 11:00:00 GMT\r\n'
                                         .. "Cache-Control: public, max-age=2400\r\n", first, 1796600000))

  ok("the first look: four new, none changed", new and #new == 4 and #changed == 0, new and #new)
  ok("the server's ETag, Last-Modified and max-age kept",
     channel.etag == '"v1"' and channel.modified == "Sun, 06 Dec 2026 11:00:00 GMT"
     and channel.max_age == 2400 and channel.title == "Merge", channel.etag)
  ok("the store newest first, the undated by when it was seen",
     (stored[1] or {}).title == "Undated" and (stored[2] or {}).title == "Two"
     and (stored[3] or {}).title == "One" and (stored[4] or {}).title == "Three")
  ok("an undated item seen now", (stored[1] or {}).seen == 1796600000)

  local h = feeds.request(channel)

  ok("the next look asks If-None-Match and If-Modified-Since",
     h["If-None-Match"] == '"v1"' and h["If-Modified-Since"] == "Sun, 06 Dec 2026 11:00:00 GMT")

  new, changed = feeds.merge(channel, stored, reply(304, "", "", 1796601800))
  ok("a 304: nothing new, nothing changed, the look noted",
     #new == 0 and #changed == 0 and #stored == 4 and channel.last == 1796601800)

  -- The guid's item's link moved, Two's title changed, Three came again,
  -- and Four is new.
  local second = rss({
    { guid = "g1", link = "https://m.example/1-moved", title = "One", date = "Sun, 06 Dec 2026 10:00:00 GMT" },
    { link = "https://m.example/2", title = "Two, corrected", date = "Sun, 06 Dec 2026 11:00:00 GMT" },
    { title = "Three", date = "Sun, 06 Dec 2026 09:00:00 GMT" },
    { guid = "g4", link = "https://m.example/4", title = "Four", date = "Sun, 06 Dec 2026 12:00:00 GMT" },
  })

  new, changed = feeds.merge(channel, stored, reply(200, 'ETag: "v2"\r\n', second, 1796603600))
  ok("the second look: one new, two changed", #new == 1 and new[1].title == "Four" and #changed == 2,
     #new .. " " .. #changed)
  local function titled(t)
    for _, it in ipairs(stored) do if it.title == t then return it end end
    return {}
  end

  ok("by guid: the item whose link moved is the same item, moved",
     #stored == 5 and titled("One").guid == "g1" and titled("One").link == "https://m.example/1-moved")
  ok("by link: Two corrected in place, not a second item",
     titled("Two, corrected").link == "https://m.example/2" and titled("Two").link == nil)
  ok("by title and date: Three once", (function()
       local n = 0
       for _, it in ipairs(stored) do if it.title == "Three" then n = n + 1 end end
       return n == 1
     end)())
  ok("the store still newest first", (stored[1] or {}).title == "Undated" and (stored[2] or {}).title == "Four")
  ok("the new ETag, and the old Last-Modified forgotten", channel.etag == '"v2"' and channel.modified == nil)
  ok("max-age forgotten when the server stops saying it", channel.max_age == nil)

  local bad, why = feeds.merge(channel, stored, reply(500, "", "oops", 1796607200))

  ok("a failure is said, the store untouched", bad == nil and tostring(why):find("500", 1, true) and #stored == 5,
     why)

  bad, why = feeds.merge(channel, stored, reply(200, "", "<html></html>", 1796607200))
  ok("a 200 that is not a feed is said", bad == nil and tostring(why):find("not a feed", 1, true), why)

  ok("a header value with a line break in it is never sent",
     feeds.request({ etag = '"a"\r\nX-Evil: 1' })["If-None-Match"] == nil)
end

--------------------------------------------------------------------------
-- The next look.
--------------------------------------------------------------------------

ok("the next look: half an hour by default", feeds.next_look({}) == 1800)
ok("never sooner than fifteen minutes", feeds.next_look({ interval = 60, ttl = 60 }) == 900)
ok("a <ttl> of an hour waits an hour", feeds.next_look({ ttl = 3600 }) == 3600)
ok("a max-age of two hours waits two", feeds.next_look({ max_age = 7200 }) == 7200)
ok("one failure doubles it", feeds.next_look({ failures = 1 }) == 3600)
ok("three failures, eight times", feeds.next_look({ failures = 3 }) == 14400)
ok("never longer than a day", feeds.next_look({ failures = 30 }) == 86400)

--------------------------------------------------------------------------
-- OPML, both ways.
--------------------------------------------------------------------------

do
  local channels, why = feeds.opml_read(read("following.opml"))

  ok("an OPML 1.0 export is read", channels ~= nil, why)
  channels = channels or {}
  ok("four channels: the duplicate and the file: address left out", #channels == 4, #channels)

  local by = {}

  for _, c in ipairs(channels) do by[c.address] = c end

  local cw = by["https://circuitweekly.example/rss/index.xml"] or {}

  ok("a folder is the section", cw.section == "Technology" and cw.title == "Circuit Weekly"
     and cw.home == "https://circuitweekly.example", cw.section)
  ok("a category's first part is the section, over its folder",
     (by["https://meridianpost.example/feeds/articles/"] or {}).section == "Uruguay"
     and (by["https://harbour-light.example/rss/"] or {}).section == "World")

  channels[1].id, channels[1].muted, channels[1].less = "cw-1", true, 2
  channels[2].title = 'Quotes "and" <brackets> & ampersands'

  local again = feeds.opml_read(feeds.opml_write(channels, "Following")) or {}
  local same = #again == #channels

  for i, c in ipairs(channels) do
    local a = again[i] or {}

    for _, k in ipairs({ "address", "title", "home", "section", "id", "muted", "less" }) do
      if a[k] ~= c[k] then same = false print("    differs: " .. k .. " " .. tostring(a[k]) .. " " .. tostring(c[k])) end
    end
  end

  ok("written as OPML 2.0 and read back the same, id, mute and less included", same)
  ok("what is written is OPML 2.0", feeds.opml_write({}):find('<opml version="2.0">', 1, true) ~= nil)
  ok("a file that is not OPML is said", select(2, feeds.opml_read("<rss/>")) == "XML, but not OPML: <rss>")
end

--------------------------------------------------------------------------
-- Discovery.
--------------------------------------------------------------------------

do
  local found, how = feeds.discover(read("page.html"), "https://meridianpost.example/es/inicio")

  ok("three feeds named by the page, in its order, against its <base>",
     how == "page" and list(found) == "https://meridianpost.example/feed.xml|"
     .. "https://meridianpost.example/es/atom.xml?x=1&y=2|https://meridianpost.example/feed.json",
     list(found))

  found = feeds.discover(read("page-relative.html"), "https://site.example/news/today.html")
  ok("a relative feed link resolved against the page's address",
     list(found) == "https://site.example/feed.xml", list(found))

  found, how = feeds.discover("<html><head></head></html>", "https://site.example/news/today.html")
  ok("a page naming none: the usual places at the site's root",
     how == "guess" and found[1] == "https://site.example/feed" and #found == #feeds.GUESSES, list(found))
end

--------------------------------------------------------------------------
-- The control, held every run: reading names by the prefix a feed wrote
-- changes the prefixed Atom and nothing else.
--------------------------------------------------------------------------

if not prefix_names then
  local FIXTURES = { "harbour-light.rss", "meridian-post.rss", "harbour-weekly.rss", "plaza-portal.rss",
                     "science-letters.rdf", "circuit-weekly.atom", "circuit-weekly-prefixed.atom",
                     "meridian-post.json", "circuit-notes.json", "plaza-cp1252.rss" }
  local changed = {}

  for _, name in ipairs(FIXTURES) do
    feeds.PREFIX_NAMES = false
    local by_uri = atom_view(name)
    feeds.PREFIX_NAMES = true
    local by_prefix = atom_view(name)

    if by_uri ~= by_prefix then changed[#changed + 1] = name end
  end

  feeds.PREFIX_NAMES = false
  ok("control: reading by prefix changes the prefixed Atom alone",
     list(changed) == "circuit-weekly-prefixed.atom", list(changed))
end

print(("%s: %d checks on the feed library%s, %d failed"):format(failed == 0 and "PASS" or "FAIL", checks,
      prefix_names and " (names by prefix: the control)" or "", failed))
os.exit(failed == 0 and 0 or 1)
