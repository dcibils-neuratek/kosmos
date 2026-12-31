-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Covers kit: an album's or a song's front cover, found on the network
-- when a person asks (`docs/covers.md`, C1 and C3's half).
--
--   local covers = use("/Kosmos/Libraries/covers.lua")
--   local finder = covers.open{ library = lib }
--   finder:find(album)             -- Find cover: this album, asked again
--   finder:find_all(lib:albums())  -- Find covers: every one with none, once
--   while finder:busy() do finder:step() end   -- on the window's clock
--   finder:progress()              -- { done, total, what }
--   finder:asking(album)           -- true while it is the one being asked about
--   finder:said(album)             -- what found.json remembers of it
--   local ask = finder:ask()       -- an uncertain answer, for the sheet
--   finder:choose(ask, i)  finder:none_of_these(ask)
--   finder:remove(album)           -- back to the square, and not again
--   finder:stop()
--
-- **One door** (`CLAUDE.md`, *Kits supply, applications orchestrate*).
-- Music is its first user; Video's films, Tracker's preview of an MP3 and
-- the launcher pad's "now playing" want the same answer for the same file.
-- What it stands on all exists: `http.lua` for HTTPS, `json.lua` for the
-- replies, the image kit (`pictures.lua`) to know the bytes are a picture,
-- and the Library kit, which picks the file up as it picks up `cover.jpg`.
--
-- **The steps of one lookup**:
--
--   1. what to ask: the album's title and artist, or a song's - and for a
--      song with no tags at all, its file name, cleaned (`covers.cleaned`);
--   2. MusicBrainz's search, `/ws/2/release` for an album and
--      `/ws/2/recording` for a song, as JSON;
--   3. the best release group chosen (`covers.choose_release`,
--      `covers.choose_recording`) - certain, uncertain, or nothing;
--   4. the Cover Art Archive's front picture of that group, 500 pixels;
--   5. checked as a picture, written, remembered in `found.json`, and the
--      Library told.
--
-- **What crosses** (`covers.md`): a title and an artist, and nothing else -
-- no path, no machine name, and a file name only when the file has no tags
-- to send instead. MusicBrainz asks for one request a second and an agent
-- that says who is asking; both are kept here (`SPACING_S`, `agent`).
--
-- **Never inside a paint, never a wait on the window's thread.** A lookup
-- is a coroutine, and `step` takes it one pass further: a request yields at
-- every wait on the network, as `http.get_many` does for Mail's pictures,
-- and the second between two requests to MusicBrainz is waited out a pass
-- at a time. The one wait this cannot take away is a name looked up, the
-- first time a minute (`netstream.address`), which Mail and Packages pay
-- the same way.
--
-- **Nothing is asked twice.** `found.json` beside the covers remembers
-- each lookup: the release group found, *none*, or *removed* by the person.
-- Find covers passes over every album it remembers; Find cover on one
-- album is a person asking again, and asks again.
--
-- The host test (`tools/test_covers.lua`) hands `open` a `fetch` that
-- answers from recorded replies, a clock it moves itself, and an `fs` kept
-- in memory - so the choosing, the spacing, the redirects and what is
-- written are held without a network.

local covers = {}

local http = use("/Kosmos/Libraries/http.lua")
local json = use("/Kosmos/Libraries/json.lua")
local files = use("/Kosmos/Libraries/files.lua")
local library = use("/Kosmos/Libraries/library.lua")

covers.MUSICBRAINZ = "https://musicbrainz.org/ws/2/"
covers.ART = "https://coverartarchive.org/"

-- The project's public address, which MusicBrainz asks every client to
-- name in its agent (`musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting`).
covers.PROJECT = "https://github.com/dcibils-neuratek/kosmos"

-- MusicBrainz's rule: one request a second from one client.
local SPACING_S = 1

-- A busy MusicBrainz (503) is asked again this many times, after the wait
-- it names, and then the album is left for the next Find covers.
local BUSY_TRIES = 3

-- The Cover Art Archive answers with a redirect to archive.org, which
-- answers with another to the machine that holds the file: two, measured
-- on 6 December 2026. Three is the most followed, and only to these.
local REDIRECTS = 3
local PICTURE_HOSTS = { "coverartarchive.org", "archive.org" }

-- A cover at 500 pixels is 50 to 150 KB; a reply past this is not one.
local PICTURE_MOST = 4 * 1024 * 1024

-- Up to six candidates on the sheet (`covers.html`).
local CANDIDATES = 6

-- A release that scores under this is not offered at all.
local SCORE_LEAST = 60

--------------------------------------------------------------------------
-- Words.
--------------------------------------------------------------------------

-- Compared as a person reads them: case, punctuation and spacing aside,
-- `&` as "and". Bytes past 127 are kept, so an accent still counts.
function covers.norm(text)
  local t = tostring(text or ""):lower():gsub("&", " and ")

  t = t:gsub("[%c%p]", " "):gsub("%s+", " ")

  return (t:gsub("^ ", ""):gsub(" $", ""))
end

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- What a pair of brackets holds when it is about the upload rather than
-- the song: "(Official Video)", "[HQ]", "(lyrics)".
local NOISE = { "official", "video", "audio", "lyric", "visuali", "hq", "hd", "4k",
                "explicit", "clean", "kbps", "mp3", "flac", "remaster", "version" }

local function noise(inside)
  local t = inside:lower()

  for _, w in ipairs(NOISE) do
    if t:find(w, 1, true) then return true end
  end

  return false
end

--
-- **A file's name, as words to search for** (`covers.md`: "with `-`, `_`,
-- track numbers and '(official video)' taken out"). `"01 - Green Day -
-- Basket Case (Official Video).mp3"` is artist "Green Day", title "Basket
-- Case"; `"basket-case.mp3"` is the title "basket case" and no artist.
--
function covers.cleaned(name)
  local t = tostring(name or ""):match("([^/]*)$")

  t = t:gsub("%.[%w]+$", "")
  t = t:gsub("_", " "):gsub("\u{2013}", "-"):gsub("\u{2014}", "-")
  t = t:gsub("%b()", function(p) if noise(p) then return " " end end)
  t = t:gsub("%b[]", " ")

  -- A track number in front: "01 - ", "01. ", "1 ", "01-".
  t = t:gsub("^%s*%d%d?%d?%s*[%.%-]%s*", ""):gsub("^%s*%d%d?%s+", "")

  local artist, title = t:match("^(.-)%s+%-%s+(.+)$")

  if artist and trim(artist) ~= "" then
    t = title
  else
    artist = nil
  end

  local function words(x)
    x = x:gsub("(%w)%-(%w)", "%1 %2"):gsub("(%w)%-(%w)", "%1 %2")
    return trim(x:gsub("%s+", " "))
  end

  title = words(t)
  artist = artist and words(artist) or nil

  if artist == "" then artist = nil end

  return title, artist
end

-- A value as a URL's query writes it (RFC 3986).
local function escaped(text)
  return (tostring(text):gsub("[^%w%-%._~]", function(c) return ("%%%02X"):format(c:byte()) end))
end

-- A phrase for MusicBrainz's search, which is Lucene: quoted, with what
-- would end the quote taken out.
local function phrase(text)
  return '"' .. trim(tostring(text or ""):gsub('[\\"]', " ")) .. '"'
end

-- "Green Day", or "Simon & Garfunkel": an artist credit as one name.
local function credit(list)
  local out = {}

  for _, c in ipairs(type(list) == "table" and list or {}) do
    out[#out + 1] = tostring(c.name or "") .. tostring(c.joinphrase or "")
  end

  return trim(table.concat(out))
end

local function year_of(date)
  return tonumber(tostring(date or ""):match("^(%d%d%d%d)"))
end

--------------------------------------------------------------------------
-- Choosing.
--------------------------------------------------------------------------

--
-- **How good a release is to take a cover from**, smaller better: an
-- official album of its own first, then an official single or EP, then an
-- official compilation or live record, then anything promotional. A
-- bootleg or a pseudo-release is never offered.
--
local function rank_of(r)
  local status = r.status
  local g = r["release-group"] or {}
  local primary = g["primary-type"]
  local extra = g["secondary-types"]
  local pure = not (type(extra) == "table" and #extra > 0)

  if status == "Bootleg" or status == "Pseudo-Release" then return nil end

  if status == "Official" then
    if primary == "Album" and pure then return 0 end
    if (primary == "Single" or primary == "EP") and pure then return 1 end
    return 2
  end

  return 3
end

-- Earlier first, and a date that is only a year after a full one of the
-- same year; a release with no date last.
local function earlier(a, b)
  return (a or "9999") < (b or "9999")
end

--
-- Releases folded into their release groups - Dookie is one record on forty
-- releases - each group with its best rank, its earliest date at that rank,
-- and the release that date belongs to. Sorted best first.
--
local function groups_of(releases, artist_of)
  local by, list = {}, {}

  for _, r in ipairs(releases) do
    local rank = rank_of(r)
    local g = r["release-group"] or {}

    if rank and g.id then
      local e = by[g.id]
      local better = not e or rank < e.rank or (rank == e.rank and earlier(r.date, e.date))

      if not e then
        e = { group = g.id, score = 0 }
        by[g.id] = e
        list[#list + 1] = e
      end

      e.score = math.max(e.score, tonumber(r.score) or 0)

      if better then
        e.rank, e.date, e.release = rank, r.date, r.id
        e.title, e.country = r.title, r.country
        e.artist = artist_of(r)
        e.year = year_of(r.date)
      end
    end
  end

  table.sort(list, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.date ~= b.date then return earlier(a.date, b.date) end
    return a.group < b.group
  end)

  return list
end

local function cut(list, n)
  local out = {}

  for i = 1, math.min(n, #list) do out[i] = list[i] end

  return out
end

--
-- **An album's answer** from a release search: `{ certain = group }` when
-- the releases whose title and artist are the files' own are all one
-- release group; `{ candidates = list }` when they are several, or when
-- none is exact but something came close; `{}` when nothing did.
--
-- `want` is `{ title, artist }`, the artist nil when the files name none.
--
function covers.choose_release(reply, want)
  local releases = type(reply) == "table" and reply.releases or {}
  local title, artist = covers.norm(want.title), want.artist and covers.norm(want.artist)
  local exact, near = {}, {}

  for _, r in ipairs(type(releases) == "table" and releases or {}) do
    if (tonumber(r.score) or 0) >= SCORE_LEAST then
      local who = credit(r["artist-credit"])

      if covers.norm(r.title) == title and (not artist or covers.norm(who) == artist) then
        exact[#exact + 1] = r
      end

      near[#near + 1] = r
    end
  end

  local function artist_of(r) return credit(r["artist-credit"]) end

  local groups = groups_of(exact, artist_of)

  -- Exact, one group, and the artist was there to match: certain. With no
  -- artist to hold it to, a title alone is a guess and is asked about.
  if #groups == 1 and artist then return { certain = groups[1] } end
  if #groups >= 1 then return { candidates = cut(groups, CANDIDATES) } end

  groups = groups_of(near, artist_of)

  if #groups > 0 then return { candidates = cut(groups, CANDIDATES) } end

  return {}
end

--
-- **Who a title is by, when a file does not say**: the artist with the
-- most recordings of exactly that title in a search, when there are at
-- least three and twice as many as the next - Basket Case is Green Day's
-- eighteen times in a hundred, and nobody else's more than three.
--
function covers.likely_artist(reply, title)
  local recordings = type(reply) == "table" and reply.recordings or {}
  local want = covers.norm(title)
  local count, name = {}, {}

  for _, r in ipairs(type(recordings) == "table" and recordings or {}) do
    if covers.norm(r.title) == want then
      local who = credit(r["artist-credit"])
      local k = covers.norm(who)

      if k ~= "" then
        count[k] = (count[k] or 0) + 1
        name[k] = name[k] or who
      end
    end
  end

  local best, first, second = nil, 0, 0

  for k, n in pairs(count) do
    if n > first or (n == first and best and k < best) then
      best, second, first = k, math.max(second, first), n
    elseif n > second then
      second = n
    end
  end

  if best and first >= 3 and first >= 2 * second then return name[best] end

  return nil
end

--
-- **A song's answer** from a recording search: the release its recording
-- first appeared on (`covers.md`, Q3) - of the recordings whose title, and
-- artist when there is one, are the song's, the release group that ranks
-- best and came out first. Certain when the title and artist came from
-- the file's tags and that group is an official album; otherwise the
-- groups are the candidates, a file name being a guess at best.
--
function covers.choose_recording(reply, want)
  local recordings = type(reply) == "table" and reply.recordings or {}
  local title, artist = covers.norm(want.title), want.artist and covers.norm(want.artist)
  local releases, by_release = {}, {}

  for _, rec in ipairs(type(recordings) == "table" and recordings or {}) do
    local who = credit(rec["artist-credit"])

    if covers.norm(rec.title) == title and (not artist or covers.norm(who) == artist) then
      for _, r in ipairs(type(rec.releases) == "table" and rec.releases or {}) do
        if not by_release[r.id] then
          by_release[r.id] = who
          r.score = r.score or rec.score
          releases[#releases + 1] = r
        end
      end
    end
  end

  local function artist_of(r)
    local own = credit(r["artist-credit"])

    return own ~= "" and own or by_release[r.id]
  end

  local groups = groups_of(releases, artist_of)

  if #groups == 0 then return {} end

  if (want.tagged and artist and groups[1].rank == 0) or #groups == 1 then
    return { certain = groups[1] }
  end

  return { candidates = cut(groups, CANDIDATES) }
end

--------------------------------------------------------------------------
-- Replies.
--------------------------------------------------------------------------

-- A header's value, its name in any case; the value as it came.
local function header(head, name)
  local want = name:lower()

  for line in head:gmatch("[^\r\n]+") do
    local k, v = line:match("^([^:]+):%s*(.*)$")

    if k and k:lower() == want then return v end
  end

  return nil
end

-- An address the picture may be fetched from: HTTPS, and the archive's.
local function picture_host(address)
  local host = tostring(address):match("^https://([^/:]+)")

  if not host then return false end

  host = host:lower()

  for _, h in ipairs(PICTURE_HOSTS) do
    if host == h or host:sub(-(#h + 1)) == "." .. h then return true end
  end

  return false
end

-- What the bytes are, by their first ones: the only two kinds the archive
-- serves.
function covers.kind(bytes)
  if type(bytes) ~= "string" then return nil end
  if bytes:sub(1, 3) == "\255\216\255" then return "jpg" end
  if bytes:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end

  return nil
end

--------------------------------------------------------------------------
-- The finder.
--------------------------------------------------------------------------

local Finder = {}
Finder.__index = Finder

--
-- The default way a request goes: `http.get_many` of one address, every
-- wait a yield of the lookup's coroutine, as Mail fetches its pictures -
-- and with MusicBrainz's agent line in place for exactly the time this
-- coroutine runs (`Finder:step`).
--
local function default_fetch(address)
  local got = http.get_many({ address }, { pause = function() coroutine.yield() end })
  local one = got and got[1] or {}

  return one[1], one[2]
end

-- The image kit decodes it: what Music will draw is what was checked.
local function default_check(path)
  if not gfx then return true end

  local ok, s = pcall(function() return use("/Kosmos/Libraries/pictures.lua").from(path) end)

  return ok and s ~= nil
end

--
-- A finder over a library.
--
--   library   the Library kit's library, told of each cover written
--   folder    where covers that cannot go beside the music go;
--             `library.COVERS`
--   fetch     address -> the whole reply, or nil and why; may yield
--   ticks, hz the counter and its rate, for the second between requests
--   check     path -> true when the file there is a picture
--   version   the system's, for the agent line
--   log       a line said for each lookup; `print`
--
function covers.open(o)
  o = o or {}

  local build = (sys and sys.build and sys.build()) or {}
  local self = setmetatable({
    lib = o.library,
    folder = o.folder or (o.library and o.library.covers_dir) or library.COVERS,
    fetch = o.fetch or default_fetch,
    swaps_agent = o.fetch == nil,
    ticks = o.ticks or function() return sys.ticks() end,
    hz = o.hz or ((fs.read("/Devices/cpu") or {}).counter_hz or 62500000),
    check = o.check or default_check,
    log = o.log or print,
    queue = {},
    queued = {},           -- key -> true, so an album is queued once
    asks = {},             -- uncertain answers waiting for a person
    done = 0, total = 0,
    last_mb = nil,         -- when the last request to MusicBrainz ended
  }, Finder)

  self.agent = ("%s/%s ( %s )"):format(build.name or "Kosmos", o.version or build.version or "0",
                                       covers.PROJECT)
  self.found = self:load()

  return self
end

function Finder:found_path() return files.join(self.folder, "found.json") end

function Finder:load()
  local text = fs.read(self:found_path())
  local t = type(text) == "string" and json.decode(text)

  return type(t) == "table" and t or {}
end

function Finder:save()
  files.make_folder(self.folder)

  local ok, why = fs.write(self:found_path(), json.encode(self.found, " "))

  if not ok then self.log("covers: found.json not written: " .. tostring(why)) end
end

-- What found.json remembers of an album or a song, or nil.
function Finder:said(x)
  return self.found[library.cover_key(x) or ""]
end

--
-- **Where a cover is said to come from**, for Info (`covers.md`, item 7):
-- "MusicBrainz release 'Dookie' (1994)".
--
function covers.source(entry)
  if not (entry and entry.state == "found") then return nil end

  return ("MusicBrainz release \u{2018}%s\u{2019}%s"):format(entry.title or "?",
         entry.year and (" (" .. entry.year .. ")") or "")
end

--------------------------------------------------------------------------
-- What to ask about.
--------------------------------------------------------------------------

local function is_loose(a) return a.id and a.id:sub(1, 7) == "folder\0" end

local function stem(path) return (tostring(path):match("([^/]*)$"):gsub("%.[^.]*$", "")) end

--
-- **The words a song is searched by.** Its tags when it has them; when the
-- title the library shows is the file's own name and no artist is known,
-- that name cleaned - the file had nothing else to say.
--
local function song_words(s)
  local from_name = s.title == nil or s.title == stem(s.path)

  if not from_name then
    return { title = s.title, artist = s.artist, tagged = s.artist ~= nil,
             what = s.title .. (s.artist and (", " .. s.artist) or "") }
  end

  local title, artist = covers.cleaned(s.path)

  return { title = title, artist = s.artist or artist, tagged = false, what = stem(s.path) }
end

local function enqueue(self, job)
  if self.queued[job.key] then return false end

  self.queued[job.key] = true
  self.queue[#self.queue + 1] = job
  self.total = self.total + 1

  return true
end

local function album_job(self, a)
  return { kind = "album", key = library.cover_key(a), album = a,
           title = a.title, artist = a.compilation and "Various Artists" or a.artist,
           what = a.title .. ((a.compilation and ", Various artists")
                              or (a.artist and (", " .. a.artist)) or "") }
end

local function song_job(self, s)
  local w = song_words(s)

  return { kind = "song", key = library.cover_key(s), song = s, title = w.title,
           artist = w.artist, tagged = w.tagged, what = w.what }
end

-- A song on its own needs a cover when it has none of its own.
local function song_bare(s)
  return not (s.cover_offset and s.cover_bytes) and not s.found_cover
end

--
-- **Find cover**, on one album: asked again whatever was remembered, since
-- a person pressed it. A folder of songs with no album tag is each of its
-- songs, looked up alone.
--
function Finder:find(a)
  if not a then return 0 end

  local n = 0

  if is_loose(a) then
    for _, s in ipairs(a.songs or {}) do
      local own = s.cover_offset and s.cover_bytes

      if not own and enqueue(self, song_job(self, s)) then n = n + 1 end
    end
  elseif enqueue(self, album_job(self, a)) then
    n = 1
  end

  return n
end

--
-- **Find covers**, for the whole library: every album with no picture and
-- nothing remembered, and every song on its own likewise.
--
function Finder:find_all(albums)
  local n = 0

  for _, a in ipairs(albums or {}) do
    if is_loose(a) then
      for _, s in ipairs(a.songs or {}) do
        if song_bare(s) and not self:said(s) and enqueue(self, song_job(self, s)) then n = n + 1 end
      end
    elseif not a.cover and not self:said(a) then
      if enqueue(self, album_job(self, a)) then n = n + 1 end
    end
  end

  return n
end

function Finder:busy() return self.job ~= nil or #self.queue > 0 end

-- How far it got: `{ done, total, what }`, `what` the one being asked about.
function Finder:progress()
  return { done = self.done, total = self.total, what = self.job and self.job.what }
end

-- True while this album, or a song of it, is the one being asked about.
function Finder:asking(a)
  local j = self.job

  if not (j and a) then return false end
  if j.album then return j.album.id == a.id end
  if j.song then return j.song.album_id == a.id end

  return false
end

-- Stopped: nothing more is begun. The lookup under way ends as it would,
-- so no connection is left open behind it.
function Finder:stop()
  for _, j in ipairs(self.queue) do self.queued[j.key] = nil end

  self.queue = {}
  self.total = self.done + (self.job and 1 or 0)
end

--------------------------------------------------------------------------
-- A lookup, as a coroutine.
--------------------------------------------------------------------------

local function wait_seconds(self, seconds)
  local from = self.ticks()

  while self.ticks() - from < seconds * self.hz do coroutine.yield() end
end

--
-- **One request to MusicBrainz**, a second after the one before ended,
-- and asked again after the wait it names when it says it is busy.
--
function Finder:ask_musicbrainz(path)
  local address = covers.MUSICBRAINZ .. path

  for _ = 1, BUSY_TRIES + 1 do
    if self.last_mb then
      while self.ticks() - self.last_mb < SPACING_S * self.hz do coroutine.yield() end
    end

    local reply, why = self.fetch(address)

    self.last_mb = self.ticks()

    if not reply then return nil, why end

    local status, head, body = http.parse(reply)

    if status == 200 then
      local t, bad = json.decode(body)

      if not t then return nil, "MusicBrainz's reply was not JSON: " .. tostring(bad) end

      return t
    end

    if status ~= 503 then return nil, ("MusicBrainz answered %d"):format(status) end

    wait_seconds(self, math.max(1, math.min(10, tonumber(header(head, "Retry-After")) or 1)))
  end

  return nil, "MusicBrainz is busy"
end

--
-- **A picture from the Cover Art Archive**: the release group's front, its
-- redirects followed to archive.org and no further than `REDIRECTS`, and
-- only to the archive's hosts. The bytes and their kind, or nil and why.
--
function Finder:picture(c, size)
  local tries = { ("%srelease-group/%s/front-%d"):format(covers.ART, c.group, size) }

  if c.release then
    tries[2] = ("%srelease/%s/front-%d"):format(covers.ART, c.release, size)
  end

  local why

  for _, address in ipairs(tries) do
    for _ = 0, REDIRECTS do
      local reply, err = self.fetch(address)

      if not reply then why = err break end

      local status, head, body = http.parse(reply)

      if status >= 300 and status < 400 then
        local to = trim(header(head, "Location") or "")

        if not picture_host(to) then why = "a redirect away from the archive: " .. to break end

        address = to
      elseif status == 200 then
        local kind = covers.kind(body)

        if not kind then why = "the archive sent something that is not a picture" break end
        if #body > PICTURE_MOST then why = "the picture is too large" break end

        return body, kind
      else
        why = ("the archive answered %d"):format(status)
        break
      end
    end
  end

  return nil, why or "too many redirects"
end

--
-- **Where a cover goes** (`covers.md`, Q2): the album's own folder as
-- `cover.jpg` when that folder is the album's alone, and otherwise - a
-- song on its own, a shared folder - the covers folder by its key.
--
local function places(self, job, kind)
  local out = {}

  if job.album and self.lib and self.lib.folder_is_album and self.lib:folder_is_album(job.album) then
    out[#out + 1] = files.join(job.album.folder, "cover." .. kind)
  end

  out[#out + 1] = files.join(self.folder, job.key .. "." .. kind)

  return out
end

-- Written where it may go, checked as a picture, and the Library told.
function Finder:keep(job, bytes, kind)
  local why

  files.make_folder(self.folder)

  for _, path in ipairs(places(self, job, kind)) do
    local ok, err = fs.write(path, bytes)

    if ok then
      if self.check(path) then
        if self.lib and self.lib.cover_saved then self.lib:cover_saved(path) end
        return path
      end

      files.remove(path)
      return nil, "the picture did not decode"
    end

    why = err
  end

  return nil, tostring(why)
end

local function remember(self, job, entry)
  entry.what = job.what
  self.found[job.key] = entry
  self:save()
end

-- A found group fetched, kept and remembered.
function Finder:take(job, c)
  local bytes, kind = self:picture(c, 500)

  if not bytes then
    self.log(("covers: %s: %s"):format(job.what, tostring(kind)))

    if kind and kind:match("answered 404") then remember(self, job, { state = "none" }) end

    return false
  end

  local path, why = self:keep(job, bytes, kind)

  if not path then
    self.log(("covers: %s: not kept, %s"):format(job.what, why))
    return false
  end

  remember(self, job, { state = "found", release = c.release, group = c.group,
                        title = c.title, artist = c.artist, year = c.year, file = path })
  self.log(("covers: %s: %s, %d bytes, %s"):format(job.what, covers.source(self.found[job.key]),
           #bytes, path))

  return true
end

-- An uncertain answer: each candidate's small picture fetched for the
-- sheet, into a folder of its own, and the answer put before a person.
function Finder:offer(job, list, why)
  local dir = files.join(self.folder, ".candidates")

  files.make_folder(dir)

  for i, c in ipairs(list) do
    local bytes, kind = self:picture(c, 250)

    if bytes then
      local path = files.join(dir, ("%s-%d.%s"):format(job.key, i, kind))

      if fs.write(path, bytes) then c.file = path end
    end
  end

  self.asks[#self.asks + 1] = { key = job.key, job = job, what = job.what, why = why,
                                candidates = list }
  self.log(("covers: %s: %d candidates, asked"):format(job.what, #list))
end

-- The query each kind of lookup sends, and only these words.
local function release_query(job)
  local q = "release:" .. phrase(job.title)

  if job.artist then q = q .. " AND artist:" .. phrase(job.artist) end

  return ("release?query=%s&fmt=json&limit=10"):format(escaped(q))
end

local function recording_query(title, artist, limit)
  local q = "recording:" .. phrase(title)

  if artist then q = q .. " AND artist:" .. phrase(artist) .. " AND status:official" end

  q = q .. " AND video:false"

  return ("recording?query=%s&fmt=json&limit=%d"):format(escaped(q), limit)
end

function Finder:lookup(job)
  if job.kind == "chosen" then return self:take(job, job.choice) end

  local answer, why

  -- A name that cleaned down to nothing - "01.mp3" - has nothing to ask.
  if trim(job.title) == "" then
    remember(self, job, { state = "none" })
    return false
  end

  if job.kind == "album" then
    local t, err = self:ask_musicbrainz(release_query(job))

    if not t then why = err else answer = covers.choose_release(t, job) end
  else
    local artist = job.artist

    -- A title with nobody's name on it: who has recorded it most.
    if not artist then
      local t, err = self:ask_musicbrainz(recording_query(job.title, nil, 100))

      if not t then
        why = err
      else
        artist = covers.likely_artist(t, job.title)

        if not artist then answer = covers.choose_recording(t, job) end
      end
    end

    if artist and not why then
      local t, err = self:ask_musicbrainz(recording_query(job.title, artist, 50))

      if not t then
        why = err
      else
        answer = covers.choose_recording(t, { title = job.title, artist = artist,
                                              tagged = job.tagged })
      end
    end
  end

  if why then
    -- Not remembered: the network or MusicBrainz, not the album, so the
    -- next Find covers asks again.
    self.log(("covers: %s: %s"):format(job.what, tostring(why)))
    return false
  end

  if answer.certain then return self:take(job, answer.certain) end

  if answer.candidates then
    local words = job.kind == "song" and not job.tagged
                  and ("The file has no tags, so Kosmos looked up its name. %d releases have a song called %s.")
                      :format(#answer.candidates, job.title)
                  or ("%d releases could be it."):format(#answer.candidates)

    self:offer(job, answer.candidates, words)
    return false
  end

  remember(self, job, { state = "none" })
  self.log(("covers: %s: not found"):format(job.what))

  return false
end

--
-- **One pass further**, on the window's clock: the next lookup begun when
-- none is under way, and the one under way taken to its next wait. True
-- while there is more to do.
--
function Finder:step()
  if not self.job then
    local job = table.remove(self.queue, 1)

    if not job then return false end

    job.co = coroutine.create(function() return self:lookup(job) end)
    self.job = job
  end

  local job = self.job
  local was = http.agent

  -- MusicBrainz's agent line, for exactly the time this lookup runs: no
  -- other request in this process is made while it does. `http.lua` names
  -- every request `Kosmos/<version>` and takes no agent of its own.
  if self.swaps_agent then http.agent = function() return self.agent end end

  local ok, err = coroutine.resume(job.co)

  http.agent = was

  if not ok then self.log(("covers: %s: %s"):format(job.what, tostring(err))) end

  if not ok or coroutine.status(job.co) == "dead" then
    self.job = nil
    self.queued[job.key] = nil
    self.done = self.done + 1

    if not self:busy() then self.done, self.total = 0, 0 end
  end

  return self:busy()
end

--------------------------------------------------------------------------
-- A person's answers (C3, and C4's removing).
--------------------------------------------------------------------------

-- The oldest uncertain answer waiting for a person, or nil.
function Finder:ask() return self.asks[1] end

local function answered(self, ask)
  for i, a in ipairs(self.asks) do
    if a == ask then table.remove(self.asks, i) break end
  end

  for _, c in ipairs(ask.candidates or {}) do
    if c.file then files.remove(c.file) end
  end
end

-- This one: its large picture fetched and kept, as a certain answer is.
function Finder:choose(ask, i)
  local c = ask and ask.candidates[i]

  if not c then return false end

  answered(self, ask)

  local job = {}

  for k, v in pairs(ask.job) do job[k] = v end

  job.kind, job.choice, job.co = "chosen", c, nil
  self.queued[job.key] = nil

  return enqueue(self, job)
end

-- None of these, remembered, so it is not asked about again.
function Finder:none_of_these(ask)
  if not ask then return end

  answered(self, ask)
  remember(self, ask.job, { state = "none" })
end

-- Put away without an answer: nothing remembered, asked again next time.
function Finder:later(ask)
  if ask then answered(self, ask) end
end

--
-- **A found cover taken away**: the file this kit wrote deleted, and
-- *removed* remembered, so Find covers leaves the album alone after.
--
function Finder:remove(x)
  local key = library.cover_key(x)
  local e = key and self.found[key]

  if e and e.file and fs.getattr(e.file) then
    files.remove(e.file)
    if self.lib and self.lib.cover_removed then self.lib:cover_removed(e.file) end
  end

  if key then
    self.found[key] = { state = "removed", what = e and e.what or x.title }
    self:save()
  end
end

return covers
