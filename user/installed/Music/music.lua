-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text files
-- kosmos: pastes text files
-- kosmos: icon music
-- kosmos: name Music
-- kosmos: section Media & Graphics
-- kosmos: opens mp3 flac m4a wav aif aiff ogg oga opus
-- kosmos: needs audio
-- kosmos: image media
-- kosmos: depends media
-- kosmos: about Your music as a library, played at each file's own resolution
-- kosmos: folders neighbours, Music, Library/Covers, Library/Stations, Preferences/audio, Desktop/Trash
--
-- Music: a library player on iTunes's ground, at the file's own resolution
-- (`docs/player.md`, step P5; drawn in `docs/player.html`).
--
--   wm music                                  the library, /Home/Music
--   wm music:/Home/Music/Album/01-Song.flac   that song, its album next
--   wm music:/Home/Elsewhere                  that folder in the library too
--
-- **The next Music, not a second player** (decision 1): it replaces the
-- VOX pilot of 14 September, and keeps what that one agreed - the window in
-- the system's own look, what is playing on top, Songs, Albums, Artists.
--
-- **The thinnest layer** (`CLAUDE.md`, *Kits supply, applications
-- orchestrate*). Nothing in this file reads a file's bytes or a sample:
--
--   - the library - songs, albums, compilations, artists, search, the five
--     smart playlists, plays - is the Library kit (`library.lua`, P4), its
--     facts read by `tags.lua` and the Media Kit through `playqueue.facts`;
--   - playing is the play queue (`playqueue.lua`): the Media Kit decodes
--     untrimmed, the Playback Kit trims, joins and plays on its thread in
--     the audio band (P1, P3);
--   - **what reached the speaker is the audio server's word**, `exact` and
--     `why` per stream (`audio.streams()`), never this window's claim;
--   - a cover is the kit's thumbnail of the picture inside the file
--     (`pictures.part`, `thumb:WxH:`), decoded here as it comes into view,
--     one a pass, small;
--   - a cover found on the network is the Covers kit's (`covers.lua`,
--     `docs/covers.md` C2 and C3): asked for only from Find covers and Find
--     cover, looked up a step a pass on this window's clock, and picked up
--     by the Library as it picks up `cover.jpg`.
--
-- **Nothing waits on a server in a paint** (`CLAUDE.md`). The library is
-- refreshed a few files a pass, the queue fed a few milliseconds a pass,
-- the server asked what it did four times a second - all on the window's
-- clock, in `on_frame` - and a paint draws what was last heard. A control
-- paints its new state at the click, from what this window already knows.
--
-- **Left for later steps**, as `player.md` orders them: the signal path,
-- the column browser, smart playlists made and edited (P8), the
-- mini player and the replicant (P9); the equaliser (P10b - the
-- spectrum and its L/R levels are P10a's, here); ReplayGain and crossfade
-- (P11); Info, radio and the output
-- chooser (P12). The window draws none of their controls until they do
-- something: a control that does nothing is a lie on the screen.

local ui        = use("/Kosmos/Libraries/ui.lua")
local files     = use("/Kosmos/Libraries/files.lua")
local audio     = use("/Kosmos/Libraries/audio.lua")
local clock     = use("/Kosmos/Libraries/clock.lua")
local library   = use("/Kosmos/Libraries/library.lua")
local playqueue = use("/Kosmos/Libraries/playqueue.lua")
local pictures  = use("/Kosmos/Libraries/pictures.lua")
local covers    = use("/Kosmos/Libraries/covers.lua")
local theme = ui.theme
local L = ui.layout

--------------------------------------------------------------------------
-- Where things are, as `player.html` draws them.
--------------------------------------------------------------------------

local W, H = 1080, 660
local SIDE = 206                -- the sidebar's column
local NOW_H = 96                -- what is playing, at the window's foot
local TOP = L.head              -- where the sidebar and the main view begin
local FOOT = 30                 -- the sidebar's foot
local ROW = 31                  -- a song's row
local HEAD_ROW = 30             -- the columns' names
local CARD = 150                -- an album's cover in a grid
local BIG = 240                 -- an album's cover, opened
local GAP = 18                  -- between two cards
local FACE = 28                 -- an artist's face
local QUEUE_W = 330             -- Up Next, at the right of the main view
local BAND = 34                 -- the line under the header while covers are found

--------------------------------------------------------------------------
-- What it was asked for.
--------------------------------------------------------------------------

local MUSIC = "/Home/Music"
local roots = { MUSIC }
local given                      -- a song to start with, its album next
local problems = {}              -- what was asked for and is not there: { path, why }

for _, word in ipairs(files.words(args or "")) do
  if word:sub(1, 1) == "/" then
    local attrs = fs.getattr(word)

    if attrs and attrs.kind == "directory" then
      if word ~= MUSIC then roots[#roots + 1] = (word:gsub("/$", "")) end
    elseif attrs then
      given = word

      local folder = files.parent(word)
      local inside = false

      for _, r in ipairs(roots) do
        if folder == r or folder:sub(1, #r + 1) == r .. "/" then inside = true end
      end

      if not inside then roots[#roots + 1] = folder end
    else
      print("music: there is nothing at " .. word)
      problems[#problems + 1] = { path = word, why = "there is nothing there" }
    end
  end
end

local win, err = ui.window{ title = "Music", w = W, h = H, x = 140, y = 70,
                            header = true, drops = true }

if not win then
  print("music: " .. tostring(err))
  return
end

W, H = win.root.w, win.root.h

local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local function epoch() return (clock.now() or {}).epoch end

--------------------------------------------------------------------------
-- The library, and what is shown of it.
--------------------------------------------------------------------------

local lib = library.open{ folders = roots, tags_of = playqueue.facts, now = epoch }

-- Covers from the network, only when a person asks (`covers.md`, Q1).
local finder = covers.open{ library = lib }
local finding = false            -- the band under the header is shown

local view = "songs"             -- songs, albums, album, artists, search
local source = "songs"           -- the sidebar's choice the songs come from
local sort, descending = "artist", false
local album_sort = "artist"
local rows = {}                  -- the songs shown, in order
local browse = {                 -- the column browser over them
  shown = false, pick = {}, offered = {}, top = { genre = 0, artist = 0, album = 0 },
}
local albums, artists = {}, {}
local opened                     -- the album opened
local artist_on                  -- the artist chosen
local found                      -- search's results
local query = ""
local own_order = true           -- a playlist shown as it was arranged, unsorted
local selected = 1               -- a row of `rows`
local top = 0                    -- pixels scrolled, the main view's
local said = ""                  -- a sentence for the foot when something went wrong
local refreshing = false
local began_refresh = 0

local function songs_of(choice)
  if choice == "songs" then
    return (lib:songs{ sort = sort, descending = descending })
  end

  local name = choice:match("^smart:(.*)$")

  local smart = name and lib:smart_list(name)

  if smart then
    local rule = {}

    for k, v in pairs(smart.rule) do rule[k] = v end

    -- A column chosen wins over the rule's own order.
    if sort ~= "artist" or descending then
      rule.by, rule.descending = sort, descending
    end

    return lib:smart(rule) or {}
  end

  local list = choice:match("^playlist:(.*)$")

  if list then
    if not own_order then
      return (lib:songs{ where = { field = "playlist", op = "in", value = list },
                         sort = sort, descending = descending })
    end

    local out = {}

    for _, path in ipairs(lib:playlist(list) or {}) do
      local s = lib:song(path)

      if s then out[#out + 1] = s end
    end

    return out
  end

  local folder = choice:match("^folder:(.*)$")

  if folder then
    local out = {}

    for _, s in ipairs((lib:songs{ sort = sort, descending = descending })) do
      if s.path:sub(1, #folder + 1) == folder .. "/" then out[#out + 1] = s end
    end

    return out
  end

  return {}
end

-- The playlist shown, by its name; nil for anything else.
local function playlist_shown()
  return view == "songs" and source:match("^playlist:(.*)$") or nil
end

local ALBUM_SORTS = {
  artist = function(x, y)
    local ax, ay = (x.artist or "~"):lower(), (y.artist or "~"):lower()

    if ax ~= ay then return ax < ay end
    return x.title:lower() < y.title:lower()
  end,
  title = function(x, y) return x.title:lower() < y.title:lower() end,
  year = function(x, y)
    if (x.year or 0) ~= (y.year or 0) then return (x.year or 0) > (y.year or 0) end
    return x.title:lower() < y.title:lower()
  end,
  added = function(x, y)
    if (x.added or 0) ~= (y.added or 0) then return (x.added or 0) > (y.added or 0) end
    return x.title:lower() < y.title:lower()
  end,
}

local relayout                   -- below: what moves with the view and the size
local place_buttons

-- Everything shown, from the library as it is now.
local function reshow()
  -- What was picked is of the list it was picked in.
  if browse.source ~= source then
    browse.source, browse.pick = source, {}
    browse.top = { genre = 0, artist = 0, album = 0 }
  end

  rows = songs_of(source)
  if browse.shown then rows, browse.offered = library.browse(rows, browse.pick) end
  albums = {}

  for i, a in ipairs(lib:albums()) do albums[i] = a end

  table.sort(albums, ALBUM_SORTS[album_sort])
  artists = lib:artists()

  if opened then opened = lib:album(opened.id) or opened end

  if query ~= "" then found = lib:search(query) end

  selected = math.max(1, math.min(selected, #rows))
  if browse.keep_chosen then browse.keep_chosen() end

  if relayout then relayout() end

  win.dirty = true
end

--------------------------------------------------------------------------
-- Words.
--------------------------------------------------------------------------

local function khz(rate)
  if not rate or rate == 0 then return "?" end
  if rate % 1000 == 0 then return tostring(rate // 1000) end

  return ("%.1f"):format(rate / 1000)
end

local function kbps_of(s)
  local src = s.source

  if src and (src.bitrate or 0) > 0 then return src.bitrate // 1000 end

  if (s.size or 0) > 0 and (s.duration_ms or 0) > 0 then
    return math.floor(s.size * 8 / s.duration_ms + 0.5)
  end

  return nil
end

-- "96 kHz · 24", or "320 kbps": the Quality column's words.
local function quality(s)
  if s.lossless and s.rate then
    return s.bits and ("%s kHz \u{00b7} %d"):format(khz(s.rate), s.bits)
           or ("%s kHz"):format(khz(s.rate))
  end

  local k = kbps_of(s)

  return k and ("%d kbps"):format(k) or ""
end

local function hi_res(x)
  return x.lossless and ((x.rate or 0) >= 88200 or (x.bits or 0) >= 24)
end

local function minutes(ms)
  return clock.duration((ms or 0) / 1000)
end

local function count(n, one, many)
  return ("%d %s"):format(n, n == 1 and one or (many or one .. "s"))
end

-- A long length as a person says it: "47 min", "2 h 51 min", "6.4 days".
local function length_words(ms)
  local s = (ms or 0) // 1000

  if s >= 86400 then return ("%.1f days"):format(s / 86400) end
  if s >= 3600 then return ("%d h %d min"):format(s // 3600, s % 3600 // 60) end

  return ("%d min"):format(s // 60)
end

local function initials(name)
  local out = {}

  for w in tostring(name or "?"):gmatch("[%w\128-\255]+") do
    out[#out + 1] = w:sub(1, 1):upper()
    if #out == 2 then break end
  end

  return #out > 0 and table.concat(out) or "?"
end

-- A colour of its own for a name: an album without a picture, a face.
local SWATCHES = { 0xff3d4f9a, 0xff6f9a8d, 0xff5b4b8a, 0xffc94f4f, 0xffc8622d,
                   0xff155a6d, 0xff7a5fc0, 0xff3b5d3a, 0xff555b6a, 0xff8a6514 }

local function swatch(name)
  local h = 0

  for i = 1, #tostring(name or "") do h = (h * 31 + tostring(name):byte(i)) % 1000003 end

  return SWATCHES[h % #SWATCHES + 1]
end

--------------------------------------------------------------------------
-- Covers: the kit's thumbnails, decoded in this process as they come into
-- view - one a pass, through `win:soon` - and drawn as lent pictures.
--------------------------------------------------------------------------

local ready = {}                 -- a thumbnail's name: true, or false if it never will be
local ready_order = {}
local asked = {}                 -- names waiting for a pass
local READY_MOST = 48            -- under the kit's 64, so none is dropped behind our back

-- The picture an album's cover is: the one inside a song, or the folder's.
local function cover_source(a)
  local c = a and a.cover

  if not c then return nil end

  if c.offset and c.bytes then return pictures.part(c.path, c.offset, c.bytes, c.mime) end

  return c.path
end

local function thumb_name(a, size)
  local src = cover_source(a)

  return src and ("thumb:%dx%d:%s"):format(size, size, src) or nil
end

local function decode_next()
  local name = table.remove(asked, 1)

  if not name then return end

  ready[name] = ui.picture(name) and true or false
  ready_order[#ready_order + 1] = name

  -- The oldest forgotten here before the kit forgets it, so a cover it
  -- let go is asked for again rather than decoded inside a paint.
  while #ready_order > READY_MOST do
    ready[table.remove(ready_order, 1)] = nil
  end

  win.dirty = true

  if #asked > 0 then win:soon(decode_next) end
end

local function want(name)
  if not name or ready[name] ~= nil or asked[name] then return end

  asked[name] = true
  asked[#asked + 1] = name

  if #asked == 1 then win:soon(function() asked[name] = nil decode_next() end) end
end

--
-- **A cover at `x, y`, `size` square**: the picture when it has been
-- decoded, and asked for when it has not; until then - and for an album
-- with none - a square of the album's own colour with its initials, as the
-- drawing has it.
--
local function draw_cover(g, a, x, y, size, thumb)
  thumb = thumb or (size > CARD and BIG or CARD)

  local name = thumb_name(a, thumb)

  if name and ready[name] then
    g:lent(x, y, size, size, name, thumb, thumb)
    return
  end

  want(name)

  local title = a and a.title or "?"
  local r = size >= 100 and 8 or 4

  g:fill_round(x, y, size, size, swatch(title), r)

  local mark = initials(title)
  local role = size >= 100 and "title" or "ui"

  g:text(x + (size - gfx.measure(mark, role)) // 2, y + (size - gfx.height(role)) // 2,
         mark, 0xffffffff, nil, role)

  -- **Being asked about**, striped with a spinner; **not found**, said on
  -- the square it keeps (`covers.html`). Only on an album's own square.
  if not (a and a.id) or size < 100 then return end

  if finder:asking(a) then
    for k = r, size - r - 1, 36 do
      g:wash(x + k, y + r, math.min(18, size - r - k), size - 2 * r, 0x2effffff)
    end

    g:frame_round(x + size - 26, y + size - 26, 16, 16, 0x80ffffff, 16 // 2)
    g:fill_round(x + size - 20, y + size - 26, 4, 4, 0xffffffff, 2)
  else
    local said_of = finder:said(a)

    if said_of and said_of.state == "none" then
      g:text(x + 8, y + size - gfx.height("ui") - 7, "Not found", 0xebffffff, nil, "ui")
    end
  end
end

--------------------------------------------------------------------------
-- What is playing.
--------------------------------------------------------------------------

local q, qwhy

do
  local kept = use("/Kosmos/Libraries/prefs.lua").open("music/playing", { even = "off", fade = 0 })

  q, qwhy = playqueue.open{ name = "Music", even = kept.even, crossfade = kept.fade }
end

if not q then print("music: " .. tostring(qwhy)) end

local now = {}                   -- `q:now()`, as of the last pass
local verdict                    -- the server's word on the stream: { exact, why }
local device_name = ""
local level = 1.0                -- the volume, 0 to 1
local badge_said = nil

--
-- **The badge**: the song's format in its own words, and what reached the
-- speaker as the audio server says it - "bit-perfect" for a lossless song
-- nothing changed, "decoded, nothing changed after" for a lossy one, which
-- is never bit-perfect to its source (`player.html`), "converted" and why
-- otherwise; and nothing at all while the server has not said.
--
local function format_of(src)
  if not src then return nil end

  local words

  if src.lossless and src.rate then
    words = src.bits and ("%s %s kHz / %d-bit"):format(src.format or "PCM", khz(src.rate), src.bits)
            or ("%s %s kHz"):format(src.format or "PCM", khz(src.rate))
  else
    local k = (src.bitrate or 0) > 0 and src.bitrate // 1000 or nil

    words = k and ("%s %d kbps"):format(src.format or "?", k)
            or ("%s %s kHz"):format(src.format or "?", khz(src.rate))
  end

  return words
end

-- The format and the server's verdict: for the log and the published
-- Badge control. The window shows the format alone (`docs/uireview.md`).
local function badge_of(src)
  local words = format_of(src)

  if not words then return nil, nil end
  if not verdict then return words, nil end

  if src.gain then
    return ("%s \u{00b7} converted (evened by %+.1f dB%s)"):format(words, src.gain,
           verdict.exact and "" or ", " .. verdict.why), false
  end

  if verdict.exact then
    return words .. (src.lossless and " \u{00b7} bit-perfect"
                     or " \u{00b7} decoded, nothing changed after"), true
  end

  return words .. " \u{00b7} converted (" .. (verdict.why ~= "" and verdict.why or "the server says")
         .. ")", false
end

local function song_title(s)
  return type(s) == "table" and (s.title or (s.path or ""):match("[^/]*$"))
         or tostring(s or "")
end

local function is_playing(s)
  return now.song and s and now.song.path == s.path
end

--
-- **The queue, given**: the songs in the order shown, from the one chosen.
-- The window says what it did at the click; what is heard follows.
--
local header                     -- below: the window's title and search

local function play_list(list, from)
  if browse.radio then browse.radio:stop() end

  if not q then
    said = tostring(qwhy)
    win.dirty = true
    return
  end

  if #list == 0 then return end

  local ok, why = q:set(list, from or 1)

  if not ok and why then said = tostring(why) end

  -- What Up Next says the songs after this one come from.
  q.from = opened and list == opened.songs and opened.title or header.title
  now = q:now()
  verdict = nil
  print(("music: playing %d of %d, %s"):format(from or 1, #list, song_title(list[from or 1])))
  win.dirty = true
end

-- A play counted when a song played to its end (`player.md`, as iTunes counts).
if q then
  function q.on_heard(_, index, was, natural)
    local was_song = was and q.list[was]

    if natural and was_song and was_song.path then
      lib:played(was_song.path, epoch())
    end

    local song = index and q.list[index]

    if song then
      print(("music: heard %s"):format(song_title(song)))
      verdict = nil
    else
      print("music: the queue ended")
    end

    win.dirty = true
  end
end

--------------------------------------------------------------------------
-- The sidebar's column: its ground, the title and the foot.
--------------------------------------------------------------------------

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H - NOW_H,
                             follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:fill(0, L.head - 1, self.w, 1, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Music", theme.text, nil, "title")

  local total, bytes = 0, 0

  for _, s in pairs(lib.by_path) do
    total = total + (s.duration_ms or 0)
    bytes = bytes + (s.size or 0)
  end

  local n = 0

  for _ in pairs(lib.by_path) do n = n + 1 end

  local foot = refreshing and ("Reading the library\u{2026} %d songs"):format(n)
               or ("%s \u{00b7} %s \u{00b7} %.1f GB"):format(count(n, "song"),
                                                         length_words(total), bytes / 1e9)

  self.unread = not refreshing and said == "" and (#problems > 0 or next(lib.unread) ~= nil)
  if self.unread then foot = "Couldn't read everything\u{2026}" end

  g:fill(0, self.h - FOOT, self.w, 1, theme.line_soft)
  g:text(L.head_in, self.h - FOOT + (FOOT - gfx.height("ui")) // 2,
         ui.fitted(said ~= "" and said or foot, self.w - 2 * L.head_in, "ui"),
         self.unread and theme.accent or theme.text_dim, nil, "ui")
end

-- What could not be read is listed by a press on the foot that says so.
function side_ground:mouse(action, _, y)
  if action == "press" and self.unread and y >= self.h - FOOT then self.on_unread() end
  return true
end

local side
local band_act, show_playing     -- below, by the band and the keys

local function sidebar_items()
  local items = {
    { heading = true, name = "Library" },
    { id = "songs", name = "Songs", icon = "music" },
    { id = "albums", name = "Albums", icon = "folder" },
    { id = "artists", name = "Artists", icon = "comment" },
    { id = "smart:Recently added", name = "Recently added", icon = "recent" },
    { id = "radio", name = "Radio", icon = "globe" },
    { gap = true },
    { heading = true, name = "Playlists" },
  }

  for _, s in ipairs(lib:smart_lists()) do
    if s.name ~= "Recently added" then
      items[#items + 1] = { id = "smart:" .. s.name, name = s.name, icon = "star" }
    end
  end

  for _, name in ipairs(lib:playlists()) do
    items[#items + 1] = { id = "playlist:" .. name, name = name, icon = "document" }
  end

  items[#items + 1] = { id = "new_playlist", name = "New playlist\u{2026}", link = true }
  items[#items + 1] = { id = "new_smart", name = "New smart playlist\u{2026}", link = true }

  items[#items + 1] = { gap = true }
  items[#items + 1] = { heading = true, name = "Places" }

  for _, r in ipairs(roots) do
    items[#items + 1] = { id = "folder:" .. r, name = r, icon = "folder" }
  end

  return items
end

--------------------------------------------------------------------------
-- The header: the view's name and the search. The views are the
-- sidebar's, and the counts the foot's (`docs/uireview.md`, rule 5).
--------------------------------------------------------------------------

local search = ui.field{ w = 240, text = "", hint = "Search the library", name = "Search" }
local dots                      -- below, once what it does is made
header = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "Songs",
                          title_bar = true, right = { search } }

--------------------------------------------------------------------------
-- What is playing, across the bottom: the content's own controls, where a
-- player keeps them (`hig.md` 3.6 and 17; `docs/music.html`, redrawn 4
-- December 2026). It was under the header until then.
--------------------------------------------------------------------------

local nowv = ui.view{ x = 0, y = H - NOW_H, w = W, h = NOW_H,
                      follow = { "left", "right", "bottom" } }

-- A menu of one setting's choices, each { value, words }: kept, and handed
-- to the queue's method `name`.
function nowv.setting_menu(key, name, choices)
  local items = {}
  local kept = use("/Kosmos/Libraries/prefs.lua").open("music/playing", { even = "off", fade = 0 })

  for _, c in ipairs(choices) do
    items[#items + 1] = { text = c[2], mark = kept[key] == c[1], on_choose = function()
      kept:set(key, c[1])
      if q then q[name](q, c[1]) end
      print(("music: %s %s"):format(key, c[1]))
      win.dirty = true
    end }
  end

  return items
end

nowv.eq = use("/Kosmos/Libraries/equaliser.lua").open("music")

-- The transport's places, in the band, laid out by `place_now`.
local spots = {}
local TOOLS_W = 340

-- **The spectrum** (`player.md` P10a): its bars in the strip, and the whole
-- of the main view while `big` - a click on either changes which.
local spectrum = ui.spectrum.new()
local big = false
local queue_shown = false        -- Up Next, open
local show_queue                 -- below, with its panel

local function place_now(w)
  local x = 16 + 68 + 14
  local ty = 52

  spots.shuffle = { x = x, y = ty + 6, w = 20, h = 20 }
  spots.prev = { x = x + 34, y = ty + 6, w = 20, h = 20 }
  spots.play = { x = x + 66, y = ty, w = 32, h = 32 }
  spots.next = { x = x + 110, y = ty + 6, w = 20, h = 20 }
  spots["repeat"] = { x = x + 144, y = ty + 6, w = 20, h = 20 }

  local bx = x + 190
  local bw = math.max(80, w - TOOLS_W - bx - 160)

  spots.bar = { x = bx + 44, y = ty + 12, w = bw - 88, h = 8 }
  spots.vol = { x = w - TOOLS_W - 130, y = ty + 12, w = 100, h = 8 }
  -- The speaker's name: `inside` reaches six pixels above and below.
  spots.out = { x = spots.vol.x - 60, y = 45, w = 160, h = 2 }
  local pill = gfx.measure("Up Next", "ui") + 18

  local small = gfx.measure("Mini", "ui") + 18

  spots.mini = { x = spots.vol.x + spots.vol.w - small, y = 9, w = small, h = 22 }
  spots.queue = { x = spots.mini.x - 8 - pill, y = 9, w = pill, h = 22 }
  local eq = gfx.measure("EQ", "ui") + 18

  spots.eq = { x = spots.queue.x - 8 - eq, y = 9, w = eq, h = 22 }

  if nowv.panel then
    nowv.panel.x = math.max(12, math.min(spots.eq.x, w - nowv.panel.w - 12))
    nowv.panel.y = H - NOW_H - nowv.panel.h - 10
  end

  spots.spec = { x = w - TOOLS_W + 10, y = 6, w = TOOLS_W - 26, h = NOW_H - 12 }
end

local function arrow(g, x, y, s, colour, back)
  if back then
    g:triangle(x + s, y, x + s, y + s, x, y + s / 2, colour)
  else
    g:triangle(x, y, x, y + s, x + s, y + s / 2, colour)
  end
end

local function draw_skip(g, r, colour, back)
  local s = 14
  local x, y = r.x + (r.w - s) // 2, r.y + (r.h - s) // 2
  local bar = 2

  if back then
    g:fill(x, y, bar, s, colour)
    arrow(g, x + bar + 1, y, s - bar - 1, colour, true)
  else
    arrow(g, x, y, s - bar - 1, colour)
    g:fill(x + s - bar, y, bar, s, colour)
  end
end

local function draw_shuffle(g, r, colour)
  local x, y, s, t = r.x + 3, r.y + 3, 14, 2

  g:fill(x, y + t, s - t * 3, t, colour)
  g:fill(x, y + s - t * 2, s - t * 3, t, colour)
  arrow(g, x + s - t * 3, y, t * 3, colour)
  arrow(g, x + s - t * 3, y + s - t * 3, t * 3, colour)
end

local function draw_repeat(g, r, colour, one)
  local x, y, s, t = r.x + 3, r.y + 4, 14, 2

  g:fill(x, y, s - t * 2, t, colour)
  g:fill(x, y, t, s // 2, colour)
  g:fill(x + t * 2, y + s - t, s - t * 2, t, colour)
  g:fill(x + s - t, y + s // 2, t, s // 2, colour)
  arrow(g, x + s - t * 3, y - t, t * 3, colour)

  if one then g:text(x + s + 1, y + s - gfx.height("ui") + 3, "1", colour, nil, "ui") end
end

-- The song playing, as the library has it, or nil.
function nowv.song()
  return now.song and lib:song(now.song.path) or now.song
end

-- Its cover, or a note on a plain square when nothing plays.
function nowv.cover(g, s, x, y, size)
  if not s then
    g:fill_round(x, y, size, size, theme.sunken, 6)
    g:line_icon(x + (size - 16) // 2, y + (size - 16) // 2, "music", theme.text_dim)
    return
  end

  local a = s.album_id and lib:album(s.album_id)
  local shown = a or { title = s.album or s.title }

  -- A song on its own with a cover of its own (`covers.md`, Q3).
  if s.found_cover and not (a and a.cover) then
    shown = { title = s.album or s.title, cover = { path = s.found_cover } }
  end

  draw_cover(g, shown, x, y, size, CARD)
end

function nowv:draw(g)
  g:fill(0, 0, self.w, self.h, theme.raised)
  g:fill(0, 0, self.w, 1, theme.line_soft)

  local s = nowv.song()
  local live = browse.radio and browse.radio:now()

  if live then browse.radio.cover(g, live.station, 16, 14, 68) else nowv.cover(g, s, 16, 14, 68) end

  local x = 16 + 68 + 14
  local room = spots.eq.x - x - 16

  if live then
    local title = ui.fitted(live.title, math.min(room, 320), "text")
    local tx = x + gfx.measure(title, "text") + 10
    local by = live.by .. (live.badge and (live.by ~= "" and " \u{00b7} " or "") .. live.badge or "")

    spots.path = nil
    g:text(x, 14, title, theme.text, nil, "text")
    g:text(tx, 16, ui.fitted(by, math.max(0, x + room - tx), "ui"), theme.text_dim, nil, "ui")
  elseif s then
    local title = ui.fitted(s.title or "", math.min(room, 320), "text")

    g:text(x, 14, title, theme.text, nil, "text")

    local tx = x + gfx.measure(title, "text") + 10
    local meta = (s.artist or "Unknown artist") .. (s.album and (" \u{2014} " .. s.album) or "")
    local badge = format_of(now.source)
    local bw = badge and gfx.measure(badge, "ui") + 10 or 0
    local mroom = x + room - tx - bw - 10

    if mroom > 40 then
      meta = ui.fitted(meta, mroom, "ui")
      g:text(tx, 16, meta, theme.text_dim, nil, "ui")
      tx = tx + gfx.measure(meta, "ui") + 10
    end

    spots.path = nil

    if badge then
      g:text(tx, 16, badge, theme.text_dim, nil, "ui")
      bw = bw - 10
      g:triangle(tx + bw + 6, 21, tx + bw + 15, 21, tx + bw + 10.5, 26, theme.text_dim)
      spots.path = { x = tx, y = 18, w = bw + 15, h = 12 }
    end
  else
    spots.path = nil
    g:text(x, 14, "Nothing playing", theme.text_dim, nil, "text")
  end

  -- The transport, its new state the moment it was pressed.
  local playing = q and q.playing

  if live then playing = live.playing end
  local on = theme.accent
  local idle = theme.text_dim

  draw_shuffle(g, spots.shuffle, q and q.shuffled and on or idle)
  draw_skip(g, spots.prev, theme.text, true)

  local p = spots.play

  g:fill_round(p.x, p.y, p.w, p.h, theme.text, p.w // 2)

  if playing then
    g:fill(p.x + 10, p.y + 9, 4, 14, theme.raised)
    g:fill(p.x + 18, p.y + 9, 4, 14, theme.raised)
  else
    arrow(g, p.x + 12, p.y + 9, 14, theme.raised)
  end

  draw_skip(g, spots.next, theme.text)

  local mode = q and q.repeat_mode or "off"

  draw_repeat(g, spots["repeat"], mode ~= "off" and on or idle, mode == "one")

  -- The bar, and the times either side of it.
  local b = spots.bar
  local at, length = now.at or 0, now.length or 0
  local frac = length > 0 and math.min(1, at / length) or 0

  if live then
    -- A station has no length: how long it has been heard stands there.
    g:fill_round(b.x - 44, b.y, 8, 8, live.playing and theme.bad or theme.text_dim, 4)
    g:text(b.x - 30, b.y - 3, live.playing and "Live" or "Paused", theme.text, nil, "ui")
    g:text(b.x + 26, b.y - 3, clock.duration(live.seconds), theme.text_dim, nil, "ui")
  else
  g:text(b.x - 44, b.y - 3, clock.duration(at), theme.text_dim, nil, "ui")
  g:text(b.x + b.w + 10, b.y - 3, clock.duration(length), theme.text_dim, nil, "ui")
  g:fill_round(b.x, b.y + 2, b.w, 4, theme.track, 2)
  g:fill_round(b.x, b.y + 2, math.floor(b.w * frac), 4, theme.text, 2)

  if s then g:fill_round(b.x + math.floor(b.w * frac) - 6, b.y - 2, 12, 12, theme.text, 6) end
  end

  -- The volume: this stream's gain at the server, full being unchanged;
  -- and which device plays, above it.
  local v = spots.vol

  local u = spots.queue

  if queue_shown then
    g:fill_round(u.x, u.y, u.w, u.h, theme.mix(theme.raised, theme.accent, 220), 6)
  end
  g:frame_round(u.x, u.y, u.w, u.h, queue_shown and theme.accent or theme.line, 6)
  g:text(u.x + 9, u.y + (u.h - gfx.height("ui")) // 2, "Up Next", theme.text, nil, "ui")

  local e = spots.eq
  local open = nowv.panel and not nowv.panel.hidden

  if open then g:fill_round(e.x, e.y, e.w, e.h, theme.mix(theme.raised, theme.accent, 220), 6) end
  g:frame_round(e.x, e.y, e.w, e.h, (open or nowv.eq.on) and theme.accent or theme.line, 6)
  g:text(e.x + 9, e.y + (e.h - gfx.height("ui")) // 2, "EQ",
         nowv.eq.on and theme.accent or theme.text, nil, "ui")

  local m = spots.mini

  g:frame_round(m.x, m.y, m.w, m.h, theme.line, 6)
  g:text(m.x + 9, m.y + (m.h - gfx.height("ui")) // 2, "Mini", theme.text, nil, "ui")
  g:line_icon(v.x - 24, v.y - 4, level > 0 and "sound" or "muted", theme.text_dim)
  g:fill_round(v.x, v.y, v.w, 4, theme.track, 2)
  g:fill_round(v.x, v.y, math.floor(v.w * level), 4, theme.text, 2)
  g:fill_round(v.x + math.floor(v.w * level) - 6, v.y - 4, 12, 12, theme.text, 6)

  local out = q and device_name or "No sound output"

  if out ~= "" then
    local d = ui.fitted(out, v.w + 44, "ui")
    local right = v.x + v.w

    if #nowv.devices > 0 then
      g:triangle(right - 9, v.y - 20, right, v.y - 20, right - 4.5, v.y - 15, theme.text_dim)
      right = right - 14
    end

    g:text(right - gfx.measure(d, "ui"), v.y - 26, d, theme.text_dim, nil, "ui")
  end

  -- The spectrum, as heard: in the strip, or here as the frame it was
  -- while the main view shows it large.
  local sr = spots.spec

  if big then
    g:frame_round(sr.x, sr.y, sr.w, sr.h, theme.line_soft, 6)
    g:text(sr.x + (sr.w - gfx.measure("Back to the list", "ui")) // 2,
           sr.y + (sr.h - gfx.height("ui")) // 2, "Back to the list", theme.text_dim, nil, "ui")
  else
    ui.spectrum.draw(g, sr.x, sr.y, sr.w, sr.h, spectrum, { levels = true })
  end
end

local function inside(r, x, y)
  return r and x >= r.x - 4 and x < r.x + r.w + 4 and y >= r.y - 6 and y < r.y + r.h + 6
end

local dragging

local function seek_to(x)
  if browse.radio:now() then return end

  local b = spots.bar
  local frac = math.max(0, math.min(1, (x - b.x) / b.w))

  if q and now.song and (now.length or 0) > 0 then
    now.at = frac * now.length         -- the knob there at once
    q:seek(frac * now.length)
  end
end

local function volume_to(x)
  local v = spots.vol

  level = math.max(0, math.min(1, (x - v.x) / v.w))

  if q then q:volume(level) end
  browse.radio:volume(level)
end

-- The outputs as the audio server has just said them.
nowv.devices = {}

function nowv.hear_devices(list)
  local d = audio.playing(list)

  nowv.devices = list or {}
  device_name = d and d.name .. (d.kind == "usb" and " \u{00b7} USB" or "") or ""
  print(("music: output %s, %d there"):format(device_name, #nowv.devices))
  if win then win.dirty = true end
end

-- The menu's rows that choose where the sound goes.
function nowv.output_rows()
  return audio.output_rows(nowv.devices, nowv.hear_devices)
end

-- What a press on the band does, and the dots' Playback rows with it.
function band_act(name, mode)
  if name == "queue" then return show_queue(not queue_shown) end
  if name == "mini" then return win:fold(true) end
  if name == "eq" then return nowv.show_eq(nowv.panel.hidden) end
  if name == "path" then return nowv.show_path(nowv.path.hidden) end

  if name == "out" then
    if #nowv.devices > 0 then
      win:open_menu(win.origin_x + nowv.x + spots.out.x, win.origin_y + nowv.y + 34,
                    nowv.output_rows(), true)
    end
    return
  end

  if browse.radio:now() and (name == "play" or name == "next" or name == "prev") then
    if name == "play" then browse.radio:toggle() else browse.radio:step(name == "next" and 1 or -1) end
    return
  end

  if not q then return end

  if name == "play" then
    if now.song then q:toggle() else play_list(rows, selected) end
  elseif name == "next" then
    q:next()
  elseif name == "prev" then
    q:previous()
  elseif name == "shuffle" then
    q:shuffle(not q.shuffled)
  elseif name == "repeat" then
    q:repeating(mode or ({ off = "all", all = "one", one = "off" })[q.repeat_mode])
  elseif name == "spec" then
    big = not big
    print("music: spectrum " .. (big and "big" or "in the strip"))
  end

  now = q:now()
  win.dirty = true
end

function nowv:mouse(action, x, y)
  if action == "press" then
    if inside(spots.bar, x, y) then
      dragging = "bar"
      seek_to(x)
      win.dirty = true
      return true
    elseif inside(spots.vol, x, y) then
      dragging = "vol"
      volume_to(x)
      win.dirty = true
      return true
    end
  elseif action == "move" and dragging == "vol" then
    volume_to(x)
    win.dirty = true
    return true
  elseif action == "release" and dragging then
    if dragging == "bar" then seek_to(x) end
    dragging = nil
    win.dirty = true
    return true
  end

  return ui.click(self, action, x, y, function(px, py)
    for name, r in pairs(spots) do
      if name ~= "bar" and name ~= "vol" and inside(r, px, py) then
        return name, function() band_act(name) end
      end
    end

    return nil
  end)
end

--------------------------------------------------------------------------
-- The main view: Songs, Albums, an album opened, Artists, and search.
--------------------------------------------------------------------------

local main = ui.view{ x = SIDE, y = TOP, w = W - SIDE, h = H - TOP - NOW_H,
                      follow = { "left", "right", "top", "bottom" } }
main.focusable = true

--
-- **The line under the header while covers are found** (`covers.html`):
-- how far it got, the album it is asking about, and Stop. The main view
-- moves down under it and back when it is done.
--
local finding_v = ui.view{ x = SIDE, y = TOP, w = W - SIDE, h = BAND, hidden = true,
                           follow = { "left", "right", "top" } }
local stop_btn = ui.button{ text = "Stop", name = "Stop finding covers", hidden = true }

function finding_v:draw(g)
  local p = finder:progress()

  g:fill(0, 0, self.w, self.h, theme.mix(theme.window, theme.accent, 92))
  g:fill(0, self.h - 1, self.w, 1, theme.line_soft)

  local words = ("Finding covers: %d of %d"):format(math.min(p.done + 1, p.total), p.total)
  local ty = (self.h - gfx.height("ui")) // 2

  g:text(20, ty, words, theme.text_dim, nil, "ui")

  local bx = 20 + gfx.measure(words, "ui") + 12
  local bw = 160

  g:fill_round(bx, self.h // 2 - 2, bw, 4, theme.track, 2)
  g:fill_round(bx, self.h // 2 - 2, p.total > 0 and math.floor(bw * p.done / p.total) or 0, 4,
               theme.good, 2)

  if p.what then
    g:text(bx + bw + 12, ty, ui.fitted(p.what, self.w - bx - bw - 110, "ui"), theme.text_dim, nil, "ui")
  end
end

-- The main view under the band, or where it was.
local function place_main()
  local band = finding and BAND or 0

  if browse.shown and view == "songs" then band = band + browse.HEIGHT end

  main.y = TOP + band
  main.h = H - TOP - NOW_H - band
  main.w = W - SIDE - (queue_shown and QUEUE_W or 0)
  if main._insets then main._insets.top = main.y end

  finding_v.hidden, stop_btn.hidden = not finding, not finding
  finding_v.w = W - SIDE
  stop_btn:fit()
  stop_btn.x = W - stop_btn.w - 14
  stop_btn.y = TOP + (BAND - stop_btn.h) // 2
end

local hover_cover = false        -- the pointer on an opened album's empty square

-- The triangle is the kit's line icon: the UI font has no U+25B6, and the
-- button said "? Play".
local play_btn = ui.button{ text = "Play", icon = "play", go = true, hidden = true }
local shuffle_btn = ui.button{ text = "Shuffle", hidden = true }

-- The columns of the song list, and how wide each is (0: what is left).
local COLUMNS = {
  { key = "track", name = "", w = 40, right = true },
  { key = "title", name = "Title", w = 0 },
  { key = "artist", name = "Artist", w = 170 },
  { key = "album", name = "Album", w = 170 },
  { key = "duration_ms", name = "Time", w = 54, right = true },
  { key = "format", name = "Format", w = 66 },
  { key = "rate", name = "Quality", w = 110 },
  { key = "rating", name = "Rating", w = 70 },
  { key = "plays", name = "Plays", w = 50, right = true },
}

-- Where each column goes in `w`. A narrow list gives up Plays, Rating and
-- Quality, in that order, before its title gets less than 120.
local function column_widths(w)
  local wide, fixed = {}, 0

  for i, c in ipairs(COLUMNS) do
    wide[i] = c.w
    fixed = fixed + c.w
  end

  for i = #COLUMNS, 7, -1 do
    if w - fixed - 20 < 120 then fixed, wide[i] = fixed - wide[i], nil end
  end

  -- Then the artist and the album give a little each.
  local short = math.max(0, math.min(60, (120 - (w - fixed - 20) + 1) // 2))

  wide[3], wide[4] = wide[3] - short, wide[4] - short
  wide[2] = math.max(120, w - fixed + 2 * short - 20)

  local out, x = {}, 0

  for i in ipairs(COLUMNS) do
    local cw = wide[i]

    out[i] = { x = x + 10, w = cw and cw - 10 or 0, hidden = not cw }
    x = x + (cw or 0)
  end

  return out
end

local function format_chip(g, x, y, s, on)
  if not s.format then return end

  local colour = on and theme.text_on or hi_res(s) and theme.good
                 or s.lossless and theme.ring or theme.text_dim
  local w = gfx.measure(s.format, "ui") + 10

  g:frame_round(x, y, w, 18, colour, 4)
  g:text(x + 5, y + (18 - gfx.height("ui")) // 2, s.format, colour, nil, "ui")
end

local function eq_bars(g, x, y)
  g:fill(x, y + 5, 3, 6, theme.accent)
  g:fill(x + 5, y, 3, 11, theme.accent)
  g:fill(x + 10, y + 3, 3, 8, theme.accent)
end

-- A song's stars, the ones it has not been given as faint outlines.
local function draw_stars(g, x, y, n, empty)
  for i = 1, 5 do
    local has = i <= (n or 0)

    g:line_icon(x + (i - 1) * 13, y, has and "starred" or "star", has and theme.io_out or empty, 15)
  end
end

-- The arrow beside the sorted column's name: a small triangle, up or down,
-- before the name where the column is set to the right.
local function sort_arrow(g, c, col, y)
  local w = gfx.measure(col.name, "ui")
  local x = col.right and (c.x + c.w - 6 - w - 13) or (c.x + w + 6)
  local mid = y + ROW // 2

  local base, tip = descending and mid - 2 or mid + 2, descending and mid + 2 or mid - 2

  g:triangle(x, base, x + 7, base, x + 3.5, tip, theme.text)
end

-- The songs chosen in the list shown: `selected` is the row the keyboard is
-- on, and this is more than that row only when several are chosen.
main.picked = ui.list_choice(function(s) return s.path end)

-- Chosen songs no longer in the list are let go.
function browse.keep_chosen()
  if view == "songs" then main.picked:keep(rows) end
end

function main.is_chosen(s, i)
  if main.picked:count() > 1 then return main.picked:has(s) end

  return i == selected
end

local STARS_COLUMN = 8
local drop_row                   -- the row a dragged song would go before

--
-- A list of songs from `y`, every column or the short ones; `choosing` when
-- its chosen rows are shown. Returns the height drawn.
--
local function draw_songs(g, list, y, w, choosing, short, numbered)
  local cols = column_widths(w)
  local th = gfx.height("ui")

  local function cell(i, text, colour, ry)
    local c, col = cols[i], COLUMNS[i]

    if c.hidden then return end

    local t = ui.fitted(text or "", c.w - 6, "ui")
    local tx = col.right and (c.x + c.w - 6 - gfx.measure(t, "ui")) or c.x

    g:text(tx, ry + (ROW - th) // 2, t, colour, nil, "ui")
  end

  if not short then
    for i, col in ipairs(COLUMNS) do
      local on = col.key == sort and not (playlist_shown() and own_order)

      cell(i, col.name, on and theme.text or theme.text_dim, y)
      if on and not cols[i].hidden then sort_arrow(g, cols[i], col, y) end
    end

    g:fill(0, y + HEAD_ROW - 1, w, 1, theme.line_soft)
    y = y + HEAD_ROW
  end

  local first_y = y
  local last = short and #list or #list

  for i = 1, last do
    local ry = first_y + (i - 1) * ROW

    if ry + ROW >= 0 and ry < main.h + top then
      local s = list[i]
      local playing = is_playing(s)
      local on = choosing and main.is_chosen(s, i)
      local ink = on and theme.text_on or theme.text
      local dim = on and theme.text_on or theme.text_dim

      if on then
        g:fill(0, ry, w, ROW, theme.accent)
      elseif playing then
        g:fill(0, ry, w, ROW, theme.mix(theme.window, theme.accent, 60))
      elseif i % 2 == 0 then
        g:fill(0, ry, w, ROW, theme.mix(theme.window, theme.text, 5))
      end

      if playing then
        eq_bars(g, cols[1].x + cols[1].w - 20, ry + 10)
      else
        cell(1, tostring(numbered and i or (s.track or "")), dim, ry)
      end

      cell(2, s.title, ink, ry)
      cell(3, s.artist or "", dim, ry)
      cell(4, s.album or "", dim, ry)
      cell(5, s.duration_ms and minutes(s.duration_ms) or "", dim, ry)
      format_chip(g, cols[6].x, ry + (ROW - 18) // 2, s, on)
      cell(7, quality(s), dim, ry)
      if not cols[8].hidden then
        draw_stars(g, cols[8].x, ry + (ROW - 15) // 2, s.rating,
                   theme.mix(on and theme.accent or theme.window,
                             on and theme.text_on or theme.text, on and 500 or 220))
      end
      cell(9, tostring(s.plays or 0), dim, ry)

      if drop_row == i then g:fill(0, ry - 1, w, 2, theme.accent) end
    end
  end

  if drop_row == #list + 1 then g:fill(0, first_y + #list * ROW - 1, w, 2, theme.accent) end

  return (short and 0 or HEAD_ROW) + #list * ROW
end

-- How many cards a row holds in `w`.
local function per_row(w, size)
  return math.max(1, (w - 40 + GAP) // ((size or CARD) + GAP))
end

local function card_h(size) return (size or CARD) + 8 + 2 * gfx.height("ui") + GAP end

local function draw_cards(g, list, y, w, size, sub)
  size = size or CARD

  local n = per_row(w, size)

  for i, a in ipairs(list) do
    local col, row = (i - 1) % n, (i - 1) // n
    local x = 20 + col * (size + GAP)
    local cy = y + row * card_h(size)

    if cy + card_h(size) >= top and cy < top + main.h then
      draw_cover(g, a, x, cy, size, CARD)

      if hi_res(a) then
        local mark = ("%s/%d"):format(khz(a.rate), a.bits or 16)
        local mw = gfx.measure(mark, "ui") + 8

        g:fill_round(x + size - mw - 6, cy + size - 22, mw, 16, 0xc80f141c, 3)
        g:text(x + size - mw - 2, cy + size - 22 + (16 - gfx.height("ui")) // 2, mark,
               theme.good, nil, "ui")
      end

      if now.song and opened ~= a and a.id and now.song.album_id == a.id then
        g:frame_round(x - 3, cy - 3, size + 6, size + 6, theme.accent, theme.radius.card)
      end

      g:text(x, cy + size + 6, ui.fitted(a.title or "", size, "ui"), theme.text, nil, "ui")
      g:text(x, cy + size + 6 + gfx.height("ui"),
             ui.fitted(sub and sub(a) or "", size, "ui"), theme.text_dim, nil, "ui")
    end
  end

  return ((#list + n - 1) // n) * card_h(size)
end

local function album_sub(a)
  local who = a.compilation and "Various artists" or a.artist or "unknown artist"

  return a.year and (who .. " \u{00b7} " .. a.year) or who
end

-- The album opened's facts line: "2021 · 2 discs · 11 songs · 47 min · FLAC 96 kHz / 24-bit".
local function album_facts(a)
  local parts = {}

  if a.year then parts[#parts + 1] = tostring(a.year) end

  local discs = 1

  for _, s in ipairs(a.songs) do discs = math.max(discs, s.disc or 1) end

  if discs > 1 then parts[#parts + 1] = count(discs, "disc") end

  parts[#parts + 1] = count(a.count or #a.songs, "song")
  parts[#parts + 1] = length_words(a.duration_ms)

  if a.format then
    parts[#parts + 1] = a.lossless and a.rate
                        and ("%s %s kHz%s"):format(a.format, khz(a.rate),
                                                   a.bits and (" / %d-bit"):format(a.bits) or "")
                        or a.format
  end

  return table.concat(parts, " \u{00b7} ")
end

local function draw_album(g, w)
  local a = opened

  if not a then return 0 end

  draw_cover(g, a, 24, 20, BIG, BIG)

  -- **Find cover** over an empty square while the pointer is on it.
  if hover_cover and not a.cover and not finder:asking(a) then
    local words = "Find cover"
    local pw = gfx.measure(words, "ui") + 22
    local ph = gfx.height("ui") + 12
    local px, py = 24 + (BIG - pw) // 2, 20 + (BIG - ph) // 2

    g:fill_round(px, py, pw, ph, 0xf2ffffff, theme.radius.control)
    g:text(px + 11, py + 6, words, 0xff1d2320, nil, "ui")
  end

  local x = 24 + BIG + 26

  g:text(x, 20, "\u{2039} Albums", theme.text_dim, nil, "ui")
  g:text(x, 40, ui.fitted(a.title or "", w - x - 20, "title"), theme.text, nil, "title")
  g:text(x, 40 + gfx.height("title") + 2,
         ui.fitted(a.compilation and "Various artists" or a.artist or "", w - x - 20, "text"),
         theme.text_dim, nil, "text")
  g:text(x, 40 + gfx.height("title") + gfx.height("text") + 8,
         ui.fitted(album_facts(a), w - x - 20, "ui"), theme.text_dim, nil, "ui")

  -- Play and Shuffle are the kit's buttons, placed here (`place_buttons`).
  local y = 40 + gfx.height("title") + gfx.height("text") + 72
  local disc

  for i, s in ipairs(a.songs) do
    if (s.disc or 1) ~= disc and (a.songs[#a.songs].disc or 1) > 1 then
      disc = s.disc or 1
      g:text(x + 10, y + 6, ("DISC %d"):format(disc), theme.text_dim, nil, "ui")
      y = y + 26
    end

    local playing = is_playing(s)
    local on = view == "album" and main.is_chosen(s, i)

    if on then
      g:fill(x, y, w - x - 20, ROW, theme.accent)
    elseif playing then
      g:fill(x, y, w - x - 20, ROW, theme.mix(theme.window, theme.accent, 60))
    end

    local ink = on and theme.text_on or theme.text
    local dim = on and theme.text_on or theme.text_dim
    local ty = y + (ROW - gfx.height("ui")) // 2

    if playing then
      eq_bars(g, x + 14, y + 10)
    else
      g:text(x + 10, ty, tostring(s.track or i), dim, nil, "ui")
    end

    g:text(x + 44, ty, ui.fitted(s.title or "", w - x - 260, "ui"), ink, nil, "ui")

    local len = s.duration_ms and minutes(s.duration_ms) or ""

    draw_stars(g, w - 160, y + (ROW - 15) // 2, s.rating)
    g:text(w - 40 - gfx.measure(len, "ui"), ty, len, dim, nil, "ui")

    s.row_y = y
    y = y + ROW
  end

  return math.max(y, 20 + BIG) + 20
end

local function draw_face(g, x, y, size, name)
  g:fill_round(x, y, size, size, swatch(name), size // 2)

  local mark = initials(name)

  g:text(x + (size - gfx.measure(mark, "ui")) // 2, y + (size - gfx.height("ui")) // 2,
         mark, 0xffffffff, nil, "ui")
end

local ARTIST_LIST = 230

local function artist_facts(a)
  local songs, ms, hr = 0, 0, 0

  for _, al in ipairs(a.albums) do
    songs = songs + (al.count or 0)
    ms = ms + (al.duration_ms or 0)
    if hi_res(al) then hr = hr + 1 end
  end

  local parts = { count(#a.albums, "album"), count(songs, "song"), length_words(ms) }

  if hr > 0 then parts[#parts + 1] = ("%d in hi-res"):format(hr) end
  if #a.appears_on > 0 then parts[#parts + 1] = ("on %s"):format(count(#a.appears_on, "compilation")) end

  return table.concat(parts, " \u{00b7} ")
end

local function artist_songs(a)
  local out = {}

  for _, al in ipairs(a.albums) do
    for _, s in ipairs(al.songs) do out[#out + 1] = s end
  end

  table.sort(out, function(x, y)
    if (x.plays or 0) ~= (y.plays or 0) then return (x.plays or 0) > (y.plays or 0) end
    return (x.title or ""):lower() < (y.title or ""):lower()
  end)

  for i = #out, 6, -1 do out[i] = nil end

  return out
end

local function draw_artists(g, w)
  local th = gfx.height("ui")

  -- The list scrolls with the view; the pane stays.
  for i, a in ipairs(artists) do
    local y = 8 + (i - 1) * (FACE + 10)

    if a == artist_on then g:fill_round(8, y - 3, ARTIST_LIST - 16, FACE + 6, theme.line, 7) end

    draw_face(g, 16, y, FACE, a.name)
    g:text(16 + FACE + 10, y + (FACE - th) // 2, ui.fitted(a.name, ARTIST_LIST - FACE - 44, "ui"),
           a == artist_on and theme.text or theme.text_dim, nil, "ui")
  end

  local listed = 8 + #artists * (FACE + 10)
  local a = artist_on

  if not a then return listed end

  local px, py = ARTIST_LIST, top + 18
  local pw = w - ARTIST_LIST

  g:fill(px, top, pw, main.h, theme.window)
  g:fill(px, top, 1, main.h, theme.line_soft)

  local pane = g:push(px, 0, pw, top + main.h)
  g:text(22, py, ui.fitted(a.name, pw - 44, "title"), theme.text, nil, "title")
  g:text(22, py + gfx.height("title") + 2, ui.fitted(artist_facts(a), pw - 44, "ui"),
         theme.text_dim, nil, "ui")

  local list = {}

  for _, al in ipairs(a.albums) do list[#list + 1] = al end
  for _, al in ipairs(a.appears_on) do list[#list + 1] = al end

  local saved_top = top
  local cy = py + gfx.height("title") + gfx.height("ui") + 20
  local used = draw_cards(g, list, cy, pw, CARD, function(al) return al.year and tostring(al.year) or "" end)

  top = saved_top

  local sy = cy + used + 6

  g:text(22, sy, "MOST PLAYED", theme.text_dim, nil, "ui")
  draw_songs(g, artist_songs(a), sy + 22, pw, -1, true)
  g:pop(pane)
  return listed
end

local function draw_results(g, w)
  local r = found or { songs = {}, albums = {}, artists = {} }
  local y = 14

  local function heading(text)
    g:text(22, y, text, theme.text_dim, nil, "ui")
    y = y + 24
  end

  if #r.albums > 0 then
    heading("ALBUMS")
    y = y + draw_cards(g, r.albums, y, w, 120, album_sub)
  end

  if #r.songs > 0 then
    heading("SONGS")
    y = y + draw_songs(g, r.songs, y, w, view == "search", true)
    y = y + 14
  end

  if #r.artists > 0 then
    heading("ARTISTS")

    local x = 22

    for _, a in ipairs(r.artists) do
      draw_face(g, x, y, FACE, a.name)
      g:text(x + FACE + 8, y + (FACE - gfx.height("ui")) // 2, a.name, theme.text_dim, nil, "ui")
      x = x + FACE + 26 + gfx.measure(a.name, "ui")
    end

    y = y + FACE + 14
  end

  if #r.albums + #r.songs + #r.artists == 0 then
    g:text(22, y, ("Nothing in the library matches \u{201c}%s\u{201d}."):format(query),
           theme.text_dim, nil, "ui")
  end

  return y
end

-- The albums' toolbar: Sort, as the drawing has it.
local album_sort_box = ui.dropdown{ name = "Sort albums", hidden = true,
                                    choices = { { "artist", "Artist" }, { "title", "Title" },
                                                { "year", "Year" }, { "added", "Date added" } },
                                    value = "artist" }
local TOOLBAR = 40

local content_h = 0

function main:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)

  if big then
    ui.spectrum.draw(g, 24, 20, self.w - 48, self.h - 40, spectrum, { levels = true, legend = true })
    return
  end

  local saved = g:push(0, -top, self.w, self.h + top)

  -- Scrolled: everything below is drawn in the content's coordinates,
  -- `top` above the view, and `push` keeps the clip to the view itself.
  if lib.pass == nil and next(lib.by_path) == nil and view ~= "search" then
    g:text(22, top + 22, "No music yet. Put songs in " .. table.concat(roots, ", ") .. ".",
           theme.text_dim, nil, "text")
    content_h = 0
  elseif view == "songs" then
    content_h = draw_songs(g, rows, 0, self.w, true, false, source ~= "songs")
  elseif view == "albums" then
    content_h = TOOLBAR + draw_cards(g, albums, TOOLBAR + 6, self.w, CARD, album_sub)
    g:text(20, 12, "Sort", theme.text_dim, nil, "ui")
  elseif view == "album" then
    content_h = draw_album(g, self.w)
  elseif view == "artists" then
    content_h = draw_artists(g, self.w)
  elseif view == "search" then
    content_h = draw_results(g, self.w)
  end

  g:pop(saved)
end

-- Scrolled so the chosen row is in view.
local function keep_in_view()
  if view ~= "songs" then return end

  local y = HEAD_ROW + (selected - 1) * ROW

  if y < top + HEAD_ROW then top = math.max(0, y - HEAD_ROW) end
  if y + ROW > top + main.h then top = y + ROW - main.h end
end

local function scroll_by(dy)
  top = math.max(0, math.min(top + dy, math.max(0, content_h - main.h + 20)))
  place_buttons()
  win.dirty = true
end

function main:wheel(n)
  scroll_by(-n * ui.WHEEL_ROWS * ROW)
  return true
end

-- An album opened, from wherever it was chosen.
local function open_album(a)
  opened = a
  view = "album"
  selected = 1
  main.picked:clear()
  top = 0
  relayout()
  print(("music: opened %s, %s"):format(a.title or "?", count(a.count or #a.songs, "song")))
end

local function choose_view(name)
  view = name
  top = 0
  selected = 1
  main.picked:clear()

  if name == "artists" and not artist_on then artist_on = artists[1] end

  relayout()
end

-- The card at a point in a grid drawn from `y0`, or nil.
local function card_at(list, x, y, y0, w, size)
  size = size or CARD

  local n = per_row(w, size)
  local col = (x - 20) // (size + GAP)
  local row = (y - y0) // card_h(size)

  if col < 0 or col >= n or row < 0 then return nil end
  if (x - 20) % (size + GAP) > size or (y - y0) % card_h(size) > size + 2 * gfx.height("ui") + 8 then
    return nil
  end

  return list[row * n + col + 1]
end

local last_press = { at = 0, row = nil }

local function double(row)
  local t = sys.ticks()
  local again = last_press.row == row and (t - last_press.at) <= ui.double_click_ticks()

  last_press.at, last_press.row = t, row
  return again
end

-- Which list the main view's rows are, and the list a play gives the queue.
local function current_list()
  if view == "radio" then return {} end
  if view == "album" and opened then return opened.songs end
  if view == "search" and found then return found.songs end

  return rows
end

-- The opened album's square, in the view's own coordinates.
local function on_big_cover(x, y)
  local cy = y + top

  return view == "album" and opened ~= nil and x >= 24 and x < 24 + BIG and cy >= 20 and cy < 20 + BIG
end

local find_cover                 -- below, with the dots

--------------------------------------------------------------------------
-- Playlists made and edited, and ratings set.
--------------------------------------------------------------------------

local sheet                      -- the sheet open, if one is

local function say(words)
  said = words or ""
  win.dirty = true
end

local function rate(s, stars)
  local ok, why = lib:rate(s.path, stars)

  if ok then
    print(("music: rated %s %d"):format(song_title(s), stars))
  end

  say(ok and "" or tostring(why))
end

-- Asks for a playlist's name. `done(name)` returns nil and why to keep the
-- sheet open with the reason under the field.
local function ask_name(title, name, button, done)
  local field = ui.field{ w = 240, text = name, name = "Playlist name" }
  local s = ui.sheet{ title = title, w = 420 }
  local why = ui.label{ x = 18, y = 0, w = 384, h = gfx.height("ui"), text = "", role = "ui",
                        color = "bad" }

  local function close()
    sheet = nil
    s:close()
    win:focus_on(main)
    win.dirty = true
  end

  local function go()
    local ok, reason = done(field.text)

    if ok then close() return end

    why.text = tostring(reason)
    win.dirty = true
  end

  field.on_enter = go
  s:row("Name", field)
  s:text(" ")
  s:put(why)
  s:foot{ { button, go, true }, { "Cancel", close } }
  why.y = s.panel.h - 56 - gfx.height("ui") - 8

  sheet = { view = s, close = close }
  win:add(s)
  field.caret = #field.text + 1
  win:focus_on(field)
  win.dirty = true
end

local function show_playlist(name)
  query, search.text = "", ""
  source, own_order = "playlist:" .. name, true
  rows = songs_of(source)
  choose_view("songs")
end

-- A new playlist, holding `songs` when it is made from some.
local function new_playlist(songs)
  ask_name("New playlist", "", "Create", function(name)
    local made, why = lib:new_playlist(name, songs)

    if not made then return nil, why end

    print(("music: playlist made, %s, %s"):format(made, count(songs and #songs or 0, "song")))
    say("")
    if songs then relayout() else show_playlist(made) end
    return true
  end)
end

local function add_to(name, songs)
  local added, why = lib:add_to_playlist(name, songs)

  if not added then
    say(tostring(why))
    return false
  end

  print(("music: %s added to %s"):format(count(added, "song"), name))
  say(added == 0 and ("Already in %s"):format(name)
      or ("Added %s to %s"):format(count(added, "song"), name))

  if source == "playlist:" .. name then rows = songs_of(source) end

  return true
end

local function rename_playlist(name)
  ask_name("Rename playlist", name, "Rename", function(to)
    local new, why = lib:rename_playlist(name, to)

    if not new then return nil, why end

    print(("music: playlist %s renamed %s"):format(name, new))
    if source == "playlist:" .. name then source = "playlist:" .. new end
    relayout()
    return true
  end)
end

-- The sheet for the smart playlist `name`, or for a new one.
local function edit_smart(name)
  local was = name and lib:smart_list(name)

  sheet = use("/Kosmos/Libraries/smartsheet.lua").open{
    win = win, lib = lib, name = name, rule = was and was.rule,
    done = function(to, rule)
      local kept, why = lib:save_smart(to, rule, name)

      if not kept then return nil, why end

      query, search.text = "", ""
      source = "smart:" .. kept
      choose_view("songs")
      reshow()
      print(("music: smart playlist %s, %s"):format(kept, count(#rows, "song")))
      return true
    end,
    closed = function()
      sheet = nil
      win:focus_on(main)
    end,
  }
end

local function remove_smart(name)
  local ok, why = lib:remove_smart(name)

  if not ok then return say(tostring(why)) end

  if source == "smart:" .. name and not lib:smart_list(name) then source = "songs" end

  print(("music: smart playlist %s removed"):format(name))
  reshow()
end

local function remove_playlist(name)
  local ok, why = lib:remove_playlist(name)

  if not ok then
    say(tostring(why))
    return
  end

  print(("music: playlist %s in the Trash"):format(name))
  say(("%s is in the Trash"):format(name))

  if source == "playlist:" .. name then
    source = "songs"
    rows = songs_of(source)
  end

  relayout()
end

-- What a list of songs is called: the song's title, or how many.
function main.words_of(songs)
  return #songs == 1 and song_title(songs[1]) or count(#songs, "song")
end

function main.paths_of(songs)
  local out = {}

  for i, s in ipairs(songs) do out[i] = s.path end

  return out
end

-- Songs of the playlist shown moved to before row `to`, drawn there at once
-- and put back when the disk refuses.
local function move_songs(songs, to)
  local name = playlist_shown()
  local going = {}

  for _, s in ipairs(songs) do going[s] = true end

  local after = to

  while going[rows[after]] do after = after + 1 end

  if not name or (#songs == 1 and (after ~= to or rows[to - 1] == songs[1])) then return end

  local ok, why = lib:move_in_playlist(name, main.paths_of(songs), rows[after] and rows[after].path)

  if ok then print(("music: moved %s in %s"):format(main.words_of(songs), name)) end

  rows = songs_of(source)

  for i, s in ipairs(rows) do
    if s.path == songs[1].path then selected = i end
  end
  say(ok and "" or tostring(why))
end

-- The song under a point, wherever songs are listed, and its row.
local function song_at(x, y)
  local cy = y + top

  if view == "songs" then
    local i = (cy - HEAD_ROW) // ROW + 1

    return cy >= HEAD_ROW and rows[i] or nil, i
  elseif view == "album" and opened then
    for i, s in ipairs(opened.songs) do
      if s.row_y and cy >= s.row_y and cy < s.row_y + ROW and x > 24 + BIG + 26 then return s, i end
    end
  elseif view == "search" and found and #found.songs > 0 then
    local y0 = 14 + 24

    if #found.albums > 0 then
      local n = per_row(main.w, 120)

      y0 = y0 + 24 + ((#found.albums + n - 1) // n) * card_h(120)
    end

    local i = (cy - y0) // ROW + 1

    return cy >= y0 and found.songs[i] or nil, i
  end

  return nil
end

--
-- Songs put in Up Next: straight after the one playing, or after those put
-- there before. With nothing played yet they are played.
--
local function play_soon(songs, next)
  if not q then return say(tostring(qwhy)) end

  if not q:insert(songs, next) then
    play_list(songs, 1)
    return
  end

  local what = main.words_of(songs)

  print(("music: %s plays %s"):format(what, next and "next" or "later"))
  say(("%s plays %s"):format(what, next and "next" or "later"))
end

-- The songs a command acts on: all the chosen ones when song `i` of the list
-- shown is among several, and otherwise that song.
function main.targets(i)
  local list = current_list()

  if main.picked:count() > 1 and main.picked:has(list[i]) then return main.picked:list(list) end

  return { list[i] }
end

--
-- Info on songs, over the window. Up and Down on one song go to the one before
-- or after it in the list; the lists follow what is changed.
--
function main.info(songs)
  if #songs == 0 or sheet then return end

  sheet = use("/Kosmos/Libraries/infosheet.lua").open{ win = win, lib = lib, songs = songs,
    cover = nowv.cover,
    closed = function() sheet = nil win:focus_on(main) end,
    saved = function() rows = songs_of(source) end,
    step = function(by)
      local list, path = current_list(), songs[1].path
      local i = 1

      while list[i] and list[i].path ~= path do i = i + 1 end

      local s = list[i + by]

      if not s then return end

      sheet.close()
      selected = i + by
      main.picked:only(list, selected)
      keep_in_view()
      main.info{ s }
    end }
end

local function song_menu(s, i)
  local songs = main.targets(i)
  local paths = main.paths_of(songs)
  local lists = { { text = "New playlist\u{2026}", on_choose = function() new_playlist(paths) end } }

  for _, name in ipairs(lib:playlists()) do
    lists[#lists + 1] = { text = name, on_choose = function() add_to(name, paths) end }
  end

  local stars = {}

  for n = 0, 5 do
    stars[#stars + 1] = { text = n == 0 and "No rating" or count(n, "star"), mark = #songs == 1 and (s.rating or 0) == n,
                          on_choose = function() for _, x in ipairs(songs) do rate(x, n) end end }
  end

  local items = {
    { text = "Play", on_choose = function()
      if #songs > 1 then play_list(songs, 1) else play_list(current_list(), i) end
    end },
    { text = "Play next", on_choose = function() play_soon(songs, true) end },
    { text = "Play later", on_choose = function() play_soon(songs, false) end },
    { text = "Add to playlist", submenu = lists },
    { text = "Rating", submenu = stars },
    { text = "Info", hint = "I", on_choose = function() main.info(songs) end },
  }

  local name = playlist_shown()

  if name then
    items[#items + 1] = { text = "Remove from playlist", on_choose = function()
      local ok, why = lib:take_from_playlist(name, paths)

      if ok then print(("music: %s taken out of %s"):format(main.words_of(songs), name)) end

      rows = songs_of(source)
      main.picked:clear()
      selected = math.max(1, math.min(selected, #rows))
      say(ok and "" or tostring(why))
    end }
  end

  return items
end

-- The songs a drop carries: Music's own, or files from Tracker that are
-- in the library.
local function dropped_songs(kind, payload)
  if kind ~= "songs" and kind ~= "files" then return nil end

  local out = {}

  for path in tostring(payload or ""):gmatch("[^\n]+") do
    if lib:song(path) then out[#out + 1] = path end
  end

  return out
end

main.wmproto = use("/Kosmos/Libraries/wmproto.lua")
win.pastes = "text files"

local held                       -- a song pressed: { row, x, y, alone, moving }

-- Files from Tracker dropped on the playlist shown join it.
function main:drop(kind, payload)
  local name, songs = playlist_shown(), dropped_songs(kind, payload)

  local ok = kind == "files" and name and songs and #songs > 0 and add_to(name, songs) or false

  ui.dropped(win, ok, 0, not ok and "drop songs of the library on a playlist" or nil)
  return ok
end

--
-- A press on song `i` of the list shown: alone, Control adds it or takes it
-- away, Shift reaches to it. A plain press on one of several waits for the
-- release, since it may be a drag of them all.
--
function main.press_song(i, x, y, mods)
  local list, picked = current_list(), main.picked

  mods = (mods or 0) & (ui.SHIFT | ui.CTRL)
  held = { row = i, x = x, y = y, alone = mods == 0 and picked:count() > 1 and picked:has(list[i]) }

  if not held.alone then
    if mods ~= 0 and picked:count() == 0 then picked:only(list, selected) end
    picked:press(list, i, mods)
    selected = i
  end

  if mods ~= 0 then
    print(("music: %s chosen"):format(count(picked:count(), "song")))
  elseif double(i) then
    play_list(list, i)
  end

  win.dirty = true
end

-- Copies the chosen songs: "Artist - Title" as text, and their files.
function main.copy_songs()
  local songs = main.targets(selected)
  local lines = {}

  for i, s in ipairs(songs) do
    lines[i] = (s.artist and s.artist ~= "" and s.artist .. " - " or "") .. song_title(s)
  end

  if #songs == 0 or not main.wmproto.copy_kinds{ text = table.concat(lines, "\n"),
                                                 files = main.paths_of(songs) } then
    return false
  end

  print(("music: copied %s"):format(main.words_of(songs)))
  return true
end

-- Adds the copied files that are in the library to the playlist shown.
function main.paste_songs()
  local name = playlist_shown()
  local songs = name and dropped_songs("files", (main.wmproto.paste_into("files")))

  return songs and #songs > 0 and add_to(name, songs) or false
end

function main:edit(kind)
  if #current_list() > 0 and kind == "copy" then return main.copy_songs() end
  if kind == "paste" then return main.paste_songs() end
  if kind ~= "selectall" or #current_list() == 0 then return false end

  self.picked:all(current_list())
  print(("music: %s chosen"):format(count(self.picked:count(), "song")))
  win.dirty = true
  return true
end

function main:can_edit(kind)
  if kind == "paste" then return playlist_shown() ~= nil end

  return (kind == "selectall" or kind == "copy") and (view == "songs" or view == "album" or view == "search")
         and #current_list() > 0
end

--
-- Pressed songs followed: up and down their own playlist they are moved, with
-- a line where they would go; out of the list they become the desktop's drag,
-- which the sidebar's playlists take. Returns true when it took the event.
--
local function follow_held(action, x, y)
  if action == "move" then
    if not held.moving and math.abs(x - held.x) + math.abs(y - held.y) <= 4 then return true end

    held.moving = true

    if x < 0 or x >= main.w then
      local songs = main.targets(held.row)

      ui.drag(win, "songs", table.concat(main.paths_of(songs), "\n"), main.words_of(songs))
      held, drop_row = nil, nil
    elseif playlist_shown() and own_order then
      drop_row = math.max(1, math.min(#rows + 1, (y + top - HEAD_ROW + ROW // 2) // ROW + 1))
    end

    win.dirty = true
    return true
  end

  if action == "release" then
    local was, to = held, drop_row

    held, drop_row = nil, nil

    if to then
      move_songs(main.targets(was.row), to)
    elseif was.alone and not was.moving then
      main.picked:only(current_list(), was.row)
      selected = was.row
    end
    win.dirty = true
    return true
  end

  held, drop_row = nil, nil
  return false
end

function main:mouse(action, x, y, mods)
  if held and follow_held(action, x, y) then return true end

  if action == "move" then
    local over = on_big_cover(x, y) and not opened.cover

    if over ~= hover_cover then
      hover_cover = over
      win.dirty = true
    end

    return true
  end

  if action ~= "press" then return action == "release" end

  if big then
    big = false
    print("music: spectrum in the strip")
    win.dirty = true
    return true
  end

  win:focus_on(main)

  local cy = y + top

  if view == "songs" then
    if cy < HEAD_ROW then
      -- A column's name: sorted by it, and again the other way.
      local cols = column_widths(self.w)

      for i, c in ipairs(cols) do
        if i == 1 and x < c.x + c.w and playlist_shown() then
          own_order = true
          reshow()
          print("music: in the playlist's order")
          return true
        end

        if not c.hidden and x >= c.x - 10 and x < c.x + c.w and COLUMNS[i].name ~= "" then
          local key = COLUMNS[i].key

          if sort == key and not (playlist_shown() and own_order) then
            descending = not descending
          else
            sort, descending = key, false
          end

          own_order = false

          reshow()
          print(("music: sorted by %s%s"):format(key, descending and ", descending" or ""))
          return true
        end
      end

      return true
    end

    local i = (cy - HEAD_ROW) // ROW + 1

    if rows[i] then
      -- A press on the stars rates; on the star that is the rating, clears it.
      local c = column_widths(self.w)[STARS_COLUMN]

      if not c.hidden and x >= c.x and x < c.x + 5 * 13 then
        local n = (x - c.x) // 13 + 1

        selected = i
        self.picked:only(rows, i)
        rate(rows[i], n == rows[i].rating and 0 or n)
        return true
      end

      self.press_song(i, x, y, mods)
    end
  elseif view == "albums" then
    local a = card_at(albums, x, cy, TOOLBAR + 6, self.w)

    if a then open_album(a) end
  elseif view == "album" and opened then
    if on_big_cover(x, y) and not opened.cover then
      find_cover(opened)
      return true
    end

    if cy < 20 + gfx.height("ui") + 4 and x > 24 + BIG + 20 and x < 24 + BIG + 120 then
      choose_view("albums")
      return true
    end

    for i, s in ipairs(opened.songs) do
      if s.row_y and cy >= s.row_y and cy < s.row_y + ROW and x > 24 + BIG + 26 then
        self.press_song(i, x, y, mods)
      end
    end
  elseif view == "artists" then
    if x < ARTIST_LIST then
      local i = (cy - 8) // (FACE + 10) + 1

      if artists[i] then
        artist_on = artists[i]
        win.dirty = true
      end
    elseif artist_on then
      local list = {}

      for _, al in ipairs(artist_on.albums) do list[#list + 1] = al end
      for _, al in ipairs(artist_on.appears_on) do list[#list + 1] = al end

      local y0 = 18 + gfx.height("title") + gfx.height("ui") + 20
      local a = card_at(list, x - ARTIST_LIST, y, y0, self.w - ARTIST_LIST)

      if a then open_album(a) end
    end
  elseif view == "search" and found then
    -- The albums' row, then the songs' rows, as `draw_results` lays them.
    local y0 = 14

    if #found.albums > 0 then
      y0 = y0 + 24
      local a = card_at(found.albums, x, cy, y0, self.w, 120)

      if a then open_album(a) return true end

      y0 = y0 + ((#found.albums + per_row(self.w, 120) - 1) // per_row(self.w, 120)) * card_h(120)
    end

    if #found.songs > 0 then
      y0 = y0 + 24

      local i = (cy - y0) // ROW + 1

      if cy >= y0 and found.songs[i] then
        self.press_song(i, x, y, mods)
      end
    end
  end

  return true
end

-- The album under a point of the main view, wherever albums are drawn.
local function album_at(x, y)
  local cy = y + top

  if view == "albums" then return card_at(albums, x, cy, TOOLBAR + 6, main.w) end
  if view == "album" and on_big_cover(x, y) then return opened end

  if view == "artists" and artist_on and x >= ARTIST_LIST then
    local list = {}

    for _, al in ipairs(artist_on.albums) do list[#list + 1] = al end
    for _, al in ipairs(artist_on.appears_on) do list[#list + 1] = al end

    return card_at(list, x - ARTIST_LIST, y, 18 + gfx.height("title") + gfx.height("ui") + 20,
                   main.w - ARTIST_LIST)
  end

  if view == "search" and found and #found.albums > 0 then
    return card_at(found.albums, x, cy, 38, main.w, 120)
  end

  return nil
end

--------------------------------------------------------------------------
-- Up Next: what plays after this song, and what was played before it.
--------------------------------------------------------------------------

local queue_v = ui.view{ x = W - QUEUE_W, y = TOP, w = QUEUE_W, h = H - TOP - NOW_H,
                         follow = { "right", "top", "bottom" }, hidden = true }

do
local QUEUE_ROW, QUEUE_HEAD = 44, 28
local QUEUE_MOST, HISTORY_MOST = 200, 25
local queue_top = 0
local queue_held                 -- a row pressed: { pos, x, y, moving, to }

-- What the panel lists, each with its place: headings, songs to come and
-- songs played, the last first.
local function queue_rows()
  local out, y, group = {}, QUEUE_HEAD + 10, nil

  local function heading(words)
    out[#out + 1] = { heading = words, y = y, h = QUEUE_HEAD }
    y = y + QUEUE_HEAD
  end

  for _, c in ipairs(q and q:coming(QUEUE_MOST) or {}) do
    local name = c.added and "Played next, by you" or "Playing from " .. (q.from or "Songs")

    if name ~= group then
      heading(name)
      group = name
    end

    out[#out + 1] = { song = c.song, pos = c.pos, fixed = c.fixed, y = y, h = QUEUE_ROW }
    y = y + QUEUE_ROW
  end

  if not group then heading("Nothing after this song") end

  local played = lib:songs{ where = { field = "plays", op = ">", value = 0 },
                            sort = "played", descending = true, from = 1, count = HISTORY_MOST }

  if #played > 0 then heading("History") end

  for _, s in ipairs(played) do
    out[#out + 1] = { song = s, past = true, y = y, h = QUEUE_ROW }
    y = y + QUEUE_ROW
  end

  return out, y
end

local function queue_row_at(y)
  for _, r in ipairs((queue_rows())) do
    if r.song and y + queue_top >= r.y and y + queue_top < r.y + r.h then return r end
  end

  return nil
end

function queue_v:draw(g)
  local list, tall = queue_rows()

  queue_top = math.max(0, math.min(queue_top, tall - self.h))
  g:fill(0, 0, self.w, self.h, "panel")

  for _, r in ipairs(list) do
    local y = r.y - queue_top

    if y + r.h > QUEUE_HEAD and y < self.h then
      if r.heading then
        g:text(16, y + 8, ui.fitted(r.heading, self.w - 32, "ui"), theme.text_dim, nil, "ui")
      else
        local s = lib:song(r.song.path) or r.song
        local a = s.album_id and lib:album(s.album_id) or { title = s.album or s.title }
        local t = s.duration_ms and minutes(s.duration_ms) or ""
        local tw = gfx.measure(t, "ui")
        local room = self.w - 60 - tw - 26
        local ink = r.past and theme.text_dim or theme.text

        draw_cover(g, a, 16, y + 5, 34, CARD)
        g:text(60, y + 5, ui.fitted(song_title(s), room, "ui"), ink, nil, "ui")
        g:text(60, y + 5 + gfx.height("ui"), ui.fitted(s.artist or "", room, "ui"),
               theme.text_dim, nil, "ui")
        g:text(self.w - 16 - tw, y + (r.h - gfx.height("ui")) // 2, t, theme.text_dim, nil, "ui")

        if queue_held and queue_held.to == r.pos and r.pos then
          g:fill(0, y - 1, self.w, 2, theme.accent)
        elseif queue_held and queue_held.to == (r.pos or -2) + 1 and r.pos == #q.order then
          g:fill(0, y + r.h - 1, self.w, 2, theme.accent)
        end
      end
    end
  end

  -- The title and Clear stay as the rest scrolls under them.
  g:fill(0, 0, self.w, QUEUE_HEAD + 8, "panel")
  g:text(16, 12, "Up Next", theme.text, nil, "label")

  if q and q:coming(1)[1] then
    g:text(self.w - 16 - gfx.measure("Clear", "ui"), 12, "Clear", theme.accent, nil, "ui")
  end

  g:fill(0, 0, 1, self.h, theme.line_soft)
end

function queue_v:wheel(n)
  queue_top = math.max(0, queue_top - n * ui.WHEEL_ROWS * QUEUE_ROW)
  win.dirty = true
  return true
end

function queue_v:mouse(action, x, y)
  local h = queue_held

  if action == "press" then
    if y < QUEUE_HEAD + 8 then
      if q and x > self.w - 24 - gfx.measure("Clear", "ui") then
        print(("music: up next cleared of %s"):format(count(q:clear(), "song")))
      end
    else
      local r = queue_row_at(y)

      if r and double("queue" .. (r.pos or r.song.path)) then
        if r.past then play_soon({ r.song }, true) q:next() else q:go(r.pos) end
        now = q:now()
      elseif r and r.pos and not r.fixed then
        queue_held = { pos = r.pos, x = x, y = y }
      end
    end
  elseif action == "move" and h then
    if h.moving or math.abs(y - h.y) > 4 then
      h.moving = true
      local r = queue_row_at(y - QUEUE_ROW // 2)

      h.to = r and r.pos and r.pos + 1 or queue_row_at(y) and queue_row_at(y).pos or h.to
    end
  elseif action == "release" and h then
    queue_held = nil

    if h.to and q:move(h.pos, h.to) then print("music: up next moved") end
  end

  win.dirty = true
  return true
end

function queue_v:on_context(x, y)
  local r = queue_row_at(y)

  if not r then return false end

  local items = { { text = "Play now", on_choose = function()
    if r.past then play_soon({ r.song }, true) q:next() else q:go(r.pos) end
  end } }

  if r.past then
    items[2] = { text = "Play next", on_choose = function() play_soon({ r.song }, true) end }
  else
    items[2] = { text = "Remove", disabled = r.fixed, on_choose = function()
      if q:remove(r.pos) then print("music: up next lost " .. song_title(r.song)) end
      win.dirty = true
    end }
  end

  win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, items)
  return true
end

-- Songs dropped on Up Next play later.
function queue_v:drop(kind, payload)
  local songs = {}

  for i, path in ipairs(dropped_songs(kind, payload) or {}) do songs[i] = lib:song(path) end

  if #songs > 0 then play_soon(songs, false) end
  ui.dropped(win, #songs > 0, 0, #songs == 0 and "drop songs of the library here" or nil)
  return #songs > 0
end

function show_queue(on)
  queue_shown, queue_v.hidden = on, not on
  relayout()
  print("music: up next " .. (on and "shown" or "hidden"))
end
end

--------------------------------------------------------------------------
-- The column browser: Genre, Artist and Album over the song list.
--------------------------------------------------------------------------

do
local LINE, NAMES = 24, 28
local NONE = { genre = "No genre", artist = "Unknown artist", album = "No album" }

browse.HEIGHT = NAMES + 7 * LINE
browse.view = ui.view{ x = SIDE, y = TOP, w = W - SIDE, h = browse.HEIGHT, hidden = true }

local v = browse.view

-- Column `i`: its name, what it offers, where it starts and how wide it is.
local function column(i)
  local name = library.COLUMNS[i].name
  local w = v.w // 3

  return name, browse.offered[name] or {}, (i - 1) * w, i == 3 and v.w - 2 * w or w
end

local function at(x) return math.max(1, math.min(3, x // (v.w // 3) + 1)) end

function v:draw(g)
  local th = gfx.height("ui")

  g:fill(0, 0, self.w, self.h, theme.window)

  for i = 1, 3 do
    local name, values, x, w = column(i)
    local first = browse.top[name]

    for n = first, math.min(#values, first + 6) do
      local y = NAMES + (n - first) * LINE
      local on = browse.pick[name] == values[n]
      local words = n == 0 and ("All (%s)"):format(count(#values, name))
                    or values[n] ~= "" and values[n] or NONE[name]

      if on then g:fill(x, y, w, LINE, theme.accent) end

      g:text(x + 12, y + (LINE - th) // 2, ui.fitted(words, w - 24, "ui"),
             on and theme.text_on or n == 0 and theme.text or theme.text_dim, nil, "ui")
    end

    g:text(x + 12, (NAMES - th) // 2, name:sub(1, 1):upper() .. name:sub(2), theme.text_dim, nil, "ui")
    if i > 1 then g:fill(x, 0, 1, self.h, theme.line_soft) end
  end

  g:fill(0, NAMES - 1, self.w, 1, theme.line_soft)
  g:fill(0, self.h - 1, self.w, 1, theme.line_soft)
end

function v:wheel(n, x)
  local name, values = column(at(x or 0))

  browse.top[name] = math.max(0, math.min(#values - 6, browse.top[name] - n * ui.WHEEL_ROWS))
  win.dirty = true
  return true
end

function v:mouse(action, x, y)
  if action ~= "press" or y < NAMES then return true end

  local name, values = column(at(x))
  local n = browse.top[name] + (y - NAMES) // LINE

  if n > #values then return true end

  browse.pick[name] = values[n]
  top, selected = 0, 1
  reshow()
  print(("music: %s %s, %s"):format(name, values[n] or "all", count(#rows, "song")))
  return true
end

function browse.show(on)
  browse.shown = on
  if on and view ~= "songs" then choose_view("songs") end
  reshow()
  print("music: columns " .. (on and "shown" or "hidden"))
end
end

local remove_cover               -- below, with the dots

-- The playlists an album's songs can go into.
local function album_lists(a)
  local paths = {}

  for i, s in ipairs(a.songs) do paths[i] = s.path end

  local out = { { text = "New playlist\u{2026}", on_choose = function() new_playlist(paths) end } }

  for _, name in ipairs(lib:playlists()) do
    out[#out + 1] = { text = name, on_choose = function() add_to(name, paths) end }
  end

  return out
end

--
-- **An album's right click** (`covers.html`): Find cover when it has none
-- or only a found one, Remove cover when the one it has was found here.
-- Choose picture... is C4's, and is not offered until it does something.
--
function main:on_context(x, y)
  local s, i = song_at(x, y)

  if s then
    if not self.picked:has(s) then self.picked:only(current_list(), i) end
    selected = i
    win.dirty = true
    win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, song_menu(s, i))
    return true
  end

  local a = album_at(x, y)

  if not a then return false end

  local found_one = a.cover and a.cover.found
  local items = {
    { text = "Find cover", disabled = a.cover ~= nil and not found_one,
      on_choose = function() find_cover(a) end },
    { text = "Remove cover", disabled = not found_one, on_choose = function() remove_cover(a) end },
    { text = "Play next", on_choose = function() play_soon(a.songs, true) end },
    { text = "Play later", on_choose = function() play_soon(a.songs, false) end },
    { text = "Add to playlist", submenu = album_lists(a) },
  }

  win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, items)
  return true
end

function main:key(c)
  local k, mods = ui.keyparts(c)
  local list = current_list()

  if (k == ui.UP and selected > 1) or (k == ui.DOWN and selected < #list) then
    if self.picked.cursor ~= selected then self.picked:only(list, selected) end
    self.picked:move(list, k == ui.UP and -1 or 1, mods)
    selected = self.picked.cursor
  elseif (c == 13 or c == 10) and list[selected] then
    play_list(list, selected)
  elseif (c == 105 or c == 73) and list[selected] then      -- I
    self.info(self.targets(selected))
    return true
  elseif k == ui.PAGEDOWN then
    scroll_by(main.h - ROW)
    return true
  elseif k == ui.PAGEUP then
    scroll_by(-(main.h - ROW))
    return true
  else
    return false
  end

  keep_in_view()
  win.dirty = true
  return true
end

--------------------------------------------------------------------------
-- What the published controls say, for Automations and the gate: what is
-- playing and the badge, read as a person reads them.
--------------------------------------------------------------------------

local said_now = ui.view{ x = 0, y = 0, w = 0, h = 0, control = "display", name = "Now playing" }

function said_now:read()
  local s, live = now.song, browse.radio:now()

  if live then return live.title .. " \u{2014} " .. live.by end
  if not s then return "" end

  return ("%s \u{2014} %s \u{2014} %s"):format(s.title or "", s.artist or "", s.album or "")
end

local said_badge = ui.view{ x = 0, y = 0, w = 0, h = 0, control = "display", name = "Badge" }

function said_badge:read()
  return (badge_of(now.source)) or ""
end

--------------------------------------------------------------------------
-- Laying it out, as the view and the size say.
--------------------------------------------------------------------------

function place_buttons()
  local in_album = view == "album" and opened ~= nil

  play_btn.hidden, shuffle_btn.hidden = not in_album, not in_album
  album_sort_box.hidden = view ~= "albums"
  browse.radio.view.hidden = view ~= "radio" or big
  browse.add_station.hidden = view ~= "radio"
  search.hidden = view == "radio"

  if in_album then
    local x = SIDE + 24 + BIG + 26
    -- Below the facts line (at + 8, a line of "ui" tall) with room to
    -- breathe: at + 22 the buttons sat on its last two pixels.
    local y = main.y - top + 40 + gfx.height("title") + gfx.height("text") + 8
              + gfx.height("ui") + 10

    play_btn.x, play_btn.y = x, y
    shuffle_btn.x, shuffle_btn.y = x + play_btn.w + 10, y

    -- Scrolled off the top of the view, they are not there to press.
    if y < main.y then play_btn.hidden, shuffle_btn.hidden = true, true end
  end

  if view == "albums" then
    album_sort_box.x, album_sort_box.y = SIDE + 56, main.y + 6 - top
    if album_sort_box.y < main.y then album_sort_box.hidden = true end
  end
end

function relayout()
  place_main()

  local under = TOP + (finding and BAND or 0)

  queue_v.x, queue_v.y = W - QUEUE_W, under
  queue_v.w, queue_v.h = QUEUE_W, H - NOW_H - under
  browse.view.hidden = not (browse.shown and view == "songs")
  browse.view.y, browse.view.w, browse.view.h = under, main.w, browse.HEIGHT

  if view == "songs" then
    local names = { songs = "Songs" }
    local title = names[source] or source:gsub("^%a+:", "")

    local picked = {}

    for _, c in ipairs(browse.shown and library.COLUMNS or {}) do
      local v = browse.pick[c.name]

      if v and v ~= "" then picked[#picked + 1] = v end
    end

    header.title, header.sub = title, picked[1] and table.concat(picked, " \u{b7} ") or nil
  elseif view == "albums" then
    header.title, header.sub = "Albums", nil
  elseif view == "album" and opened then
    header.title, header.sub = opened.title or "Album", album_sub(opened)
  elseif view == "radio" then
    header.title, header.sub = "Radio", count(#browse.radio.list, "station")
  elseif view == "artists" then
    header.title, header.sub = "Artists", nil
  elseif view == "search" then
    local r = found or { songs = {}, albums = {} }

    header.title = "Search"
    header.sub = ("%s, %s"):format(count(#r.songs, "song"), count(#r.albums, "album"))
  end

  if side then
    side.items = sidebar_items()

    if view == "albums" or view == "album" then
      side.selected = "albums"
    elseif view == "artists" or view == "radio" then
      side.selected = view
    elseif view == "songs" then
      side.selected = source
    else
      side.selected = nil
    end
  end

  place_buttons()
  win.dirty = true
end

play_btn.on_click = function()
  if opened then
    if q and q.shuffled then q:shuffle(false) end
    play_list(opened.songs, 1)
  end
end

shuffle_btn.on_click = function()
  if opened and q then
    q.shuffled = true
    local first = 1 + (sys.ticks() % math.max(1, #opened.songs))

    play_list(opened.songs, first)
  end
end

album_sort_box.on_change = function(_, value)
  album_sort = value
  reshow()
end

function search:on_change()
  query = self.text or ""

  if query == "" then
    choose_view("songs")
    return
  end

  found = lib:search(query)
  view = "search"
  top, selected = 0, 1
  relayout()
  print(("music: search %q: %s, %s, %s"):format(query, count(#found.songs, "song"),
        count(#found.albums, "album"), count(#found.artists, "artist")))
end

function search:on_enter()
  if found and found.songs[1] then play_list(found.songs, 1) end
end

side = ui.sidebar{ x = 0, y = TOP + 8, w = SIDE - 1, h = H - TOP - FOOT - 12 - NOW_H,
                   follow = { "left", "top", "bottom" },
                   items = sidebar_items(), selected = "songs",
                   on_select = function(_, id)
                     query, search.text = "", ""

                     if id == "albums" or id == "artists" or id == "radio" then
                       choose_view(id)
                     else
                       source, own_order = id, true
                       rows = songs_of(source)
                       choose_view("songs")
                     end
                   end }

function side:on_action(id)
  if id == "new_playlist" then new_playlist() end
  if id == "new_smart" then edit_smart() end
end

function side:on_context(x, y)
  local item = self:item_at(y)
  local name = item and tostring(item.id):match("^playlist:(.*)$")

  local smart = item and lib:smart_list(tostring(item.id):match("^smart:(.*)$") or "")

  if smart then
    local items = { { text = "Edit\u{2026}", on_choose = function() edit_smart(smart.name) end } }

    if not smart.shipped then
      items[2] = { text = "Move to Trash", on_choose = function() remove_smart(smart.name) end }
    elseif smart.changed then
      items[2] = { text = "Put back the original", on_choose = function() remove_smart(smart.name) end }
    end

    win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, items)
    return true
  end

  if not name then return false end

  win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, {
    { text = "Rename\u{2026}", on_choose = function() rename_playlist(name) end },
    { text = "Move to Trash", on_choose = function() remove_playlist(name) end },
  })
  return true
end

-- Songs dropped on a playlist join it; on New playlist, begin one.
function side:drop(kind, payload, _, y)
  local item = self:item_at(y)
  local name = item and tostring(item.id):match("^playlist:(.*)$")
  local songs = dropped_songs(kind, payload)

  local ok = false

  if songs and #songs > 0 and name then
    ok = add_to(name, songs)
  elseif songs and #songs > 0 and item and item.id == "new_playlist" then
    new_playlist(songs)
    ok = true
  end

  ui.dropped(win, ok, 0, not ok and "drop songs of the library on a playlist" or nil)
  return ok
end

function win:on_resize(w, h)
  if self.folded then return end

  W, H = w, h
  place_now(w)
  place_main()
  relayout()
end

--
-- **The keys** (`player.md`, tier 1): Space plays and pauses, Return plays
-- the row chosen (the list's own), Control F searches, Control L shows the
-- song playing, Escape goes back from an album. What a focused field takes
-- - a space typed into the search - never reaches here.
--
--
-- **A keyboard's media keys**, which the desktop sends here when Music is
-- the one making sound, or the one open (`wm.lua`, `media_key`).
--
function win:on_media(action)
  if browse.radio:now() then
    if action == "stop" then browse.radio:stop()
    else band_act(({ play = "play", next = "next", previous = "prev" })[action]) end
    return true
  end

  if not q then return false end

  if action == "play" then
    if now.song then q:toggle() else play_list(current_list(), selected) end
  elseif action == "next" then
    q:next()
  elseif action == "previous" then
    q:previous()
  elseif action == "stop" then
    if q.playing then q:pause() end
  else
    return false
  end

  print("music: " .. action .. ", from a media key")
  win.dirty = true
  return true
end

-- Control L, and the dots' row: the song playing, chosen in Songs.
function show_playing()
  if browse.radio:now() then return choose_view("radio") end
  if not now.song then return end

  source = "songs"
  rows = songs_of(source)
  choose_view("songs")

  for i, s in ipairs(rows) do
    if s.path == now.song.path then
      selected = i
      main.picked:only(current_list(), i)
    end
  end

  keep_in_view()
end

--------------------------------------------------------------------------
-- Covers from the network (`docs/covers.md`): Find covers and Find cover
-- begin it, the window's clock steps it, and an uncertain answer comes to
-- a person on a sheet.
--------------------------------------------------------------------------

local function covers_began(n, what)
  if n > 0 then
    finding = true
    place_main()
    relayout()
  end

  print(("music: finding covers, %d %s"):format(n, what))
end

-- Find covers: every album with no picture that was not asked about before.
local function find_covers()
  covers_began(finder:find_all(lib:albums()), "to ask about")
end

-- Find cover: this album, asked again.
function find_cover(a)
  covers_began(finder:find(a), "for " .. tostring(a.title))
end

function remove_cover(a)
  finder:remove(a)
  print(("music: cover removed from %s"):format(tostring(a.title)))
  reshow()
end

local function stop_covers()
  finder:stop()
  print("music: finding covers stopped")
  win.dirty = true
end

stop_btn.on_click = stop_covers

--
-- **The candidates** (`covers.html`, *When the answer is not certain*): up
-- to six pictures, each with the release it came from, one chosen;
-- None of these remembered; Escape puts it away for the next time.
--

local SHEET_W, CELL, CELL_GAP = 640, 150, 18

local function show_ask(ask)
  local chosen = 1
  local rows = (#ask.candidates + 2) // 3
  local cell_h = CELL + 10 + 2 * gfx.height("ui")
  local title = ask.job.kind == "song" and ("Which one is \u{201c}%s\u{201d}?"):format(ask.what)
                or ("Which one is %s?"):format(ask.what)
  local s = ui.sheet{ title = title, w = SHEET_W }

  s:top(48)
  s:text(ask.why)

  local grid_y = 48 + 2 * (gfx.height("ui") + 3) + 6
  local grid = ui.view{ x = 18, y = grid_y, w = SHEET_W - 36, h = rows * (cell_h + CELL_GAP) }
  local left = (grid.w - 3 * CELL - 2 * CELL_GAP) // 2

  local function cell_place(i)
    return left + ((i - 1) % 3) * (CELL + CELL_GAP), ((i - 1) // 3) * (cell_h + CELL_GAP)
  end

  function grid:draw(g)
    for i, c in ipairs(ask.candidates) do
      local x, y = cell_place(i)

      draw_cover(g, { title = c.title, cover = c.file and { path = c.file } or nil }, x, y, CELL, CELL)

      if i == chosen then g:frame_round(x - 3, y - 3, CELL + 6, CELL + 6, theme.accent, theme.radius.control) end

      local facts = { c.artist or "?" }

      if c.year then facts[#facts + 1] = tostring(c.year) end
      if c.country then facts[#facts + 1] = c.country end

      g:text(x, y + CELL + 6, ui.fitted(c.title or "?", CELL, "ui"), theme.text, nil, "ui")
      g:text(x, y + CELL + 6 + gfx.height("ui"), ui.fitted(table.concat(facts, " \u{00b7} "), CELL, "ui"),
             theme.text_dim, nil, "ui")
    end
  end

  function grid:mouse(action, x, y)
    if action ~= "press" then return true end

    for i in ipairs(ask.candidates) do
      local cx, cy = cell_place(i)

      if x >= cx and x < cx + CELL and y >= cy and y < cy + cell_h then
        chosen = i
        win.dirty = true
      end
    end

    return true
  end

  s:put(grid)
  s:top(grid_y + grid.h)
  s:put(ui.label{ x = 18, y = grid_y + grid.h + 18, w = 260, h = gfx.height("ui"),
                  text = "From MusicBrainz and the Cover Art Archive", role = "ui",
                  color = "text_dim" })

  local function close()
    sheet = nil
    s:close()
    win.dirty = true
  end

  s:foot{ { "Use this cover", function()
              print(("music: cover chosen for %s, %s"):format(ask.what,
                    tostring(ask.candidates[chosen].title)))
              finder:choose(ask, chosen)
              close()
              covers_began(1, "chosen")
            end, true },
          { "None of these", function()
              print(("music: none of these for %s"):format(ask.what))
              finder:none_of_these(ask)
              close()
            end } }

  sheet = { view = s, ask = ask, close = close }
  win:add(s)
  print(("music: which one is %s? %d candidates"):format(ask.what, #ask.candidates))
end

-- What could not be read, each with why.
function nowv.show_problems()
  local s = ui.sheet{ title = "Couldn't read everything", w = 520 }
  local list = table.move(problems, 1, #problems, 1, {})

  for _, p in ipairs(lib:problems()) do list[#list + 1] = p end

  s:top(52)
  for i = 1, math.min(#list, 6) do
    s:text(list[i].path, "text")
    s:text((list[i].why:gsub("^%l", string.upper):gsub("%.?$", ".", 1)))
  end
  if #list > 6 then s:text(("And %d more."):format(#list - 6)) end

  local function close()
    sheet = nil
    s:close()
    win.dirty = true
  end

  s:foot{ { "Try Again", function()
              close()
              for i = #problems, 1, -1 do
                if fs.getattr(problems[i].path) then table.remove(problems, i) end
              end
              nowv.refresh()
            end },
          { "Close", close, true } }
  sheet = { view = s, close = close }
  win:add(s)
  print(("music: couldn't read %s: %s"):format(list[1].path, list[1].why))
end

side_ground.on_unread = nowv.show_problems

--
-- **The dots** (`hig.md` 4): every command Music has - the band's, the
-- sidebar's three views, Control L and Control F - in groups, Shortcuts at
-- the foot. Music had none until 4 December 2026.
--
dots = ui.dots(function()
  local playing = q and q.playing
  local mode = q and q.repeat_mode or "off"
  local shown = view == "album" and "albums" or view
  local items = {
    { heading = true, text = "Playback" },
    { text = playing and "Pause" or "Play", hint = "Space", on_choose = function() band_act("play") end },
    { text = "Next", disabled = not now.song, on_choose = function() band_act("next") end },
    { text = "Previous", disabled = not now.song, on_choose = function() band_act("prev") end },
    { text = "Shuffle", mark = q and q.shuffled, on_choose = function() band_act("shuffle") end },
    { text = "Repeat All", mark = mode == "all",
      on_choose = function() band_act("repeat", mode == "all" and "off" or "all") end },
    { text = "Repeat One", mark = mode == "one",
      on_choose = function() band_act("repeat", mode == "one" and "off" or "one") end },
    { text = "Even Volume", submenu = nowv.setting_menu("even", "even", {
      { "off", "Off" }, { "song", "By Song" }, { "album", "By Album" } }) },
    { text = "Crossfade", submenu = nowv.setting_menu("fade", "crossfade", {
      { 0, "Off" }, { 2, "2 Seconds" }, { 4, "4 Seconds" }, { 8, "8 Seconds" }, { 12, "12 Seconds" } }) },
    { text = "Output", submenu = nowv.output_rows(), disabled = #nowv.devices == 0 },
    { heading = true, text = "View" },
  }

  for _, v in ipairs({ { "songs", "Songs" }, { "albums", "Albums" }, { "artists", "Artists" }, { "radio", "Radio" } }) do
    items[#items + 1] = { text = v[2], mark = shown == v[1],
                          on_choose = function() side.on_select(side, v[1]) end }
  end

  items[#items + 1] = { text = "The Song Playing", hint = "Ctrl L", disabled = not now.song,
                        on_choose = show_playing }
  items[#items + 1] = { text = "Up Next", hint = "Ctrl U", mark = queue_shown,
                        on_choose = function() band_act("queue") end }
  items[#items + 1] = { text = "Equaliser", hint = "Ctrl E", mark = not nowv.panel.hidden,
                        on_choose = function() band_act("eq") end }
  items[#items + 1] = { text = "Signal Path", mark = not nowv.path.hidden, disabled = not now.song,
                        on_choose = function() band_act("path") end }
  items[#items + 1] = { text = "Column Browser", hint = "Ctrl B", mark = browse.shown,
                        on_choose = function() browse.show(not browse.shown) end }
  items[#items + 1] = { text = "Mini Player", on_choose = function() win:fold(true) end }
  items[#items + 1] = { text = "Big Spectrum", mark = big, on_choose = function() band_act("spec") end }
  items[#items + 1] = { heading = true, text = "Library" }
  items[#items + 1] = { text = "New playlist\u{2026}", on_choose = function() new_playlist() end }
  items[#items + 1] = { text = "New smart playlist\u{2026}", on_choose = function() edit_smart() end }
  items[#items + 1] = { text = "Add station\u{2026}", on_choose = function() browse.radio:add() end }
  items[#items + 1] = { text = "Search", hint = "Ctrl F", on_choose = function() win:focus_on(search) end }
  items[#items + 1] = finder:busy()
                      and { text = "Stop finding covers", on_choose = stop_covers }
                      or { text = "Find covers", on_choose = find_covers }
  items[#items + 1] = ui.shortcuts_foot()

  return items
end)

header.right[#header.right + 1] = dots
header:add(dots)

function win:on_key(c)
  -- Escape puts the candidates away, unanswered: asked again next time.
  if c == 27 and sheet then
    if sheet.ask then finder:later(sheet.ask) end
    sheet.close()
    return true
  end

  -- The mini player: Escape opens the window again, and only Space plays.
  if self.folded and c ~= 32 then
    if c == 27 then self:fold(false) end
    return true
  end

  if c == 32 then
    if browse.radio:now() then band_act("play")
    elseif q and now.song then q:toggle()
    else play_list(current_list(), selected) end
    win.dirty = true
    return true
  elseif c == 6 then
    if search.hidden then choose_view("songs") end
    win:focus_on(search)
    return true
  elseif c == 2 then
    browse.show(not browse.shown)
    return true
  elseif c == 21 then
    band_act("queue")
    return true
  elseif c == 5 then
    band_act("eq")
    return true
  elseif c == 27 and not nowv.panel.hidden then
    band_act("eq")
    return true
  elseif c == 27 and not nowv.path.hidden then
    band_act("path")
    return true
  elseif c == 12 then
    show_playing()
    return true
  elseif c == 27 and big then
    big = false
    print("music: spectrum in the strip")
    win.dirty = true
    return true
  elseif c == 27 and view == "album" then
    choose_view("albums")
    return true
  end

  return false
end

--------------------------------------------------------------------------
-- The window's clock: the library refreshed, the queue fed, the server
-- asked what it did. Never in a paint.
--------------------------------------------------------------------------

local function start_refresh(folders)
  if refreshing then return end

  lib:start(folders)
  refreshing = true
  began_refresh = sys.ticks()
end

nowv.refresh = start_refresh

-- Once the library has the song asked for, its album plays from it.
local function play_given()
  local s = given and lib:song(given)

  if not s then return false end

  local a = s.album_id and lib:album(s.album_id)
  local list = a and a.songs or { s }
  local at = 1

  for i, x in ipairs(list) do
    if x.path == s.path then at = i end
  end

  given = nil

  if a then open_album(a) end

  play_list(list, at)
  return true
end

local asked_server = 0
local spectrum_said = 0

-- What the spectrum says, for the log and the suite: its loudest band, at
-- which frequency, and the levels.
local function spectrum_line()
  local most, at = -999, 1

  for k = 1, 31 do
    if spectrum.reading[k] and spectrum.reading[k] > most then most, at = spectrum.reading[k], k end
  end

  return ("music: spectrum loudest band %d (%.0f Hz) at %.1f dB, L %.1f R %.1f dB"):format(
    at, 10 ^ ((12 + at) / 10), most, spectrum.reading.rms_l or -96, spectrum.reading.rms_r or -96)
end
local painted = 0
local first_pass = true

function win:on_frame()
  local t = sys.ticks()
  local changed = false

  if first_pass then
    first_pass = false
    place_now(W)

    -- The song asked for: its own folder read first, so it plays at once,
    -- and then the whole library.
    start_refresh(given and { files.parent(given) } or nil)
  end

  if refreshing then
    local done, counts = lib:step(4)

    if done then
      refreshing = false
      print(("music: library %s, %s, %s (read %d, kept %d) in %d ms"):format(
        count(#(lib:songs()), "song"), count(#lib:albums(), "album"),
        count(#lib:artists(), "artist"), counts and counts.read or 0, counts and counts.kept or 0,
        (sys.ticks() - began_refresh) * 1000 // hz))
      reshow()

      if given then
        play_given()

        -- Then everything else; the song's folder was the first pass.
        start_refresh()
      end
    end

    changed = true
  end

  -- Covers: one step of the lookup under way, a cover that arrived shown,
  -- and the band put away when it is all done.
  if finder:busy() then
    finder:step()

    if lib.dirty and not refreshing then reshow() end

    changed = true
  elseif finding then
    finding = false
    place_main()
    reshow()
  end

  if sheet and sheet.tick then sheet.tick() end
  if not sheet and not self.folded and finder:ask() then show_ask(finder:ask()) end

  if browse.radio:tick() then changed = true end

  local live = browse.radio:now()

  if q then
    q:tick()
    now = q:now()

    local s = nowv.song()

    if live then
      self:now_playing(live.title .. (live.by ~= "" and " \u{2014} " .. live.by or ""), not live.playing)
    else
      self:now_playing(s and song_title(s) .. (s.artist and " \u{2014} " .. s.artist or ""), not q.playing)
    end

    nowv.eq:follow(q:stream_id())

    -- Four times a second: what the server did to this stream.
    if now.song and t - asked_server > hz // 4 then
      asked_server = t

      local id = q:stream_id()

      local others = {}
      local list, server = audio.streams()

      nowv.reach = nil

      for _, st in ipairs(list) do
        if st.stream == id then
          verdict = { exact = st.exact, why = st.why }
          nowv.reach = { stream = st, others = others, server = server or {} }
          nowv.eq:check(st.why)
        elseif st.peak > 0 then
          others[#others + 1] = st.name
        end
      end

      if not nowv.path.hidden then nowv.show_path(true) end

      local badge = badge_of(now.source)

      if badge ~= badge_said and verdict then
        badge_said = badge
        print("music: badge " .. tostring(badge))
      end
    end

    -- The spectrum read every pass - a load from the ring, no message -
    -- and painted while it moves; the bar and the time ten times a second.
    local live = ui.spectrum.feed(spectrum, live and browse.radio or q)
    local moving = not self.folded and ui.spectrum.moving(spectrum)

    if live and t - spectrum_said > hz * 2 then
      spectrum_said = t
      print(spectrum_line())

      -- A machine stopped for longer than the device holds is heard as a gap.
      local off = nowv.held_off and nowv.held_off() or 0

      if off > audio.device_holds() then
        print(("music: the machine stopped for %.1f ms"):format(off))
      end

      nowv.held_off = audio.held_off_since()
    end

    if moving then
      changed = true
    elseif q.playing and t - painted > hz // 10 then
      painted = t
      changed = true
    end

    self.poll_wait_ticks = (q.playing or refreshing or moving or finding
                             or live or browse.radio.probe) and 1 or nil
  else
    self.poll_wait_ticks = (refreshing or finding or browse.radio.probe) and 1 or nil
  end

  return changed
end

-- Internet radio (`radiopage.lua`): its page over the main view, and the
-- header's Add station where the search is on the others.
browse.radio = use("/Kosmos/Libraries/radiopage.lua").open{
  win = win, x = SIDE, y = TOP, w = W - SIDE, h = H - TOP - NOW_H,
  follow = { "left", "right", "top", "bottom" },
  on_play = function() if q and q.playing then q:pause() end end,
  sheet = function(handle) sheet = handle end,
  on_list = function() relayout() end }
browse.add_station = ui.button{ text = "Add Station\u{2026}", name = "Add station", hidden = true,
                                on_click = function() browse.radio:add() end }
browse.add_station:fit()
table.insert(header.right, 1, browse.add_station)
header:add(browse.add_station)

-- A folder's pulse: what changed in it read again, a slice at a time.
win:watch_folder(MUSIC, function() start_refresh() end)

for _, v in ipairs({ side_ground, side, header, nowv, main, browse.view, browse.radio.view, queue_v, finding_v, stop_btn, play_btn,
                     shuffle_btn, album_sort_box, said_now, said_badge }) do
  win:add(v)
end

-- The equaliser (`equaliser.lua`): its panel over the strip, by EQ.
nowv.panel = nowv.eq:panel{ x = 0, y = 0, follow = { "right", "bottom" }, ask = function(done)
  ask_name("Save preset", "", "Save", function(name)
    if name == "" then return nil, "a preset needs a name" end
    return done(name)
  end)
end }
win:add(nowv.panel)

-- The signal path (`signalpath.lua`): its panel over the strip, by the
-- song's format. It says what the server last said, four times a second.
do
  local signalpath = use("/Kosmos/Libraries/signalpath.lua")

  nowv.path = signalpath.panel{ x = 98, follow = { "bottom" },
    bottom = function() return H - NOW_H - 10 end,
    outputs = function() return nowv.output_rows() end,
    read = function()
      local reach = nowv.reach or { server = {} }

      return signalpath.of{
        path = now.song and now.song.path, source = now.source, fading = now.fading,
        stream = reach.stream, others = reach.others,
        master = reach.server.master, master_muted = reach.server.master_muted,
        device = audio.playing(audio.devices()),
        equaliser = nowv.eq.on and (nowv.eq:preset() or "Custom") or nil }
    end }
  win:add(nowv.path)

  local said_path = ""

  function nowv.show_path(on)
    if on then
      nowv.panel.hidden = true
      nowv.path:refresh()
    end

    local words = on and nowv.path:read() or "hidden"

    if words ~= said_path then
      said_path = words
      if on then
        print(("music: signal path at %d,%d, %d tall"):format(nowv.path.x, nowv.path.y, nowv.path.h))
        for _, line in ipairs(nowv.path:said()) do print("music: path " .. line) end
      else
        print("music: signal path hidden")
      end
    end

    nowv.path.hidden = not on
    win.dirty = true
  end
end

function nowv.show_eq(on)
  if on and not nowv.path.hidden then nowv.show_path(false) end
  nowv.panel.hidden = not on
  win:focus_on(on and nowv.panel.children[4] or main)
  print("music: equaliser " .. (on and ("shown at %d,%d"):format(nowv.panel.x, nowv.panel.y)
                                or "hidden"))
  win.dirty = true
end

--
-- **The mini player** (`miniplayer.lua`): this window folded to its cover,
-- its song and its buttons, and opened again as it was. Folded, the window
-- holds the one view and none of the others.
--
do
  local miniplayer = use("/Kosmos/Libraries/miniplayer.lua")

  -- "96/24" for a lossless song, "320 kbps" for another.
  local function short_badge(src)
    if src and src.lossless and src.rate and src.bits then
      return ("%s/%d"):format(khz(src.rate), src.bits)
    end

    return src and (src.bitrate or 0) > 0 and ("%d kbps"):format(src.bitrate // 1000) or nil
  end

  local mini = miniplayer.view{
    now = function()
      local s, live = nowv.song(), browse.radio:now()

      if live then return { title = live.title, by = live.by, badge = "Live", at = live.seconds, playing = live.playing } end

      return { title = s and song_title(s), badge = s and short_badge(now.source),
               by = s and (s.artist or "Unknown artist") .. (s.album and " \u{2014} " .. s.album or ""),
               at = now.at, length = now.length, playing = q and q.playing }
    end,
    cover = function(g, x, y, size)
      local live = browse.radio:now()

      if live then browse.radio.cover(g, live.station, x, y, size)
      else nowv.cover(g, nowv.song(), x, y, size) end
    end,
    act = function(name) band_act(name) end,
    seek = function(part)
      if q and not browse.radio:now() and now.song and (now.length or 0) > 0 then
        now.at = part * now.length
        q:seek(now.at)
      end
    end,
    open = function() win:fold(false) end,
    menu = function()
      return {
        { text = "Open the player", hint = "Esc", on_choose = function() win:fold(false) end },
        { text = "Keep on top", mark = win.above, on_choose = function()
          win:keep_above(not win.above)
        end },
        { text = "Close Music", on_choose = function() win:close() end },
      }
    end }

  mini.window, mini.parent = win, win.root
  mini._insets = { left = 0, top = 0, right = 0, bottom = 0 }

  local whole                    -- the window's own views, while it is folded

  function win:fold(on)
    if on == (self.folded or false) or sheet then return end

    if on then
      whole = self.root.children
      self.folded, self.root.children = true, { mini }
      self:resize(miniplayer.W, miniplayer.H)
      self:hide_lights()
      self:focus_on(mini)
    else
      if self.above then self:keep_above(false) end
      self:resize(W, H)
      self.folded, self.root.children = nil, whole
      self.root:resize(self.root.w, self.root.h)
      self:on_resize(self.root.w, self.root.h)
      self:focus_on(main)
    end

    print(("music: %s"):format(on and "the mini player" or "the whole player"))
    self.dirty = true
  end
end

place_now(W)
relayout()
win:focus_on(main)

if audio.format().period == 0 then print("music: this machine has no sound device") end

-- The outputs, now and whenever the audio server says they changed.
do
  local function hear() nowv.hear_devices(audio.devices()) end
  local code, door = win:watch_code(hear)

  if code then
    if not audio.watch(code, door) then win:drop_code(code) end
    pcall(sys.release, door)
  end

  hear()
end

win:run()

browse.radio:stop()
if q then q:close() end
