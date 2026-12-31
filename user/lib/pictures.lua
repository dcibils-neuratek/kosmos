-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A picture by name, from wherever the name says.
--
--   local pictures = use("/Kosmos/Libraries/pictures.lua")
--   local s, why = pictures.from("/Home/Captures/screenshot.png")   -- a file
--   local s, why = pictures.from("test-pattern.png")            -- an asset
--   local s, why = pictures.from(pictures.icon("mail", 48))     -- an icon at a size
--   local s, why = pictures.from(pictures.line("search", 15))   -- a line icon's coverage
--   local keep = pictures.kept(4)      -- files decoded once, four at most
--   local s = keep:get(name)
--   local name = pictures.part(path, offset, bytes, mime)  -- a picture inside a file
--   local facts, why = pictures.facts("/Home/Photos/harbour.jpg")  -- its EXIF
--
-- **A path beginning `/` is a file; any other name is carried in the image**
-- and handed over by `sys.asset` - the icons, the test pictures, the
-- desktop's wallpapers. The file is read into pages (`regions.lua`) and
-- decoded from there, so its bytes never become a Lua string: a photograph
-- is megabytes, and the decoder is C.
--
-- **One door.** This was the window manager's, from when it drew every
-- window's pictures. Windows paint themselves now (`docs/astra-display.md`
-- D2c), and the kit's own lookup knew only the image's assets - so a file
-- named to `ui.image` drew nothing, and Photo showed every capture black
-- (Diego, on the M700, 10 October 2026: "printi screen saves a black image").
-- The window manager and the kit both come here now.
--

local regions = use("/Kosmos/Libraries/regions.lua")

local pictures = {}

-- GIF and WebP since daily-driver item (9) (`docs/pictures.md`): a GIF's
-- first frame, and a WebP of any kind, an animated one's first frame.
-- An SVG has no pixels of its own: it is drawn with its longer side at
-- 1024, or at the size it asks for when that is larger, to 4096.
local SVG_LEAST, SVG_MOST = 1024, 4096

-- The width and height being asked for, the longer side alone, or a
-- rectangle to fill (`fill`).
local asked = nil

local function drawing(...)
  local pic, why = use("/Kosmos/Kits/svg").parse(...)

  if not pic then return nil, why end

  local w, h = pic:size()

  if asked and asked.fill then
    -- Its middle, at its own size or larger where that would not cover.
    local s = gfx.surface{ w = asked.w, h = asked.h }
    local k = math.max(asked.fill, asked.w / w, asked.h / h)
    local ok, bad = pcall(pic.draw, pic, s, (asked.w - w * k) / 2, (asked.h - h * k) / 2, w * k, h * k)

    pic:free()

    if ok then return s end

    s:free()
    return nil, bad
  end

  local longer = math.max(w, h)
  local scale = (asked and asked.longest or math.max(SVG_LEAST, math.min(SVG_MOST, longer))) / longer
  local s, bad = pic:surface(asked and asked.w or math.max(1, math.floor(w * scale + 0.5)),
                             asked and asked.h or math.max(1, math.floor(h * scale + 0.5)))

  pic:free()

  return s, bad
end

local DECODERS = {
  svg  = drawing,
  png  = function(...) return gfx.png(...) end,
  jpg  = function(...) return gfx.jpeg(...) end,
  jpeg = function(...) return gfx.jpeg(...) end,
  gif  = function(...) return gfx.gif(...) end,
  webp = function(...) return gfx.webp(...) end,
}

--
-- **A picture inside another file**, by a name like any other's: a song's
-- cover - an ID3 `APIC`, a FLAC `PICTURE` block, an MP4 `covr` - which
-- `tags.lua` finds in place and says as an offset and a length, and which
-- is never a file of its own (`docs/player.md`, Albums). The name is
-- `part:<offset>:<bytes>:<kind>:<path>`, so everything that takes a
-- picture's name takes it - `ui.picture`, a thumbnail (`thumb:WxH:part:...`)
-- - and the span is read straight into pages, as a file is, never into a
-- Lua string. `kind` is "png", "jpg", "gif" or "webp", from the tag's MIME
-- type; nil when the tag names none of them, since a decoder chosen by
-- guessing is not one.
--
local MIMES = { ["image/png"] = "png", ["image/jpeg"] = "jpg", ["image/jpg"] = "jpg",
                ["image/gif"] = "gif", ["image/webp"] = "webp" }

function pictures.part(path, offset, bytes, mime)
  local kind = MIMES[tostring(mime or ""):lower()]

  offset, bytes = math.tointeger(offset), math.tointeger(bytes)

  if not kind or not offset or not bytes or offset < 0 or bytes <= 0 then return nil end

  return ("part:%d:%d:%s:%s"):format(offset, bytes, kind, tostring(path))
end

local function part_of(name)
  local offset, bytes, kind, path = tostring(name):match("^part:(%d+):(%d+):(%a+):(/.+)$")

  if not offset then return nil end

  return path, tonumber(offset), tonumber(bytes), kind
end

-- The decoder a name's suffix asks for, and the suffix.
function pictures.decoder(name)
  local _, _, _, kind = part_of(name)
  local suffix = kind or tostring(name):lower():match("%.([%a]+)$")

  return suffix and DECODERS[suffix], suffix
end

-- The endings of every picture `decoder` reads, for the Open panel.
function pictures.endings()
  local out = {}

  for ext in pairs(DECODERS) do out[#out + 1] = ext end
  table.sort(out)
  return out
end

-- Whether a file is a drawing, sharp at any size.
function pictures.is_drawing(name)
  return tostring(name):lower():match("%.svg$") ~= nil
end

-- A drawing's name at one size in pixels, for whatever takes a picture's
-- name: `drawn:WxH:` and the path or the asset's name.
function pictures.drawn(path, w, h)
  return ("drawn:%dx%d:%s"):format(w, h, path)
end

-- A drawing's middle filling a rectangle: at its own size or larger, for a
-- wallpaper, or at any size, for a small picture of it.
function pictures.filling(path, w, h)
  return ("filling:%dx%d:%s"):format(w, h, path)
end

function pictures.covering(path, w, h)
  return ("covering:%dx%d:%s"):format(w, h, path)
end

--
-- **Icons are drawings** (`docs/roadmap.md`, SV3): each is an SVG file in the
-- image, drawn at the size asked for. A coloured icon has a simple drawing
-- for small sizes; a line icon is white, for its coverage, and some have a
-- finer line for large sizes.
--
local ICON_SIMPLE, LINE_LARGE = 20, 64

-- The names of a coloured icon and of a line icon at `size` pixels, for
-- whatever takes a picture's name.
function pictures.icon(name, size)
  return ("icon:%d:%s"):format(math.floor(size + 0.5), (tostring(name):gsub("%.png$", "")))
end

function pictures.line(name, size)
  return ("line:%d:%s"):format(size, name)
end

-- The same icon at another size, or nil for a name that is not an icon's.
function pictures.icon_at(name, size)
  local kind, icon = name:match("^(%a+):%d+:(.+)$")

  return (kind == "icon" or kind == "line") and ("%s:%d:%s"):format(kind, size, icon) or nil
end

-- Parsed icons by file, kept: a few kilobytes each. False for one that is
-- not there.
local parsed = {}

local function parse_icon(file)
  if parsed[file] == nil then
    local bytes = sys.asset(file)

    parsed[file] = bytes and use("/Kosmos/Kits/svg").parse(bytes) or false
  end

  return parsed[file] or nil
end

local function draw_icon(kind, size, name)
  if size < 1 or size > 1024 then return nil, "not a size to draw an icon at" end

  local pic, colour

  if kind == "line" then
    pic = size >= LINE_LARGE and parse_icon("line/" .. name .. "-large.svg")
          or parse_icon("line/" .. name .. ".svg")
    colour = 0xffffffff
  else
    pic = size <= ICON_SIMPLE and parse_icon("icons/" .. name .. "-16.svg")
          or parse_icon("icons/" .. name .. ".svg")
  end

  if not pic then return nil, "no icon named " .. name end

  return pic:surface(size, size, colour)
end

-- The least a drawing may be shrunk to when it fills a rectangle.
local FILLS = { filling = 1, covering = 0 }

-- A surface, or nil and why.
function pictures.from(name)
  local kind, side, icon = tostring(name):match("^(%a+):(%d+):(.+)$")

  if kind == "icon" or kind == "line" then return draw_icon(kind, tonumber(side), icon) end

  local how, w, h, drawing = tostring(name):match("^(%a+):(%d+)x(%d+):(.+)$")

  if (how == "drawn" or FILLS[how]) and pictures.is_drawing(drawing) then
    w, h = tonumber(w), tonumber(h)

    if w < 1 or h < 1 or w > SVG_MOST or h > SVG_MOST then return nil, "not a size to draw at" end

    asked = { w = w, h = h, fill = FILLS[how] }
    local s, why = pictures.from(drawing)
    asked = nil

    return s, why
  end

  local decode, suffix = pictures.decoder(name)

  if not decode then
    return nil, "that is not a PNG, JPEG, GIF, WebP or SVG picture"
  end

  local path, offset, span = part_of(name)

  if not path and name:sub(1, 1) ~= "/" then
    local bytes, why = sys.asset(name)

    if not bytes then return nil, why end

    local ok, made, bad = pcall(decode, bytes)

    if not ok or not made then
      return nil, tostring(made or bad or ("that " .. suffix .. " would not decode"))
    end

    return made
  end

  local size, done, region

  if path then
    -- A span of the file, read where it is: `read_into` puts what it read
    -- at the region's start whatever the offset, so one read is the span.
    size = span
    region = regions.make(size)

    if not region then return nil, "no memory for a picture that size" end

    done = fs.read_into(path, region.cap, offset, size) or 0
  else
    size = (fs.getattr(name) or {}).size

    if not size or size == 0 then
      return nil, "cannot read " .. tostring(name)
    end

    region = regions.make(size)

    if not region then
      return nil, "no memory for a picture that size"
    end

    done = regions.read_file(name, region, size) or 0
  end

  if done ~= size then
    regions.free(region)
    return nil, "could only read " .. done .. " of " .. size .. " bytes"
  end

  local ok, made, bad = pcall(decode, region.at, size)

  -- The compressed copy is scratch: the surface holds the pixels now.
  regions.free(region)

  if not ok or not made then
    -- `made` is the decoder's own sentence when the call raised, which is
    -- the one that says *what* was wrong with the file.
    return nil, tostring(made or bad or ("that " .. suffix .. " would not decode"))
  end

  return made
end

-- A picture for a program that keeps its pixels: a drawing with its longer
-- side at `longest`, and any other picture at its own size.
function pictures.sized(path, longest)
  asked = { longest = longest }
  local s, why = pictures.from(path)
  asked = nil

  return s, why
end

-- Any picture here as a PNG's bytes, for a program that keeps only PNG and
-- JPEG. A drawing's longer side is 2048.
function pictures.as_png(path)
  local s, why = pictures.sized(path, 2048)

  if not s then return nil, why end

  local ok, png = pcall(gfx.encode_png, s, { alpha = true })

  s:free()

  if not ok then return nil, tostring(png) end

  return png
end

--
-- **What a photograph says about itself** (`docs/photos.md` V2): its EXIF,
-- through the one reader (`gfx.exif`, `exif.c`) - the camera, the lens,
-- the exposure, when and where, which way up - from the file's first
-- 128 KB, read into pages as the picture itself is, so not a byte of it
-- becomes a Lua string. An empty table for a picture with no EXIF, which
-- is most PNGs and every screenshot; nil and why for a file that cannot be
-- read or whose EXIF is broken. JPEG only for now: PNG's eXIf and WebP's
-- EXIF chunk carry the same block (`gfx_exif_read_tiff`), and join when a
-- caller has one.
--
pictures.FACTS_BYTES = 128 * 1024

function pictures.facts(path)
  local suffix = tostring(path):lower():match("%.(%a+)$")

  if suffix ~= "jpg" and suffix ~= "jpeg" then return {} end

  local size = (fs.getattr(path) or {}).size

  if not size or size == 0 then return nil, "cannot read " .. tostring(path) end

  local want = math.min(size, pictures.FACTS_BYTES)
  local region = regions.make(want)

  if not region then return nil, "no memory to read it" end

  local done = fs.read_into(path, region.cap, 0, want)
  local ok, facts, why

  if done then
    ok, facts, why = pcall(gfx.exif, region.at, done)
  else
    -- A filesystem with no pages to hand over - `/Temporary`, `/Home` in
    -- memory - answers with a value, as `regions.read_file` says; those
    -- hold small files, so the string is small too.
    local data = fs.read(path)

    ok, facts, why = false, "cannot read " .. tostring(path), nil

    if type(data) == "string" then ok, facts, why = pcall(gfx.exif, data:sub(1, want)) end
  end

  regions.free(region)

  if not ok then return nil, tostring(facts) end

  return facts, why
end

-- Whether `pictures.turn` can turn a file: a JPEG anywhere, and a PNG in an
-- image with the Picture Kit.
function pictures.can_turn(path)
  local suffix = tostring(path):lower():match("%.(%a+)$")

  if suffix == "png" then return (pcall(use, "/Kosmos/Kits/picture")) end

  return suffix == "jpg" or suffix == "jpeg"
end

-- A PNG's samples moved and written back as they were. The file is written
-- beside itself first, and that copy is left when the second write fails.
local function turn_png(path, orientation)
  local spare = path .. ".turning"

  if fs.getattr(spare) then return nil, "there is a " .. spare:match("[^/]+$") .. " in the way" end

  local ok, why, broken = use("/Kosmos/Kits/picture").turn(path, spare, orientation)

  if broken then return nil, why .. "; the picture is in " .. spare:match("[^/]+$") end
  if fs.getattr(spare) then fs.send(spare, { type = "delete" }) end

  return ok, why
end

-- `insert` put in place of the `remove` bytes at `at` of a file. The same
-- number of bytes are written where they are, in one piece. Any other number,
-- or a filesystem that only takes whole files, has the file written again.
local function change_file(path, size, at, remove, insert)
  if #insert == remove then
    local piece, why = regions.unmapped(remove)

    if not piece then return nil, why end

    local put, oops = sys.region_write(piece.cap, 0, insert)

    if put then put, oops = fs.write_from_at(path, piece.cap, at, remove) end

    regions.free(piece)
    if put then return true end
    if not tostring(oops):find("no such operation", 1, true) then return nil, oops end
  end

  local was, why = regions.read_whole(path)

  if not was then return nil, why end

  local new_size = size - remove + #insert
  local new, oops = regions.unmapped(new_size)
  local put = new ~= nil

  if put then put, oops = sys.region_copy(new.cap, 0, was.cap, 0, at) end
  if put then put, oops = sys.region_write(new.cap, at, insert) end

  if put then
    put, oops = sys.region_copy(new.cap, at + #insert, was.cap, at + remove, size - at - remove)
  end

  if put then put, oops = regions.write_file(path, new, new_size) end

  regions.free(was, new)
  return put and true or nil, oops
end

--
-- A JPEG turned to `orientation`, 1 to 8, by its EXIF, so its picture is
-- not encoded again; a PNG by its samples, with none changed. True, or nil and
-- why.
--
function pictures.turn(path, orientation)
  if not pictures.can_turn(path) then return nil, "Kosmos can only turn a JPEG or a PNG" end
  if tostring(path):lower():match("%.png$") then return turn_png(path, orientation) end

  local size = (fs.getattr(path) or {}).size

  if not size or size == 0 then return nil, "cannot read " .. tostring(path) end

  local want = math.min(size, pictures.FACTS_BYTES)
  local region, no_room = regions.make(want)

  if not region then return nil, no_room end

  local got, why = regions.read_file(path, region, want)
  local at, remove, insert

  if got then at, remove, insert = gfx.exif_turn(region.at, got, orientation) end

  regions.free(region)

  if not at then return nil, why or remove or "cannot read it" end

  return change_file(path, size, at, remove, insert)
end

-- Whether a frame can be cut out of a file: any picture there is a decoder
-- for, in an image with the Picture Kit.
function pictures.can_crop(path)
  local decode, suffix = pictures.decoder(path)

  return decode ~= nil and suffix ~= "svg" and (pcall(use, "/Kosmos/Kits/picture"))
end

--
-- **Kept**: each name decoded once, and a wrong one remembered as wrong so
-- it is not read again on every paint. An asset is kept for good, and the
-- last 256 icons, since a growing dock asks for many sizes; a file is
-- one of the last `bound` (four, as the window manager has always kept), and
-- the oldest is freed when another comes - a photograph is ten megabytes
-- decoded, and a viewer stepping through a folder would otherwise keep them
-- all.
--
local ICONS_KEPT = 256

function pictures.kept(bound)
  local cache, files, icons = {}, {}, {}
  local keep = {}

  bound = bound or 4

  -- Puts `name` last in `list` and frees the oldest past `most`.
  local function remember(list, name, most)
    list[#list + 1] = name
    if #list <= most then return end

    local old = table.remove(list, 1)
    local gone = cache[old]

    cache[old] = nil
    if gone then gone:free() end
  end

  function keep:get(name)
    local got = cache[name]

    if got ~= nil then return got or nil end

    local made = pictures.from(name)

    cache[name] = made or false

    if made and (name:sub(1, 1) == "/" or name:sub(1, 5) == "part:" or name:sub(1, 6) == "drawn:") then
      remember(files, name, bound)
    elseif made and (name:sub(1, 5) == "icon:" or name:sub(1, 5) == "line:") then
      remember(icons, name, ICONS_KEPT)
    end

    return made
  end

  -- Drops a file's picture, so the next get reads it again.
  function keep:forget(name)
    local gone = cache[name]

    cache[name] = nil
    for i, f in ipairs(files) do
      if f == name then table.remove(files, i) break end
    end
    if gone then gone:free() end
  end

  return keep
end

return pictures
