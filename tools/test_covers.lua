-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Covers kit, on this machine (`user/lib/covers.lua`, `docs/covers.md` C1).
--
--   build/host/lua tools/test_covers.lua [covers.lua]
--
-- A library made here - Dookie in a folder of its own, a song with no tags
-- at all (the M700's `basket-case.mp3`), a tagged song with no album, an
-- album MusicBrainz has never heard of and one whose artist is misspelt -
-- under an `fs` kept in memory, the real Library kit over it, and a network
-- that answers from replies recorded from MusicBrainz and the Cover Art
-- Archive on 6 December 2026 (`tools/covers-fixtures/`, trimmed to the
-- fields the kit reads; the picture is a 16 by 16 JPEG made for the test).
--
-- Held: the file name cleaned; a release, a recording and an artist
-- chosen from real replies; only titles and artists in what is sent, and
-- the agent line MusicBrainz asks for; a second between two requests to
-- MusicBrainz and a busy one asked again; the archive's two redirects
-- followed and one away from it refused; a cover in the album's own
-- folder or the covers folder as `covers.md` Q2 says, and the Library
-- showing it; `found.json` remembering found, none and removed, so Find
-- covers asks nothing twice; the candidates of an uncertain answer, chosen
-- and refused; and every lookup a step at a time, never one long call.

local kit_path = arg and arg[1] or "user/lib/covers.lua"
local FIX = "tools/covers-fixtures/"

-- Each library loaded once, as `use` keeps them on the machine: the test
-- reaches the same `http` the kit does.
local loaded = {}

use = use or function(path)
  loaded[path] = loaded[path] or dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
  return loaded[path]
end

local passed, failed = 0, 0

local function check(ok, what)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

local function slurp(name)
  local f = assert(io.open(FIX .. name, "rb"))
  local text = f:read("a")

  f:close()
  return text
end

--------------------------------------------------------------------------
-- An fs in memory: folders, files with bytes, attributes as /Home keeps
-- them.
--------------------------------------------------------------------------

local tree = {}
local stamp = 1000

local function parent(path) return path:match("^(.*)/[^/]+$") or "/" end

local function mkdirs(path)
  while path ~= "" and path ~= "/" and not tree[path] do
    tree[path] = { dir = true }
    path = parent(path)
  end
end

local function put(path, bytes)
  mkdirs(parent(path))
  stamp = stamp + 1
  tree[path] = { bytes = bytes, mtime = stamp, attrs = {} }
end

fs = {}

function fs.list(dir)
  if not (tree[dir] and tree[dir].dir) then return nil, "no such folder: " .. dir end

  local out = {}
  local pat = "^" .. dir:gsub("%p", "%%%0") .. "/([^/]+)$"

  for path in pairs(tree) do
    local name = path:match(pat)

    if name then out[#out + 1] = name end
  end

  table.sort(out)
  return out
end

function fs.getattr(path)
  local n = tree[path]

  if not n then return nil end
  if n.dir then return { kind = "directory", size = 0 } end

  local out = {}

  for k, v in pairs(n.attrs) do out[k] = v end

  out.kind, out.size, out.mtime = "file", #n.bytes, n.mtime
  return out
end

function fs.setattr(path, changes)
  local n = tree[path]

  if not n then return nil, "no such file" end

  for k, v in pairs(changes) do
    if v == "" then n.attrs[k] = nil else n.attrs[k] = v end
  end

  return true
end

function fs.read(path)
  local n = tree[path]

  if path == "/Devices/cpu" then return { counter_hz = 1000 } end

  return n and n.bytes
end

local read_only = {}             -- folders a write is refused in

function fs.write(path, bytes)
  if not (tree[parent(path)] and tree[parent(path)].dir) then return nil, "no such folder" end
  if read_only[parent(path)] then return nil, "this drive is not written to" end

  stamp = stamp + 1
  tree[path] = { bytes = bytes, mtime = stamp, attrs = {} }
  return true
end

function fs.send(path, msg)
  if msg.type == "mkdir" then
    if not (tree[parent(path)] and tree[parent(path)].dir) then return nil, "no such folder" end
    tree[path] = { dir = true }
    return true
  elseif msg.type == "delete" then
    if not tree[path] then return nil, "no such file" end
    tree[path] = nil
    return true
  end

  return nil, "not here"
end

--------------------------------------------------------------------------
-- The library: songs with the facts a tag reader would give.
--------------------------------------------------------------------------

local M = "/Home/Music"
local DOOKIE = M .. "/Green Day/Dookie"
local facts = {
  [DOOKIE .. "/01 Burnout.mp3"] = { title = "Burnout", artist = "Green Day", album = "Dookie", track = 1 },
  [DOOKIE .. "/07 Basket Case.mp3"] = { title = "Basket Case", artist = "Green Day", album = "Dookie", track = 7 },
  [M .. "/basket-case.mp3"] = {},
  [M .. "/Loose/basket case live.mp3"] = { title = "Basket Case", artist = "Green Day" },
  [M .. "/Ada Wren/Second Light/01 Harbour Lights.flac"] = { title = "Harbour Lights", artist = "Ada Wren", album = "Second Light" },
  [M .. "/Typos/01 Burnout.mp3"] = { title = "Burnout", artist = "Gren Day", album = "Dookie" },
}

for path in pairs(facts) do put(path, ("x"):rep(64)) end

-- A folder somebody else's album shares: Dookie's songs and another's.
local library = assert(loadfile("user/lib/library.lua"))()
local lib = library.open{ folders = { M }, tags_of = function(path) return facts[path] or {} end,
                          now = function() return 0 end }

lib:refresh()

local function album_named(title, artist)
  for _, a in ipairs(lib:albums()) do
    if a.title == title and (artist == nil or a.artist == artist) then return a end
  end
end

check(#lib:albums() == 5, "five albums: Dookie twice, Second Light, and two folders of loose songs - got "
      .. #lib:albums())

--------------------------------------------------------------------------
-- The network, recorded.
--------------------------------------------------------------------------

local HZ = 1000
local now = 0
local requests = {}              -- { address, at }
local busy_left = 1              -- the title-only search is busy once
local DOOKIE_RG = "314cffd4-daa5-3337-85e5-e54165a96113"
local SINGLE_RG = "590f9fc1-b706-36b8-a945-1934b75d5f84"
local JPEG = slurp("front.jpg")

local function ok_json(text)
  return ("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s")
         :format(#text, text)
end

local function ok_picture(bytes)
  return ("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n%s")
         :format(#bytes, bytes)
end

local NOT_FOUND = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"

local function unescape(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function answer(address)
  local q = unescape(address)

  if q:find("musicbrainz.org/ws/2/release?", 1, true) then
    if q:find('release:"Dookie"', 1, true) then return ok_json(slurp("release-dookie.json")) end
    return ok_json(slurp("release-none.json"))
  end

  if q:find("musicbrainz.org/ws/2/recording?", 1, true) then
    if q:find('artist:"Green Day"', 1, true) then return ok_json(slurp("recording-artist.json")) end

    if busy_left > 0 then
      busy_left = busy_left - 1
      return slurp("busy-503.http")
    end

    return ok_json(slurp("recording-title.json"))
  end

  -- The archive: Dookie's group goes round both redirects, as it does.
  if q == "https://coverartarchive.org/release-group/" .. DOOKIE_RG .. "/front-500" then
    return slurp("caa-307.http")
  end

  if q:match("^https://archive%.org/download/") then return slurp("archive-302.http") end
  if q:match("^https://dn720706%.ca%.archive%.org/") then return ok_picture(JPEG) end

  -- A single's front: a redirect somewhere that is not the archive.
  if q == "https://coverartarchive.org/release-group/" .. SINGLE_RG .. "/front-500" then
    return "HTTP/1.1 302 Found\r\nLocation: https://elsewhere.example/x.jpg\r\nContent-Length: 0\r\n\r\n"
  end

  -- Small pictures for the sheet: straight back.
  if q:match("^https://coverartarchive%.org/release%-group/.*/front%-250$") then
    return ok_picture(JPEG)
  end

  return NOT_FOUND
end

-- Each request takes two passes, as one over the network takes several.
local function fetch(address)
  requests[#requests + 1] = { address = address, at = now }
  coroutine.yield()
  return answer(address)
end

local logged = {}
local checked = {}

local covers = assert(loadfile(kit_path))()

local function finder_now()
  return covers.open{ library = lib, fetch = fetch, ticks = function() return now end, hz = HZ,
                      version = "0.12.999",
                      check = function(path) checked[#checked + 1] = path return covers.kind(fs.read(path)) ~= nil end,
                      log = function(line) logged[#logged + 1] = line end }
end

local finder = finder_now()
local steps = 0

-- The window's clock: a pass every 20 ms.
local function run()
  while finder:busy() do
    finder:step()
    steps = steps + 1
    now = now + HZ // 50
    assert(steps < 100000, "the finder never finished")
  end
end

--------------------------------------------------------------------------
-- Words.
--------------------------------------------------------------------------

local t, a = covers.cleaned("/Home/Music/01 - Green Day - Basket Case (Official Video).mp3")

check(t == "Basket Case" and a == "Green Day", "a full file name: title and artist - got "
      .. tostring(t) .. " / " .. tostring(a))

t, a = covers.cleaned("/Home/Music/basket-case.mp3")
check(t == "basket case" and a == nil, "basket-case.mp3 is the title 'basket case' - got " .. tostring(t))

t = covers.cleaned("03_Second_Light_[320kbps].flac")
check(t == "Second Light", "underscores, a track number and a bracket - got " .. tostring(t))

check(covers.norm("Simon & Garfunkel!") == "simon and garfunkel", "names compared as people read them")
check(library.cover_key({ id = "artist\0green day\0dookie" }):match("^a%-%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x$"),
      "an album's key is a- and sixteen hex digits")
check(library.cover_key({ path = "/x.mp3" }) ~= library.cover_key({ path = "/y.mp3" }),
      "two songs, two keys")

--------------------------------------------------------------------------
-- Choosing, from the real replies.
--------------------------------------------------------------------------

local json = use("/Kosmos/Libraries/json.lua")
local dookie = json.decode(slurp("release-dookie.json"))
local r = covers.choose_release(dookie, { title = "Dookie", artist = "Green Day" })

check(r.certain and r.certain.group == DOOKIE_RG, "Dookie by Green Day: one release group, certain")
check(r.certain and r.certain.year == 1994, "and its first official release is 1994's")

r = covers.choose_release(dookie, { title = "Dookie", artist = "Gren Day" })
check(r.candidates and #r.candidates >= 1 and not r.certain, "a misspelt artist is asked about, not taken")

r = covers.choose_release(dookie, { title = "Dookie" })
check(r.candidates and not r.certain, "a title with no artist is a guess, asked about")

r = covers.choose_release(json.decode(slurp("release-none.json")), { title = "Second Light", artist = "Ada Wren" })
check(r.certain == nil and r.candidates == nil, "nothing found is nothing")

local titled = json.decode(slurp("recording-title.json"))
check(covers.likely_artist(titled, "basket case") == "Green Day",
      "Basket Case with no artist: Green Day has recorded it most")
check(covers.likely_artist(titled, "no such song") == nil, "and a title nobody recorded has nobody")

local recorded = json.decode(slurp("recording-artist.json"))
r = covers.choose_recording(recorded, { title = "Basket Case", artist = "Green Day", tagged = true })
check(r.certain and r.certain.group == DOOKIE_RG,
      "a tagged Basket Case: the album its recording first appeared on, Dookie")

r = covers.choose_recording(recorded, { title = "basket case", artist = "Green Day", tagged = false })

local has_single, first = false, r.candidates and r.candidates[1]

for _, c in ipairs(r.candidates or {}) do
  if c.group == SINGLE_RG then has_single = true end
end

check(r.candidates and #r.candidates <= 6, "a file name's answer is candidates, six at most")
check(first and first.group == DOOKIE_RG, "Dookie first among them")
check(has_single, "the 1994 single among them")

local bootleg = false

for _, c in ipairs(r.candidates or {}) do
  if c.title == "Having a Blast" then bootleg = true end
end

check(not bootleg, "a bootleg is never offered")

--------------------------------------------------------------------------
-- Find covers, the whole library.
--------------------------------------------------------------------------

local queued = finder:find_all(lib:albums())

check(queued == 5, "five lookups: Dookie, Gren Day's, Second Light and two songs on their own - got "
      .. queued)
check(finder:busy() and finder:progress().total == 5, "progress counts them")

local saw_asking = false
local first_pass = finder:step()

steps = steps + 1
now = now + HZ // 50
saw_asking = finder:progress().what ~= nil

run()

check(first_pass and saw_asking, "a step begins a lookup and returns, and says what it asks about")
check(steps > #requests, "every lookup a step at a time: " .. steps .. " passes for "
      .. #requests .. " requests")

-- What went to MusicBrainz, and when.
local mb, gaps_ok, sent_paths = {}, true, false

for _, q in ipairs(requests) do
  if q.address:find("musicbrainz.org", 1, true) then mb[#mb + 1] = q end

  local plain = unescape(q.address)

  if plain:find("/Home", 1, true) or plain:find("%.mp3") or plain:find("%.flac") then sent_paths = true end
end

for i = 2, #mb do
  if mb[i].at - mb[i - 1].at < HZ then gaps_ok = false end
end

check(#mb >= 5, "MusicBrainz asked for each lookup - " .. #mb .. " requests")
check(gaps_ok, "never two requests to MusicBrainz within a second")
check(not sent_paths, "no path and no file name is ever sent")
check(busy_left == 0, "a busy MusicBrainz (503) was asked again")

local sent_basket = false

for _, q in ipairs(mb) do
  if unescape(q.address):find('recording:"basket case" AND video:false', 1, true) then sent_basket = true end
end

check(sent_basket, "the song with no tags was searched by its cleaned name")
check(finder.agent == "Kosmos/0.12.999 ( https://github.com/dcibils-neuratek/kosmos )",
      "the agent line MusicBrainz asks for - got " .. tostring(finder.agent))

-- Dookie: in its own folder, both redirects followed.
local cover = DOOKIE .. "/cover.jpg"

check(tree[cover] and tree[cover].bytes == JPEG, "Dookie's cover is cover.jpg in its own folder")

local d = album_named("Dookie", "Green Day")

check(d and d.cover and d.cover.path == cover, "and the Library shows it at once")

local followed = 0

for _, q in ipairs(requests) do
  if q.address:find("archive.org", 1, true) and not q.address:find("coverartarchive", 1, true) then
    followed = followed + 1
  end
end

local fronts = 0

for _, q in ipairs(requests) do
  if q.address:find("/front-500", 1, true) then fronts = fronts + 1 end
end

-- Dookie, and the tagged song on its own, whose first album is Dookie.
check(fronts == 2 and followed == 2 * fronts,
      "each picture through the archive's two redirects - " .. followed .. " for " .. fronts)
check(#checked >= 2, "each picture checked before it is kept")

local said = finder:said(d)

check(said and said.state == "found" and said.group == DOOKIE_RG and said.year == 1994,
      "found.json remembers Dookie's release group")
check(covers.source(said) == "MusicBrainz release \u{2018}Dookie\u{2019} (1994)",
      "and Info can say where it came from - got " .. tostring(covers.source(said)))

-- The tagged song on its own: the covers folder, by its key.
local loose = lib:song(M .. "/Loose/basket case live.mp3")
local key = library.cover_key(loose)
local kept = "/Home/Library/Covers/" .. key .. ".jpg"

check(tree[kept] ~= nil, "a song on its own goes to /Home/Library/Covers/<key>.jpg")
check(loose.found_cover == kept, "the Library gives the song its cover")

local lone = lib:album(loose.album_id)

check(lone and lone.cover and lone.cover.path == kept, "and its folder of one song shows it")

-- Second Light: nothing, remembered.
local sl = album_named("Second Light")

check(finder:said(sl) and finder:said(sl).state == "none", "Second Light: none, remembered")
check(sl.cover == nil, "and it keeps its square")

-- Two uncertain answers waiting: Gren Day's Dookie and basket-case.mp3.
check(#finder.asks == 2, "two answers wait for a person - " .. #finder.asks)

local ask_typo, ask_basket

for _, k in ipairs(finder.asks) do
  if k.job.kind == "album" then ask_typo = k else ask_basket = k end
end

check(ask_basket and ask_basket.why:find("no tags", 1, true), "the sheet says the file had no tags")
check(ask_basket and ask_basket.candidates[1].file and tree[ask_basket.candidates[1].file],
      "each candidate's small picture is fetched for the sheet")

--------------------------------------------------------------------------
-- Nothing asked twice.
--------------------------------------------------------------------------

local before = #requests

lib:refresh()
queued = finder:find_all(lib:albums())
check(queued == 2, "Find covers again asks only the two nobody has answered - got " .. queued)
finder:stop()
check(not finder:busy(), "Stop: nothing more begun")
check(#requests == before, "and nothing was sent")

--------------------------------------------------------------------------
-- The person answers (C3).
--------------------------------------------------------------------------

local cand_file = ask_basket.candidates[1].file

finder:none_of_these(ask_basket)
check(finder:said(lib:song(M .. "/basket-case.mp3")).state == "none", "None of these is remembered")
check(tree[cand_file] == nil, "and the candidates' pictures are let go")

finder:choose(ask_typo, 1)
run()

local typo = album_named("Dookie", "Gren Day")
local typo_said = finder:said(typo)

check(typo_said and typo_said.state == "found", "a candidate chosen is fetched and kept")
check(typo.cover and typo.cover.path == "/Home/Music/Typos/cover.jpg",
      "in its own folder, which is that album's alone - got " .. tostring(typo.cover and typo.cover.path))

lib:refresh()
check(finder:find_all(lib:albums()) == 0, "every album answered: Find covers asks nothing")

--------------------------------------------------------------------------
-- A redirect away from the archive, a picture that is not one, a folder
-- that cannot be written.
--------------------------------------------------------------------------

local job = { kind = "chosen", key = "a-0000000000000000", what = "a single",
              choice = { group = SINGLE_RG, title = "Basket Case" } }

finder.queue[1], finder.total = job, 1
before = #requests
run()
check(not tree["/Home/Library/Covers/a-0000000000000000.jpg"], "a redirect away from the archive is refused")

local refused = false

for _, line in ipairs(logged) do
  if line:find("away from the archive", 1, true) then refused = true end
end

check(refused, "and says why")

check(covers.kind("<html>not a picture</html>") == nil, "HTML is not a picture")
check(covers.kind(JPEG) == "jpg", "a JPEG is one")

-- Dookie asked again by a person, its folder now read-only: the covers
-- folder takes it.
read_only[DOOKIE] = true
tree[cover] = nil
lib:cover_removed(cover)
finder:find(album_named("Dookie", "Green Day"))
run()

local dk = album_named("Dookie", "Green Day")
local dk_key = library.cover_key(dk)

check(tree["/Home/Library/Covers/" .. dk_key .. ".jpg"], "a folder that is not written to: the covers folder")
check(dk.cover and dk.cover.path == "/Home/Library/Covers/" .. dk_key .. ".jpg",
      "and the Library reads it from there")

--------------------------------------------------------------------------
-- Removed (C4's half), and remembered across a restart.
--------------------------------------------------------------------------

finder:remove(dk)
check(tree["/Home/Library/Covers/" .. dk_key .. ".jpg"] == nil, "Remove cover deletes the file it wrote")
check(album_named("Dookie", "Green Day").cover == nil, "and the album is its square again")

finder = finder_now()
check(finder:said(dk).state == "removed", "found.json read again: removed is remembered")

lib:refresh()
check(finder:find_all(lib:albums()) == 0, "and Find covers leaves a removed cover alone")

local lib2 = library.open{ folders = { M }, tags_of = function(path) return facts[path] or {} end,
                           now = function() return 0 end }

lib2:refresh()
lib2:albums()

local loose2 = lib2:song(M .. "/Loose/basket case live.mp3")

check(loose2.found_cover == kept, "a new Library finds the covers folder by itself")

--------------------------------------------------------------------------
-- The way a request really goes: `http.get_many`, a yield at each wait,
-- and MusicBrainz's agent line in place only while the lookup runs.
--------------------------------------------------------------------------

sys = sys or { build = function() return { name = "Kosmos", version = "0.12.999" } end }

local http = use("/Kosmos/Libraries/http.lua")
local agents, yields_seen = {}, 0
local real_many = http.get_many

http.get_many = function(addresses, opts)
  agents[#agents + 1] = http.agent()
  opts.pause()                   -- the lookup's coroutine yields here
  yields_seen = yields_seen + 1
  return { { answer(addresses[1]), nil, {} } }
end

local plain_agent = http.agent()
local real = covers.open{ library = lib, ticks = function() return now end, hz = HZ,
                          version = "0.12.999", check = function() return true end,
                          log = function() end }

finder = real
real:find(album_named("Second Light"))
run()

check(agents[1] == "Kosmos/0.12.999 ( https://github.com/dcibils-neuratek/kosmos )",
      "the request goes with the agent line - got " .. tostring(agents[1]))
check(http.agent() == plain_agent, "and every other request in the process keeps Kosmos's own")
check(yields_seen >= 1, "a wait on the network is a yield, back to the window")

http.get_many = real_many

print(("covers: %d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
