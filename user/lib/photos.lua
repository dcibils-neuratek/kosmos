-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A folder of pictures to step through, and a photograph's facts in words.
--
--   local photos = use("/Kosmos/Libraries/photos.lua")
--   local f = photos.folder("/Home/Photos", files.entries("/Home/Photos"),
--                           "harbour.jpg")
--   f:current()        -- { name, path, attrs }, or nil in an empty folder
--   f:where()          -- "12 of 48"
--   f:step(1)          -- the next one; false at the end, where it stays
--   f:step_round(1)    -- the next one, the first after the last (a slideshow)
--   f:go(5)  f:find("cliffs.jpg")
--   f:removed()        -- the current one went: the next shown, or the one
--                      -- before when it was the last
--   f:refresh(entries) -- the folder changed: the same picture kept by name
--   f:sort("taken", taken_of)   -- by the date taken, or "name"
--
--   photos.is_picture("x.JPG")             -- by its extension
--   photos.cards(facts, file)              -- Info's cards, in words
--   photos.taken_words("2026:11:14 18:42:07")   -- "14 November 2026, 18:42"
--   photos.exposure_words(facts)           -- { "f/5.6", "1/250", "200", "23 mm" }
--   photos.place_words(48.42, -4.49)       -- "48.4211° N, 4.4925° W"
--   photos.turned(6, "right")              -- 3: which way up after a turn
--
-- **Pure**: no `fs`, no `gfx`, no window - what it is handed is a folder's
-- entries as `files.entries` gives them and a picture's facts as `gfx.exif`
-- and `pictures.facts` give them - so `tools/test_photos.lua` holds all of
-- it on the Mac. Photo Viewer is its first user (`docs/photos.md`); a
-- folder of pictures to step through and a photograph's facts said in words
-- are what Tracker's Info, Quick Look and the Library kit want too, which is
-- why they are a kit and not the viewer's own (`CLAUDE.md`, *kits supply*).
--
-- **The order is the folder's, by name, as Tracker shows it** (decision 9):
-- the names compared as bytes, which is `files.entries`' order and
-- Tracker's. *Sort by Date Taken* orders by the `photo:taken` fact, the
-- pictures with none after the rest, by name.

local photos = {}

-- What the system decodes (`pictures.lua`): PNG, JPEG, GIF's first frame,
-- WebP. AVIF, HEIF, TIFF and BMP join when the Picture Kit reads them.
photos.KINDS = { png = true, jpg = true, jpeg = true, gif = true, webp = true }

function photos.endings()
  local out = {}

  for ext in pairs(photos.KINDS) do out[#out + 1] = ext end
  return out
end

function photos.is_picture(name)
  local ext = tostring(name or ""):match("^.+%.(%w+)$")

  return ext ~= nil and photos.KINDS[ext:lower()] == true
end

-- An EXIF orientation after a quarter turn to the right, and after a flip
-- from side to side; every other turn is made of these two.
local RIGHT = { 6, 7, 8, 5, 2, 3, 4, 1 }
local ACROSS = { 2, 1, 4, 3, 6, 5, 8, 7 }

-- The orientation 1 to 8 a picture has once turned "left" or "right", or
-- flipped "across" or "over"; nil for any other word.
function photos.turned(orientation, how)
  local o = math.tointeger(orientation) or 1

  if o < 1 or o > 8 then o = 1 end
  if how == "right" then return RIGHT[o] end
  if how == "left" then return RIGHT[RIGHT[RIGHT[o]]] end
  if how == "across" then return ACROSS[o] end
  if how == "over" then return RIGHT[RIGHT[ACROSS[o]]] end

  return nil
end

-- What an edited copy of the picture `name` is called: "Harbour (edited).jpg".
-- A copy of a copy is called the same, and a kind that is not written is a PNG.
function photos.edited_name(name)
  local stem, ext = name:match("^(.+)%.([^.]+)$")

  stem, ext = stem or name, ext or "png"
  stem = stem:match("^(.+) %(edited%) %d+$") or stem:match("^(.+) %(edited%)$") or stem

  local kind = ext:lower()

  if kind ~= "jpg" and kind ~= "jpeg" and kind ~= "png" and kind ~= "webp" then ext = "png" end
  return ("%s (edited).%s"):format(stem, ext)
end

--
-- **What was done to an edited copy**, kept as attributes on it: the
-- original's name, or its path when it is in another folder; how the
-- original was then - its bytes, its orientation and its upright size - and
-- the copy's own bytes, so that an edit made elsewhere to either is noticed.
--
-- `r` is { original, was = { bytes, orientation, w, h }, bytes, frame },
-- the frame as `cropframe.lua`'s `cut` says it, and `look`, how it is
-- developed, as `develop.lua`'s `line` does.
--
function photos.recipe_attrs(r)
  local f = r.frame

  return {
    ["photo:original"] = r.original,
    ["photo:was"] = ("%d %d %d %d"):format(r.was.bytes, r.was.orientation, r.was.w, r.was.h),
    ["photo:bytes"] = r.bytes, ["photo:orientation"] = f.orientation,
    ["photo:angle"] = ("%.1f"):format(f.angle),
    ["photo:crop"] = ("%.2f %.2f %d %d"):format(f.x, f.y, f.w, f.h),
    ["photo:develop"] = r.look or "",
  }
end

-- The recipe in a file's attributes, or nil: none, or a file changed since.
function photos.recipe(attrs)
  local original = attrs and attrs["photo:original"]
  local bytes, orientation, w, h = tostring(attrs and attrs["photo:was"]):match("^(%d+) (%d) (%d+) (%d+)$")
  local x, y, cw, ch = tostring(attrs and attrs["photo:crop"]):match("^(%-?[%d.]+) (%-?[%d.]+) (%d+) (%d+)$")

  if type(original) ~= "string" or original == "" or not bytes or not x then return nil end
  if tonumber(attrs["photo:bytes"]) ~= attrs.size then return nil end

  return {
    original = original, bytes = attrs.size, look = tostring(attrs["photo:develop"] or ""),
    was = { bytes = tonumber(bytes), orientation = tonumber(orientation), w = tonumber(w), h = tonumber(h) },
    frame = { orientation = math.tointeger(tonumber(attrs["photo:orientation"])),
              angle = tonumber(attrs["photo:angle"]), x = tonumber(x), y = tonumber(y),
              w = tonumber(cw), h = tonumber(ch) },
  }
end

local function join(dir, name)
  if dir:sub(-1) == "/" then return dir .. name end
  return dir .. "/" .. name
end

--------------------------------------------------------------------------
-- The folder.
--------------------------------------------------------------------------

local Folder = {}
Folder.__index = Folder

local function by_name(a, b) return a.name < b.name end

-- The files among `entries` that `wanted(name)` takes, in the folder's order.
local function files_of(dir, entries, wanted)
  local out = {}

  for _, e in ipairs(entries or {}) do
    if (e.kind == nil or e.kind == "file") and wanted(e.name) then
      out[#out + 1] = { name = e.name, path = join(dir, e.name), attrs = e.attrs or {} }
    end
  end

  table.sort(out, by_name)
  return out
end

-- `wanted(name)` says which files are stepped through: pictures unless given.
function photos.folder(dir, entries, name, wanted)
  wanted = wanted or photos.is_picture

  local f = setmetatable({ dir = dir, order = "name", list = files_of(dir, entries, wanted),
                           wanted = wanted, index = 0 }, Folder)

  f.index = (#f.list > 0) and 1 or 0
  if name then f:find(name) end

  return f
end

function Folder:count() return #self.list end

function Folder:current() return self.list[self.index] end

-- "12 of 48", or "" in an empty folder.
function Folder:where()
  if #self.list == 0 then return "" end
  return ("%d of %d"):format(self.index, #self.list)
end

function Folder:find(name)
  for i, e in ipairs(self.list) do
    if e.name == name then
      self.index = i
      return true
    end
  end

  return false
end

function Folder:go(i)
  if i < 1 or i > #self.list then return false end

  local moved = i ~= self.index

  self.index = i
  return moved
end

-- One way or the other, stopping at either end: false when it could not.
function Folder:step(by)
  return self:go(self.index + by)
end

-- Round the folder, as a slideshow goes: false only with one picture or none.
function Folder:step_round(by)
  local n = #self.list

  if n < 2 then return false end

  self.index = (self.index - 1 + by) % n + 1
  return true
end

-- The pictures either side of the current one, to make ahead.
function Folder:neighbours()
  return self.list[self.index + 1], self.list[self.index - 1]
end

--
-- **The current picture went** - to the Trash, or renamed away. The one
-- after it shows, or the one before when it was the last; nothing in an
-- emptied folder.
--
function Folder:removed()
  if self.index < 1 then return nil end

  table.remove(self.list, self.index)

  if self.index > #self.list then self.index = #self.list end

  return self:current()
end

--
-- **The folder changed** (`win:watch_folder`): its pictures read again, the
-- current one kept by name; when it is gone, the one now at its place.
--
function Folder:refresh(entries, taken_of)
  local was = self:current()
  local at = self.index

  self.list = files_of(self.dir, entries, self.wanted)

  if self.order == "taken" and self.taken_of then self:sort("taken", self.taken_of) end

  if was and self:find(was.name) then return end

  self.index = math.min(math.max(at, 1), #self.list)
  if #self.list == 0 then self.index = 0 end

  return taken_of
end

--
-- **By name, or by the date taken** (decision 9). `taken_of(entry)` is the
-- date as EXIF writes it, "YYYY:MM:DD HH:MM:SS", which sorts as text; a
-- picture with none comes after every dated one, those by name.
--
function Folder:sort(order, taken_of)
  local was = self:current()

  self.order = order

  if order == "taken" and taken_of then
    self.taken_of = taken_of

    local key = {}

    for _, e in ipairs(self.list) do key[e] = taken_of(e) or false end

    table.sort(self.list, function(a, b)
      local x, y = key[a], key[b]

      if x and y and x ~= y then return x < y end
      if x and not y then return true end
      if y and not x then return false end

      return a.name < b.name
    end)
  else
    self.order = "name"
    table.sort(self.list, by_name)
  end

  if was then self:find(was.name) end
end

--------------------------------------------------------------------------
-- The facts, in words.
--------------------------------------------------------------------------

local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
                 "August", "September", "October", "November", "December" }

-- "2026:11:14 18:42:07" as the drawings write a date: "14 November 2026, 18:42".
function photos.taken_words(taken)
  local y, m, d, hh, mm = tostring(taken or ""):match("^(%d%d%d%d)[:%-](%d%d)[:%-](%d%d)[ T](%d%d):(%d%d)")

  if not y then return nil end

  m = tonumber(m)

  if m < 1 or m > 12 then return nil end

  return ("%d %s %d, %s:%s"):format(tonumber(d), MONTHS[m], tonumber(y), hh, mm)
end

-- A number with no ".0": 5.6 stays, 23.0 is 23.
local function plain(n)
  if n == math.floor(n) then return ("%d"):format(math.floor(n)) end
  return ("%.1f"):format(n)
end

--
-- **The exposure, as a camera's back shows it**: aperture, shutter, ISO and
-- focal length, each with its own words, or nil where the picture did not
-- say. A shutter under a second is a fraction ("1/250"), from the rational
-- as written when it was written as one; longer ones are seconds ("2 s").
--
function photos.exposure_words(f)
  f = f or {}

  local out = {}

  out.aperture = f.fnumber and ("f/" .. plain(f.fnumber)) or nil

  if f.exposure and f.exposure > 0 then
    if f.exposure < 1 then
      local den = (f.exposure_num == 1 and f.exposure_den) or math.floor(1 / f.exposure + 0.5)

      out.shutter = ("1/%d"):format(den)
    else
      out.shutter = plain(f.exposure) .. " s"
    end
  end

  out.iso = f.iso and tostring(f.iso) or nil
  out.focal = f.focal and (plain(f.focal) .. " mm") or nil

  return out
end

-- Signed degrees as "48.4211° N, 4.4925° W".
function photos.place_words(lat, lon)
  if type(lat) ~= "number" or type(lon) ~= "number" then return nil end

  return ("%.4f° %s, %.4f° %s"):format(math.abs(lat), lat < 0 and "S" or "N",
                                       math.abs(lon), lon < 0 and "W" or "E")
end

-- "Fujifilm X-T5", without the maker twice when the model already says it
-- ("Canon" "Canon EOS R5" is "Canon EOS R5").
function photos.camera_words(make, model)
  make, model = make or "", model or ""

  if model ~= "" and make ~= "" and model:lower():find(make:lower(), 1, true) == 1 then
    return model
  end

  local both = (make .. " " .. model):gsub("^%s+", ""):gsub("%s+$", "")

  return both ~= "" and both or nil
end

-- "Photos › Port Alder": the folder's last two names, as the drawing does.
function photos.folder_words(dir)
  local names = {}

  for n in tostring(dir or ""):gmatch("[^/]+") do names[#names + 1] = n end

  if #names == 0 then return "/" end
  if #names == 1 then return names[1] end

  return names[#names - 1] .. " › " .. names[#names]
end

--
-- **Info's cards** (`docs/photos.html`, section 5): a list of cards, each
-- `{ heading, rows = { { name, value } }, exposure = { ... }, place = {
-- lat, lon } }`, from the picture's facts (`gfx.exif`, through
-- `pictures.facts`) and its file:
--
--   file = { kind = "Photograph", size = "8.4 MB", w = 6000, h = 4000,
--            folder = "/Home/Photos/Port Alder", modified = "Today, 09:10" }
--
-- A card with nothing to say is left out, and so is a row; the File card is
-- always there, since a picture that opened has a size.
--
function photos.cards(facts, file)
  facts, file = facts or {}, file or {}

  local out = {}
  local rows = {}

  local function row(list, name, value)
    if value ~= nil and value ~= "" then list[#list + 1] = { name, tostring(value) } end
  end

  row(rows, "Kind", file.kind)
  row(rows, "Size", file.size)

  if file.w and file.h and file.w > 0 then
    row(rows, "Dimensions", ("%d × %d"):format(file.w, file.h))

    local mp = file.w * file.h / 1e6

    row(rows, "Megapixels", mp >= 10 and ("%d"):format(math.floor(mp + 0.5)) or ("%.1f"):format(mp))
  end

  row(rows, "Colour", facts.colour)
  row(rows, "Folder", file.folder and photos.folder_words(file.folder))
  out[#out + 1] = { heading = "File", rows = rows }

  local camera = {}

  row(camera, "Camera", photos.camera_words(facts.make, facts.model))
  row(camera, "Lens", facts.lens)

  local e = photos.exposure_words(facts)
  local exposure = nil

  if e.aperture or e.shutter or e.iso or e.focal then
    exposure = {
      { e.aperture or "-", "aperture" }, { e.shutter or "-", "shutter" },
      { e.iso or "-", "ISO" }, { e.focal or "-", "focal" },
    }
  end

  if #camera > 0 or exposure then
    out[#out + 1] = { heading = "Camera", rows = camera, exposure = exposure }
  end

  local taken = {}

  row(taken, "When", photos.taken_words(facts.taken))
  row(taken, "Modified", file.modified)

  if #taken > 0 then out[#out + 1] = { heading = "Taken", rows = taken } end

  local where = photos.place_words(facts.lat, facts.lon)

  if where then
    local place = {}

    row(place, "Coordinates", where)

    if type(facts.altitude) == "number" then
      row(place, "Altitude", ("%d m"):format(math.floor(facts.altitude + 0.5)))
    end

    out[#out + 1] = { heading = "Place", rows = place, place = { facts.lat, facts.lon } }
  end

  return out
end

--------------------------------------------------------------------------
-- The zoom (`roadmap.md`, *Photo Viewer zooms*, agreed 7 October).
--------------------------------------------------------------------------

-- The fixed steps, 25% to 800%.
photos.ZOOMS = { 0.25, 0.33, 0.5, 0.67, 1, 1.5, 2, 3, 4, 6, 8 }

-- The scale that shows the whole picture in `vw` by `vh`, never above
-- 100%: a small picture enlarged only shows its pixels.
function photos.fit_scale(iw, ih, vw, vh)
  if iw <= 0 or ih <= 0 or vw <= 0 or vh <= 0 then return 1 end
  return math.min(1, vw / iw, vh / ih)
end

-- The next step in from `scale`, or out: the first step past it that way.
function photos.zoom_step(scale, way)
  if way > 0 then
    for _, z in ipairs(photos.ZOOMS) do
      if z > scale + 1e-6 then return z end
    end

    return photos.ZOOMS[#photos.ZOOMS]
  end

  for i = #photos.ZOOMS, 1, -1 do
    local z = photos.ZOOMS[i]

    if z < scale - 1e-6 then return z end
  end

  return photos.ZOOMS[1]
end

--
-- **Where the picture sits**: its centre `cx, cy` in its own pixels, held so
-- that a picture larger than the view never shows past its edge and one
-- smaller sits in the middle. Returns the clamped centre.
--
function photos.clamp(cx, cy, scale, iw, ih, vw, vh)
  local half_w, half_h = vw / 2 / scale, vh / 2 / scale

  if iw * scale <= vw then cx = iw / 2 else cx = math.max(half_w, math.min(iw - half_w, cx)) end
  if ih * scale <= vh then cy = ih / 2 else cy = math.max(half_h, math.min(ih - half_h, cy)) end

  return cx, cy
end

--
-- **Zoomed about a point**: the picture's pixel under (px, py) in the view
-- stays under it when the scale changes from `from` to `to` - Ctrl and the
-- wheel, and the double-click. Returns the new centre.
--
function photos.zoom_about(cx, cy, from, to, px, py, vw, vh)
  local ix = cx + (px - vw / 2) / from
  local iy = cy + (py - vh / 2) / from

  return ix - (px - vw / 2) / to, iy - (py - vh / 2) / to
end

--
-- **What to draw**: the part of the picture the view shows, and where -
-- `sx, sy, sw, sh` in the picture's pixels, `dx, dy, dw, dh` in the view's.
-- Nil when none of it is in view. At a scale of one the two sizes are
-- equal and whole, so the picture lands pixel for pixel.
--
function photos.visible(cx, cy, scale, iw, ih, vw, vh)
  local left = math.floor(vw / 2 - cx * scale + 0.5)
  local top = math.floor(vh / 2 - cy * scale + 0.5)
  local dw, dh = math.floor(iw * scale + 0.5), math.floor(ih * scale + 0.5)
  local x0, y0 = math.max(0, left), math.max(0, top)
  local x1, y1 = math.min(vw, left + dw), math.min(vh, top + dh)

  if x1 <= x0 or y1 <= y0 then return nil end

  if scale == 1 then
    return { sx = x0 - left, sy = y0 - top, sw = x1 - x0, sh = y1 - y0,
             dx = x0, dy = y0, dw = x1 - x0, dh = y1 - y0 }
  end

  local sx = math.floor((x0 - left) / scale)
  local sy = math.floor((y0 - top) / scale)
  local ex = math.min(iw, math.ceil((x1 - left) / scale))
  local ey = math.min(ih, math.ceil((y1 - top) / scale))

  -- The destination is where those whole source pixels land.
  local dx = left + math.floor(sx * scale + 0.5)
  local dy = top + math.floor(sy * scale + 0.5)

  return { sx = sx, sy = sy, sw = ex - sx, sh = ey - sy,
           dx = dx, dy = dy,
           dw = left + math.floor(ex * scale + 0.5) - dx,
           dh = top + math.floor(ey * scale + 0.5) - dy }
end

return photos
