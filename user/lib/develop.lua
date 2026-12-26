-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- develop: how a photograph is developed (`docs/photos.md` V5): its values
-- declared once, the eight Looks, Auto, and the line of words a recipe is
-- kept as. The pixels are `develop.c`'s, through the Picture Kit.
--
--   local r = develop.new()                  every value as it begins
--   develop.set(r, "exposure", 0.35)         held to its range and step
--   develop.auto(r, kit.bins(surface))       from the picture's own light
--   kit.develop(to, from, develop.struct(r), scale)
--   develop.line(r)                          "exposure=0.35 look=Warm", or ""
--   develop.read(words)                      a recipe again, whatever it is given
--
-- Sums only: `tools/test_develop.lua` holds them on the Mac.

local params = use("/Kosmos/Libraries/params.lua")

local develop = {}

-- Red, green and blue multiplied by `gain` and raised by `lift`; `contrast`
-- about the middle; `saturation`; and `tone` over what is left.
local LOOKS = {
  { "None" },
  { "Warm", gain = { 1.08, 1, 0.88 }, lift = 0.02 },
  { "Cool", gain = { 0.9, 1, 1.1 } },
  { "Faded", lift = 0.1, contrast = 0.8 },
  { "Vivid", saturation = 1.35 },
  { "Mono", saturation = 0 },
  { "Sepia", lift = 0.02, saturation = 0, tone = { 1.12, 0.98, 0.78 } },
  { "Night", gain = { 0.82, 0.92, 1.12 }, lift = -0.03, contrast = 1.05, saturation = 0.8 },
}

local BY_NAME = {}

develop.LOOKS = {}

for i, l in ipairs(LOOKS) do
  develop.LOOKS[i], BY_NAME[l[1]] = l[1], l
end

local function per_cent(name, label, least, default)
  return { name = name, label = label, min = least, max = 1, default = default or 0, step = 0.01,
           scale = 100, decimals = 0, signed = least < 0 }
end

-- In the order of `struct gfx_develop`; the Look and its strength follow.
develop.VALUES = params.declare{
  { name = "exposure", label = "Exposure", min = -3, max = 3, default = 0, step = 0.05, decimals = 2,
    signed = true },
  per_cent("contrast", "Contrast", -1),
  per_cent("highlights", "Highlights", -1),
  per_cent("shadows", "Shadows", -1),
  per_cent("whites", "Whites", -1),
  per_cent("blacks", "Blacks", -1),
  per_cent("temperature", "Temperature", -1),
  per_cent("tint", "Tint", -1),
  per_cent("vibrance", "Vibrance", -1),
  per_cent("saturation", "Saturation", -1),
  per_cent("sharpness", "Sharpness", 0),
  per_cent("noise", "Noise reduction", 0),
  per_cent("vignette", "Amount", -1),
  { name = "look", label = "Look", kind = "choice", options = develop.LOOKS, default = "None" },
  per_cent("strength", "Strength", 0, 0.8),
}

develop.SECTIONS = {
  { "Light", "exposure", "contrast", "highlights", "shadows", "whites", "blacks" },
  { "Colour", "temperature", "tint", "vibrance", "saturation" },
  { "Look", "look", "strength" },
  { "Detail", "sharpness", "noise" },
  { "Vignette", "vignette" },
}

local VALUES = develop.VALUES
local PIXELS = 13                       -- the values that come before the Look
local LUMA = { 0.2126, 0.7152, 0.0722 }

function develop.new() return VALUES:defaults() end

function develop.set(r, name, v) r[name] = VALUES:clamp(name, v) end

-- The values of `names` as they begin.
function develop.reset(r, names)
  for i = 1, #names do r[names[i]] = VALUES.by_name[names[i]].default end
end

local function matters(r, name) return name ~= "strength" or r.look ~= "None" end

-- Whether the recipe changes nothing.
function develop.plain(r)
  for _, name in ipairs(VALUES:changed(r)) do
    if matters(r, name) then return false end
  end

  return true
end

function develop.same(a, b) return develop.line(a) == develop.line(b) end

-- The Look at its strength, 3 rows of 4.
local function look_matrix(name, strength)
  local l = BY_NAME[name] or BY_NAME.None
  local s, c = l.saturation or 1, l.contrast or 1
  local out = {}

  for i = 1, 3 do
    local tone = l.tone and l.tone[i] or 1

    for j = 1, 3 do
      local whole = i == j and 1 or 0
      local m = ((1 - s) * LUMA[j] + s * whole) * c * (l.gain and l.gain[j] or 1) * tone

      out[#out + 1] = whole + (m - whole) * strength
    end

    out[#out + 1] = (((l.lift or 0) - 0.5) * c + 0.5) * tone * strength
  end

  return out
end

-- The numbers `picture.develop` is given: `struct gfx_develop`.
function develop.struct(r)
  local out = table.move(VALUES:struct(r), 1, PIXELS, 1, {})

  return table.move(look_matrix(r.look, r.strength), 1, 12, PIXELS + 1, out)
end

-- What differs from the beginning, in words a file's attribute keeps.
function develop.line(r)
  local out = {}

  for _, name in ipairs(VALUES:changed(r)) do
    if matters(r, name) then
      out[#out + 1] = name .. "=" .. (type(r[name]) == "number" and ("%.2f"):format(r[name]) or r[name])
    end
  end

  return table.concat(out, " ")
end

function develop.read(words)
  local given = {}

  for name, v in tostring(words or ""):gmatch("(%a+)=(%S+)") do given[name] = tonumber(v) or v end
  return (VALUES:valid(given))
end

--------------------------------------------------------------------------
-- Auto.
--------------------------------------------------------------------------

-- The value, 0 to 255, that a share `p` of the pixels do not pass.
local function reached(bins, p)
  local all, so_far = 0, 0

  for i = 1, 256 do all = all + bins[i] end

  for i = 1, 256 do
    so_far = so_far + bins[i]
    if so_far >= all * p and so_far > 0 then return i - 1 end
  end

  return 0
end

local function mean(bins)
  local n, sum = 0, 0

  for i = 1, 256 do n, sum = n + bins[i], sum + bins[i] * (i - 1) end
  return n > 0 and sum / n or 0
end

local function held(v, least, most) return math.max(least, math.min(most, v)) end
local function log2(v) return math.log(v, 2) end

-- The light set by the darkest, middle and brightest of the picture, and the
-- balance half way to its three colours being equal. `bins` are `kit.bins`'s,
-- of the picture before it is developed.
function develop.auto(r, bins)
  local low, middle, high = reached(bins.luma, 0.005), reached(bins.luma, 0.5), reached(bins.luma, 0.995)

  if high == 0 then return end

  -- Towards a middle grey, and not far past where the brightest clips.
  local stops = held(0.6 * log2(118 / held(middle, 8, 247)), -1.5, 1.5)

  stops = math.min(stops, math.max(0, log2(255 / high) + 0.15))
  develop.set(r, "exposure", stops)

  local light = 2 ^ r.exposure / 255

  develop.set(r, "whites", held((1 - high * light) * 5, -1, 1))
  develop.set(r, "blacks", held(-low * light * 5, -1, 0))
  develop.set(r, "contrast", held((0.7 - (high - low) * light) / 2, 0, 0.2))

  local red, green, blue = mean(bins.r), mean(bins.g), mean(bins.b)

  if red >= 8 and green >= 8 and blue >= 8 then
    develop.set(r, "temperature", held(log2(blue / red) / 0.7 / 2, -0.2, 0.2))
    develop.set(r, "tint", held(log2(green / math.sqrt(red * blue)) / 0.35 / 2, -0.2, 0.2))
  end
end

return develop
