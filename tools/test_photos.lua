-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Photo Viewer's model, on this machine (`user/lib/photos.lua`,
-- `docs/photos.md` V1 to V3).
--
--   build/host/lua tools/test_photos.lua [photos.lua] [library.lua]
--
-- Held:
--
--   - **the folder**: its pictures from a folder's entries, as
--     `files.entries` hands them, with folders and other files left out and
--     every kind the system decodes kept whatever the case of its
--     extension; in Tracker's order, by name as bytes; "12 of 48"; stepping
--     that stops at either end and a slideshow's that goes round; the
--     picture shown after one is deleted, in the middle and at the end; a
--     folder that changed, the same picture kept by name or its place kept
--     when it went; and *Sort by Date Taken*, the undated after the rest;
--   - **the facts in words**: a date as the drawings write it, the exposure
--     as a camera's back shows it, a place in degrees, the camera without
--     its maker twice, the folder's last two names, and Info's cards with
--     what a picture with no EXIF leaves out;
--   - **the zoom**: the fit never above 100%, the fixed steps from 25% to
--     800%, a picture held inside the view and one smaller kept in its
--     middle, a zoom about the pointer leaving the pixel under it there,
--     and what is drawn at 100% landing pixel for pixel - with a pan of ten
--     pixels moving it ten;
--   - **the Library kit's `photo:` facts** (decision 9): read once and
--     written as attributes, then kept while the stamp holds, and read
--     again when it moves.
--
-- **The controls**, each of which must fail the check it stands beside: a
-- folder whose names put it in reverse is not in order; a pan of ten
-- pixels must change what is drawn; a stamp that moved must be read again.

local photos_path = arg and arg[1] or "user/lib/photos.lua"
local library_path = arg and arg[2] or "user/lib/library.lua"

local photos = assert(loadfile(photos_path))()

use = use or function(path)
  if path == "/Kosmos/Libraries/photos.lua" then return photos end
  return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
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

local function names(f)
  local out = {}

  for _, e in ipairs(f.list) do out[#out + 1] = e.name end

  return table.concat(out, ",")
end

-- In the folder's order: every name before the next, as bytes.
local function in_order(list)
  for i = 2, #list do
    if not (list[i - 1].name < list[i].name) then return false end
  end

  return true
end

local function file(name) return { name = name, kind = "file", size = 10, attrs = {} } end

--------------------------------------------------------------------------
-- The folder.
--------------------------------------------------------------------------

do
  -- As `files.entries` hands them: folders first, then by name - and here
  -- shuffled, since the kit must not depend on being handed them in order.
  local entries = {
    file("e.png"), { name = "Sub", kind = "directory", attrs = {} }, file("b.JPG"),
    file("notes.txt"), file("a.png"), file("d.webp"), file("c.gif"), file("x.jpeg"),
    file(".hidden"), file("cover.PNG"), { name = "link.png", kind = "launcher", attrs = {} },
  }

  local f = photos.folder("/Home/Photos", entries, "c.gif")

  check(names(f) == "a.png,b.JPG,c.gif,cover.PNG,d.webp,e.png,x.jpeg",
        "the pictures of the folder, by name: " .. names(f))
  check(in_order(f.list), "the folder is not in its order")
  check(f:current().path == "/Home/Photos/c.gif", "opened on c.gif: " .. tostring(f:current().path))
  check(f:where() == "3 of 7", "where: " .. f:where())

  -- The control: names that put the folder in reverse are not in order.
  local reversed = { { name = "e.png" }, { name = "d.png" }, { name = "c.png" } }
  check(not in_order(reversed), "control: a reversed folder passed the order check")

  -- Stepping, which stops at either end.
  check(f:step(1) and f:current().name == "cover.PNG", "Right from c.gif")
  f:go(7)
  check(not f:step(1) and f:current().name == "x.jpeg", "Right at the end must stay at the end")
  f:go(1)
  check(not f:step(-1) and f:current().name == "a.png", "Left at the start must stay at the start")

  -- A slideshow goes round.
  f:go(7)
  check(f:step_round(1) and f:current().name == "a.png", "a slideshow past the last: the first")
  check(f:step_round(-1) and f:current().name == "x.jpeg", "a slideshow before the first: the last")

  local next_, prev = f:neighbours()
  check(next_ == nil and prev and prev.name == "e.png", "the neighbours of the last")

  -- Deleted: the next shows; at the end, the one before.
  f:find("c.gif")
  local now = f:removed()
  check(now and now.name == "cover.PNG" and f:where() == "3 of 6", "after deleting c.gif: "
        .. tostring(now and now.name) .. ", " .. f:where())
  f:go(f:count())
  now = f:removed()
  check(now and now.name == "e.png" and f:where() == "5 of 5", "after deleting the last: "
        .. tostring(now and now.name) .. ", " .. f:where())

  -- The folder changed: the same picture kept by name.
  f:find("b.JPG")
  f:refresh({ file("new.png"), file("a.png"), file("b.JPG"), file("e.png") })
  check(f:current().name == "b.JPG" and f:where() == "2 of 4", "a picture added: still b.JPG, "
        .. f:where())

  -- ... and when it went, the one now at its place.
  f:refresh({ file("a.png"), file("e.png"), file("new.png") })
  check(f:current().name == "e.png" and f:where() == "2 of 3", "b.JPG gone: " .. f:current().name)

  -- Emptied.
  f:refresh({ file("notes.txt") })
  check(f:current() == nil and f:where() == "" and not f:step(1), "an emptied folder")
  check(f:removed() == nil, "nothing to remove in an empty folder")

  -- An empty folder named a picture it does not hold.
  local g = photos.folder("/Home", {}, "gone.png")
  check(g:count() == 0 and g:current() == nil, "an empty folder")

  -- Sort by Date Taken: dated first in date order, the undated after by name.
  local h = photos.folder("/P/", { file("a.jpg"), file("b.jpg"), file("c.jpg"), file("d.png") },
                          "c.jpg")
  local taken = { ["a.jpg"] = "2026:11:14 18:42:07", ["c.jpg"] = "2025:01:02 03:04:05" }

  h:sort("taken", function(e) return taken[e.name] end)
  check(names(h) == "c.jpg,a.jpg,b.jpg,d.png", "by date taken: " .. names(h))
  check(h:current().name == "c.jpg" and h:where() == "1 of 4", "the same picture after sorting")
  check(h.list[1].path == "/P/c.jpg", "a folder's trailing slash: " .. h.list[1].path)
  h:sort("name")
  check(names(h) == "a.jpg,b.jpg,c.jpg,d.png" and h:current().name == "c.jpg", "by name again")
end

--------------------------------------------------------------------------
-- The facts, in words.
--------------------------------------------------------------------------

do
  check(photos.taken_words("2026:11:14 18:42:07") == "14 November 2026, 18:42",
        "the date taken: " .. tostring(photos.taken_words("2026:11:14 18:42:07")))
  check(photos.taken_words("0000:00:00 00:00:00") == nil, "a camera with no clock set")
  check(photos.taken_words(nil) == nil and photos.taken_words("yesterday") == nil, "no date")

  local e = photos.exposure_words{ fnumber = 5.6, exposure = 0.004, exposure_num = 1,
                                   exposure_den = 250, iso = 200, focal = 23 }
  check(e.aperture == "f/5.6" and e.shutter == "1/250" and e.iso == "200" and e.focal == "23 mm",
        ("the exposure: %s %s %s %s"):format(e.aperture, e.shutter, e.iso, e.focal))
  e = photos.exposure_words{ exposure = 0.01, exposure_num = 10, exposure_den = 1000, fnumber = 8 }
  check(e.shutter == "1/100" and e.aperture == "f/8", "10/1000 s: " .. tostring(e.shutter))
  e = photos.exposure_words{ exposure = 2.5 }
  check(e.shutter == "2.5 s" and e.aperture == nil, "a long exposure: " .. tostring(e.shutter))

  check(photos.place_words(48.42110, -4.49250) == "48.4211° N, 4.4925° W",
        "a place: " .. tostring(photos.place_words(48.42110, -4.49250)))
  check(photos.place_words(-33.8688, 151.2093) == "33.8688° S, 151.2093° E", "the south and east")
  check(photos.place_words(nil, 3) == nil, "no place")

  check(photos.camera_words("Fujifilm", "X-T5") == "Fujifilm X-T5", "a camera")
  check(photos.camera_words("Canon", "Canon EOS R5") == "Canon EOS R5", "the maker once")
  check(photos.camera_words(nil, nil) == nil, "no camera")
  check(photos.folder_words("/Home/Photos/Port Alder") == "Photos › Port Alder", "the folder")

  local cards = photos.cards(
    { make = "Fujifilm", model = "X-T5", lens = "XF23mmF1.4", fnumber = 5.6, exposure = 0.004,
      exposure_num = 1, exposure_den = 250, iso = 200, focal = 23, taken = "2026:11:14 18:42:07",
      colour = "sRGB", lat = 48.4211, lon = -4.4925, altitude = 12.5 },
    { kind = "Photograph", size = "8.4 MB", w = 6000, h = 4000,
      folder = "/Home/Photos/Port Alder", modified = "Today, 09:10" })
  local headings = {}

  for _, c in ipairs(cards) do headings[#headings + 1] = c.heading end

  check(table.concat(headings, ",") == "File,Camera,Taken,Place", "the cards: "
        .. table.concat(headings, ","))
  check(cards[1].rows[3][2] == "6000 × 4000" and cards[1].rows[4][2] == "24",
        "dimensions and megapixels: " .. tostring(cards[1].rows[3][2]) .. ", "
        .. tostring(cards[1].rows[4][2]))
  check(cards[2].exposure and cards[2].exposure[1][1] == "f/5.6", "the exposure in the card")
  check(cards[4].place[1] == 48.4211 and cards[4].rows[2][2] == "13 m", "the place card")

  -- A screenshot: no EXIF at all. The File card, and nothing else.
  cards = photos.cards({}, { kind = "Picture", size = "1.2 MB", w = 1920, h = 1080 })
  check(#cards == 1 and cards[1].heading == "File" and cards[1].rows[4][2] == "2.1",
        "a picture with no EXIF: " .. #cards .. " cards")

  check(photos.is_picture("A.JPEG") and photos.is_picture("x.webp") and not photos.is_picture("x.txt")
        and not photos.is_picture("png") and not photos.is_picture(nil), "which names are pictures")
end

--------------------------------------------------------------------------
-- The zoom.
--------------------------------------------------------------------------

do
  check(photos.fit_scale(6000, 4000, 1200, 800) == 0.2, "a big picture fitted")
  check(photos.fit_scale(320, 240, 1200, 800) == 1, "a small one is not enlarged")
  check(photos.zoom_step(0.2, 1) == 0.25 and photos.zoom_step(1, 1) == 1.5
        and photos.zoom_step(1, -1) == 0.67 and photos.zoom_step(8, 1) == 8
        and photos.zoom_step(0.25, -1) == 0.25, "the zoom steps")

  -- A small picture sits in the middle whatever it is asked.
  local cx, cy = photos.clamp(0, 0, 1, 320, 240, 1000, 600)
  check(cx == 160 and cy == 120, "a small picture in the middle")

  -- A big one never shows past its edge.
  cx, cy = photos.clamp(0, 99999, 1, 2000, 1500, 1000, 600)
  check(cx == 500 and cy == 1200, "a big picture held inside: " .. cx .. "," .. cy)

  -- About the pointer: the pixel under it stays under it.
  local px, py = 700, 150
  local from, to = 1, 2
  local ncx, ncy = photos.zoom_about(1000, 750, from, to, px, py, 1000, 600)
  local before_x = 1000 + (px - 500) / from
  local after_x = ncx + (px - 500) / to
  check(math.abs(before_x - after_x) < 1e-9 and math.abs((750 + (py - 300)) - (ncy + (py - 300) / 2)) < 1e-9,
        "the pixel under the pointer moved with the zoom")

  -- At 100%, pixel for pixel; a pan of ten moves the source ten.
  local v = photos.visible(1000, 750, 1, 2000, 1500, 1000, 600)
  check(v.sx == 500 and v.sy == 450 and v.sw == 1000 and v.sh == 600 and v.dw == v.sw
        and v.dx == 0, "actual size drawn pixel for pixel")
  local w = photos.visible(1010, 750, 1, 2000, 1500, 1000, 600)
  check(w.sx == v.sx + 10, "a pan of ten pixels")

  -- The control: a pan must change what is drawn.
  check(w.sx ~= v.sx, "control: a pan of ten pixels left the picture where it was")

  -- Fitted, the whole picture, centred.
  local s = photos.fit_scale(6000, 4000, 1200, 800)
  v = photos.visible(3000, 2000, s, 6000, 4000, 1200, 800)
  check(v.sx == 0 and v.sy == 0 and v.sw == 6000 and v.sh == 4000 and v.dx == 0 and v.dw == 1200
        and v.dh == 800, "fitted: the whole picture")
  v = photos.visible(160, 120, 1, 320, 240, 1000, 600)
  check(v.dx == 340 and v.dy == 180, "a small picture in the middle, drawn there")

  -- Zoomed in, nothing drawn far outside the view.
  v = photos.visible(1001.3, 750.7, 8, 2000, 1500, 1000, 600)
  check(v.dx <= 0 and v.dx > -8 and v.dx + v.dw >= 1000 and v.dx + v.dw < 1008, "at 800%")
end

--------------------------------------------------------------------------
-- The Library kit's photo: facts.
--------------------------------------------------------------------------

do
  local store = {}

  fs = {
    getattr = function(path) return store[path] end,
    setattr = function(path, changes)
      local a = store[path]

      if not a then return nil, "no such file" end

      for k, v in pairs(changes) do
        if v == "" then a[k] = nil else a[k] = v end
      end

      return true
    end,
  }

  local library = assert(loadfile(library_path))()
  local reads = 0
  local function read(path)
    reads = reads + 1
    return { make = "Canon", model = "Canon EOS R5", taken = "2026:11:14 18:42:07",
             width = 8192, height = 5464, path = path }
  end

  store["/P/a.jpg"] = { kind = "file", size = 100, mtime = 7 }

  local f, how = library.photo_facts("/P/a.jpg", nil, read)
  check(how == "read" and reads == 1 and f.camera == "Canon EOS R5" and f.w == 8192,
        "first read: " .. tostring(how))
  check(store["/P/a.jpg"]["photo:taken"] == "2026:11:14 18:42:07"
        and store["/P/a.jpg"]["photo:read_mtime"] == 7, "the facts written as attributes")

  f, how = library.photo_facts("/P/a.jpg", store["/P/a.jpg"], read)
  check(how == "kept" and reads == 1 and f.taken == "2026:11:14 18:42:07" and f.h == 5464,
        "kept while the stamp holds: " .. tostring(how) .. ", " .. reads .. " reads")

  -- The control: a stamp that moved is read again.
  store["/P/a.jpg"].mtime = 8
  f, how = library.photo_facts("/P/a.jpg", nil, read)
  check(how == "read" and reads == 2, "control: a moved stamp was not read again")

  -- No EXIF: nothing invented, and the absence kept too.
  store["/P/b.png"] = { kind = "file", size = 5, mtime = 1 }
  f, how = library.photo_facts("/P/b.png", nil, function() return {} end)
  check(how == "read" and f.taken == nil and f.camera == nil
        and store["/P/b.png"]["photo:read_mtime"] == 1, "a picture with no EXIF")
  check(select(2, library.photo_facts("/P/b.png", nil, read)) == "kept", "its absence kept")

  -- A reader that fails is a picture with no facts.
  store["/P/c.jpg"] = { kind = "file", size = 5, mtime = 1 }
  f = library.photo_facts("/P/c.jpg", nil, function() error("broken") end)
  check(f.taken == nil, "a reader that raised")
end

-- Turning: worked out here on a 3 by 2 picture's corners, from what each
-- orientation means, and held to the kit's table.
do
  -- Where the stored corner (x, y) of a w by h picture is seen, for each tag.
  local SEEN = {
    function(x, y, w, h) return x, y, w, h end,
    function(x, y, w, h) return w - 1 - x, y, w, h end,
    function(x, y, w, h) return w - 1 - x, h - 1 - y, w, h end,
    function(x, y, w, h) return x, h - 1 - y, w, h end,
    function(x, y, w, h) return y, x, h, w end,
    function(x, y, w, h) return h - 1 - y, x, h, w end,
    function(x, y, w, h) return h - 1 - y, w - 1 - x, h, w end,
    function(x, y, w, h) return y, w - 1 - x, h, w end,
  }
  local THEN = { right = 6, left = 8, across = 2, over = 4 }
  local wrong = 0

  for how, by in pairs(THEN) do
    for o = 1, 8 do
      local to = photos.turned(o, how)

      for x = 0, 2 do
        for y = 0, 1 do
          local ax, ay = SEEN[by](SEEN[o](x, y, 3, 2))
          local bx, by_ = SEEN[to](x, y, 3, 2)

          if ax ~= bx or ay ~= by_ then wrong = wrong + 1 end
        end
      end
    end
  end

  check(wrong == 0, ("turning: %d corners in the wrong place"):format(wrong))
  check(photos.turned(nil, "right") == 6 and photos.turned(0, "left") == 8,
        "a picture that says nothing is upright")
  check(photos.turned(1, "sideways") == nil, "a word that is no turn")
end

check(photos.edited_name("Harbour at dusk.jpg") == "Harbour at dusk (edited).jpg", "an edited copy's name")
check(photos.edited_name("Harbour (edited).JPG") == "Harbour (edited).JPG", "a copy of a copy")
check(photos.edited_name("Harbour (edited) 2.png") == "Harbour (edited).png", "a copy of the second copy")
check(photos.edited_name("cat.gif") == "cat (edited).png", "a GIF's copy is a PNG")

do
  local r = { original = "Harbour.jpg", look = "exposure=0.35 look=Warm strength=0.80", was = { bytes = 1234567, orientation = 6, w = 6000, h = 4000 },
              bytes = 99, frame = { orientation = 3, angle = -2.4, x = -13.25, y = 7.5, w = 4000, h = 3000 } }
  local attrs = photos.recipe_attrs(r)

  attrs.size = 99

  local back = photos.recipe(attrs)
  local same = back ~= nil and back.original == r.original and back.bytes == 99 and back.look == r.look

  for _, part in ipairs{ "was", "frame" } do
    for k, v in pairs(r[part]) do same = same and back[part][k] == v end
  end

  check(same, "a recipe read back from its attributes")

  attrs.size = 100
  check(photos.recipe(attrs) == nil, "a copy changed elsewhere has no recipe")
  check(photos.recipe(nil) == nil and photos.recipe{ size = 3 } == nil, "a picture with no recipe")
  attrs.size, attrs["photo:crop"] = 99, "1 2 3"
  check(photos.recipe(attrs) == nil, "a recipe with a broken crop")

  local bytes = 0
  local far = { "look=Faded" }

  for _, name in ipairs{ "exposure", "contrast", "highlights", "shadows", "whites", "blacks", "temperature", "tint",
                         "vibrance", "saturation", "sharpness", "noise", "vignette", "strength" } do
    far[#far + 1] = name .. "=-1.00"
  end

  local long = photos.recipe_attrs{ look = table.concat(far, " "), original = "/" .. ("x"):rep(254), bytes = 9999999999, frame = {
    orientation = 8, angle = -45, x = -32768.55, y = -32768.55, w = 32768, h = 32768 },
    was = { bytes = 9999999999, orientation = 8, w = 32768, h = 32768 } }

  for k, v in pairs(long) do bytes = bytes + #k + #tostring(v) + 8 end
  check(bytes < 1024, "the longest recipe is " .. bytes .. " bytes, for one setattr")
end

if failed > 0 then
  print(("FAIL: %d of %d checks on Photo Viewer's model"):format(failed, passed + failed))
  os.exit(1)
end

print(("PASS: %d checks on Photo Viewer's model: the folder, its order and its steps, "
       .. "the facts in words, the zoom, and the Library kit's photo: facts"):format(passed))
