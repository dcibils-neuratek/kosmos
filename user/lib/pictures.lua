-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A picture by name, from wherever the name says.
--
--   local pictures = use("/Kosmos/Libraries/pictures.lua")
--   local s, why = pictures.from("/Home/Captures/screenshot.png")   -- a file
--   local s, why = pictures.from("64x64/mail.png")              -- an asset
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
local DECODERS = {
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

-- A surface, or nil and why.
function pictures.from(name)
  local decode, suffix = pictures.decoder(name)

  if not decode then
    return nil, "this opens PNG, JPEG, GIF and WebP, and that is none of them"
  end

  local path, offset, span = part_of(name)

  if not path and name:sub(1, 1) ~= "/" then
    local bytes, why = sys.asset(name)

    if not bytes then return nil, why end

    local ok, made = pcall(decode, bytes)

    if not ok or not made then
      return nil, tostring(made or ("that " .. suffix .. " would not decode"))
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

  local ok, made = pcall(decode, region.at, size)

  -- The compressed copy is scratch: the surface holds the pixels now.
  regions.free(region)

  if not ok or not made then
    -- `made` is the decoder's own sentence when the call raised, which is
    -- the one that says *what* was wrong with the file.
    return nil, tostring(made or ("that " .. suffix .. " would not decode"))
  end

  return made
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
  if not pictures.can_turn(path) then return nil, "only a JPEG or a PNG can be turned" end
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
  return pictures.decoder(path) ~= nil and (pcall(use, "/Kosmos/Kits/picture"))
end

--
-- The frame (`cropframe.lua`'s `cut`) of the picture at `path` written as
-- the new file `to`, which keeps as attributes the original's name and what
-- was done to it. True, or nil and why.
--
function pictures.crop(path, to, frame)
  local ok, why = use("/Kosmos/Kits/picture").crop(path, to, frame)

  if not ok then
    if fs.getattr(to) then fs.send(to, { type = "delete" }) end
    return nil, why
  end

  -- A filesystem that keeps no attributes still has the picture.
  fs.setattr(to, {
    ["photo:original"] = path:match("[^/]+$"), ["photo:orientation"] = frame.orientation,
    ["photo:angle"] = ("%.1f"):format(frame.angle),
    ["photo:crop"] = ("%.2f %.2f %d %d"):format(frame.x, frame.y, frame.w, frame.h),
  })
  return true
end

--
-- **Kept**: each name decoded once, and a wrong one remembered as wrong so
-- it is not read again on every paint. An asset is kept for good; a file is
-- one of the last `bound` (four, as the window manager has always kept), and
-- the oldest is freed when another comes - a photograph is ten megabytes
-- decoded, and a viewer stepping through a folder would otherwise keep them
-- all.
--
function pictures.kept(bound)
  local cache, files = {}, {}
  local keep = {}

  bound = bound or 4

  function keep:get(name)
    local got = cache[name]

    if got ~= nil then return got or nil end

    local made = pictures.from(name)

    cache[name] = made or false

    if made and (name:sub(1, 1) == "/" or name:sub(1, 5) == "part:") then
      files[#files + 1] = name

      while #files > bound do
        local old = table.remove(files, 1)
        local gone = cache[old]

        cache[old] = nil
        if gone and gone ~= made then gone:free() end
      end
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
