-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- photosave: an edited picture written to the disk (`docs/photos.md` V7).
-- Each call takes as long as the picture is large, so Photo Viewer makes them
-- on its window's worker.
--
--   save.copy{ from = original, to = path, frame = cut, w = 5120, h = 3413,
--              orientation = 6, look = "exposure=0.35" }
--   save.replace{ from = original, frame = cut, look = "", copy = path or nil }
--   save.export{ from =, to = path or nil, frame =, look =, finish = { kind = "jpeg",
--                quality = 88, w = 2560, h = 1707, facts = "no place" } }
--   save.turned(path, recipe, "left")
--
-- `w` and `h` are the original's upright size and `orientation` its EXIF's,
-- which a worker, having no `gfx`, cannot read. `frame` is what
-- `cropframe.lua`'s `cut` says and `look` what `develop.lua`'s `line` does,
-- and what was done is kept as attributes on
-- the copy (`photos.lua`, `recipe_attrs`).

local files = use("/Kosmos/Libraries/files.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local photos = use("/Kosmos/Libraries/photos.lua")

local save = {}

local KINDS = { png = "png", jpg = "jpeg", jpeg = "jpeg", webp = "webp" }

local function split(path)
  local dir, name = path:match("^(.*)/([^/]+)$")

  return dir == "" and "/" or dir, name
end

local function remove(path)
  if fs.getattr(path) then fs.send(path, { type = "delete" }) end
end

-- The frame of `a.from`, developed, as the file `to`.
local function write(a, to, finish)
  local develop = use("/Kosmos/Libraries/develop.lua")
  local recipe = develop.read(a.look)

  return use("/Kosmos/Kits/picture").crop(a.from, to, a.frame, finish,
                                          not develop.plain(recipe) and develop.struct(recipe) or nil)
end

local function make(a, to)
  local kind = KINDS[tostring(to:lower():match("%.(%a+)$"))]

  if not kind then return nil, "a picture is saved as png, jpg or webp" end

  local ok, why = write(a, to, { kind = kind })

  if not ok then remove(to) end
  return ok, why
end

-- The bytes of `from` put into the file `to`, which keeps its attributes,
-- and `from` removed. `from` stays when they could not all be written.
local function put_in_place(from, to)
  local region, why = regions.read_whole(from)

  if not region then return nil, why end

  local ok, oops = regions.write_file(to, region, fs.getattr(from).size)

  regions.free(region)

  if not ok then return nil, ("%s; the picture is in %s"):format(tostring(oops), select(2, split(from))) end

  remove(from)
  return true
end

-- A name beside `path` for a file being written, that no folder shows as a
-- picture.
local function beside(path)
  local spare = path .. ".saving"

  if fs.getattr(spare) then return nil, "there is a " .. select(2, split(spare)) .. " in the way" end
  return spare
end

-- The picture `a.from` as edited, written to `a.to`: a new file, or over
-- one that is there. True, or nil and why.
function save.copy(a)
  local was = fs.getattr(a.from)
  local there = fs.getattr(a.to)

  if not was then return nil, "the original is not there" end
  if a.from:lower() == a.to:lower() then return nil, "that is the original's own name" end

  local kind = KINDS[tostring(a.to:lower():match("%.(%a+)$"))]
  local ok, why

  if not there then
    ok, why = make(a, a.to)
  elseif not kind then
    ok, why = nil, "a picture is saved as png, jpg or webp"
  else
    local spare

    spare, why = beside(a.to)

    if spare then
      ok, why = write(a, spare, { kind = kind })
      if ok then ok, why = put_in_place(spare, a.to) else remove(spare) end
    end
  end

  if not ok then return nil, why end

  local dir, name = split(a.from)

  -- A filesystem that keeps no attributes still has the picture.
  fs.setattr(a.to, photos.recipe_attrs{
    original = dir == split(a.to) and name or a.from, bytes = fs.getattr(a.to).size, frame = a.frame,
    look = a.look, was = { bytes = was.size, orientation = a.orientation or 1, w = a.w, h = a.h } })
  return true
end

-- The edited picture under the original's own name, and the original in the
-- Trash; so is `a.copy`, the edited copy this began from. The new path, or
-- nil and why.
function save.replace(a)
  local dir, name = split(a.from)
  local was = fs.getattr(a.from)

  if not was then return nil, "the original is not there" end

  local ext = name:match("%.(%a+)$")
  local to = KINDS[tostring(ext):lower()] and name or (name:match("^(.+)%.[^.]+$") or name) .. ".png"
  local spare, why = beside(a.from)

  if not spare then return nil, why end

  local ok

  ok, why = write(a, spare, { kind = KINDS[to:lower():match("%.(%a+)$")] })

  if not ok then
    remove(spare)
    return nil, why
  end

  -- A name that is taken only when the kind had to change.
  if to ~= name then to, why = files.free_name(dir, to) end
  if to then ok, why = files.to_trash(a.from) else ok = nil end

  if not ok then
    remove(spare)
    return nil, why
  end

  to = files.join(dir, to)
  ok, why = files.move(spare, to)

  if not ok then
    return nil, ("%s; the picture is in %s"):format(tostring(why), select(2, split(spare)))
  end

  -- What was said of the picture is still said of it, but for what was read
  -- from the old file and what an older edit left.
  local keep = {}

  for k, v in pairs(was) do
    if type(k) == "string" and k:find(":", 1, true) and not k:find("^photo:") then keep[k] = v end
  end

  if next(keep) then fs.setattr(to, keep) end
  if a.copy and a.copy ~= a.from then files.to_trash(a.copy) end

  return to
end

-- The picture `a.from` as edited, written as `a.finish` says to a new file,
-- which keeps nothing of the edit. Its { bytes, depth }, or nil and why. With
-- no `a.to` nothing is written.
function save.export(a)
  if a.to and fs.getattr(a.to) then return nil, "there is already a " .. select(2, split(a.to)) end

  local bytes, why = write(a, a.to, a.finish)

  if not bytes then
    if a.to then remove(a.to) end
    return nil, why
  end

  local was = a.finish.kind == "png" and use("/Kosmos/Kits/picture").probe(a.from)

  return { bytes = bytes, depth = was and was.depth > 8 and 16 or 8 }
end

-- After an edited copy at `path` was turned, its recipe turned with it.
-- `recipe` is what `photos.recipe` said before the turn.
function save.turned(path, recipe, how)
  local cropframe = use("/Kosmos/Libraries/cropframe.lua")
  local frame = cropframe.new(recipe.was.w, recipe.was.h)

  if not frame:load(recipe.frame) then return end

  frame:turn(how)
  recipe.frame, recipe.bytes = frame:cut(), fs.getattr(path).size
  fs.setattr(path, photos.recipe_attrs(recipe))
end

return save
