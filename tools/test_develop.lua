-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- develop.lua on this Mac (`docs/photos.md` V5): a recipe kept as words and
-- read back, a hostile one held to its ranges, the numbers C is given, the
-- Looks against their steps, and Auto from histograms whose answer is known.
--
--     build/host/lua tools/test_develop.lua [trusting]
--
-- `trusting` takes the hostile words as they came, and must fail.

function use(path) return dofile("user/lib/" .. path:match("[^/]+$")) end

local develop = dofile("user/lib/develop.lua")
local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then failed = failed + 1 print("FAIL: " .. what) end
end

local function near(a, b, by) return math.abs(a - b) <= (by or 1e-9) end

-- Words, and back.
local r = develop.new()
check(develop.plain(r) and develop.line(r) == "", "a new recipe says " .. develop.line(r))
develop.set(r, "strength", 0.3)
check(develop.plain(r) and develop.line(r) == "", "a strength without a Look counts")
develop.set(r, "look", "Warm")
develop.set(r, "exposure", 0.35)
develop.set(r, "contrast", -0.123)
check(not develop.plain(r), "a changed recipe is plain")
check(develop.line(r) == "exposure=0.35 contrast=-0.12 look=Warm strength=0.30", "its words: " .. develop.line(r))
check(develop.same(develop.read(develop.line(r)), r), "its words read back: " .. develop.line(develop.read(develop.line(r))))
check(develop.read(develop.line(r)).strength == 0.3, "the strength did not come back")

math.randomseed(7)
for _ = 1, 300 do
  local a = develop.new()

  for _, p in ipairs(develop.VALUES.list) do
    if p.kind == "number" then develop.set(a, p.name, p.min + math.random() * (p.max - p.min)) end
  end
  develop.set(a, "look", develop.LOOKS[math.random(#develop.LOOKS)])

  local words = develop.line(a)
  local b = develop.read(words)

  if a.look == "None" then b.strength = a.strength end
  for _, p in ipairs(develop.VALUES.list) do
    if a[p.name] ~= b[p.name] then check(false, p.name .. " came back otherwise from " .. words) end
  end
  check(#words < 512, #words .. " bytes of words")
end

-- Words from anybody.
local hostile = "exposure=99 contrast=nan shadows=inf look=Evil tint=-7 os=1 blacks= vignette=0x1p3 =3 noise=-1"
local h = arg[1] == "trusting" and { exposure = 99, tint = -7, look = "Evil" } or develop.read(hostile)
check(h.exposure == 3 and h.tint == -1 and h.look == "None", "hostile words were believed")
check(h.contrast == 0 and h.shadows == 0 and h.os == nil and h.noise == 0 and h.vignette == 1, "or some of them")
for _, w in ipairs{ "", "=", 7, true } do check(develop.plain(develop.read(w)), "nonsense is a recipe") end
check(develop.plain(develop.read(nil)), "nothing is a recipe")

-- What C is given.
local s = develop.struct(develop.new())
check(#s == 25, #s .. " numbers for C")
for i = 1, 25 do
  local want = (i == 14 or i == 19 or i == 24) and 1 or 0
  check(s[i] == want, "number " .. i .. " of a new recipe is " .. tostring(s[i]))
end

-- Each Look by its steps, one after another.
local function steps(name, v)
  local L = ({ Warm = { { 1.08, 1, 0.88 }, 0.02, 1, 1 }, Cool = { { 0.9, 1, 1.1 }, 0, 1, 1 },
               Faded = { { 1, 1, 1 }, 0.1, 0.8, 1 }, Vivid = { { 1, 1, 1 }, 0, 1, 1.35 },
               Mono = { { 1, 1, 1 }, 0, 1, 0 }, Sepia = { { 1, 1, 1 }, 0.02, 1, 0, { 1.12, 0.98, 0.78 } },
               Night = { { 0.82, 0.92, 1.12 }, -0.03, 1.05, 0.8 }, None = { { 1, 1, 1 }, 0, 1, 1 } })[name]
  local out = {}

  for i = 1, 3 do out[i] = (v[i] * L[1][i] + L[2] - 0.5) * L[3] + 0.5 end

  local l = 0.2126 * out[1] + 0.7152 * out[2] + 0.0722 * out[3]

  for i = 1, 3 do out[i] = (l + (out[i] - l) * L[4]) * (L[5] and L[5][i] or 1) end
  return out
end

for _, name in ipairs(develop.LOOKS) do
  for _, strength in ipairs{ 0, 0.4, 1 } do
    local a = develop.new()

    a.look, a.strength = name, strength

    local m = develop.struct(a)

    for _, v in ipairs{ { 0, 0, 0 }, { 1, 1, 1 }, { 0.8, 0.3, 0.1 }, { 0.1, 0.5, 0.9 } } do
      local want = steps(name, v)

      for i = 1, 3 do
        local at = 13 + (i - 1) * 4
        local got = m[at + 1] * v[1] + m[at + 2] * v[2] + m[at + 3] * v[3] + m[at + 4]

        check(near(got, v[i] + (want[i] - v[i]) * strength), name .. " at " .. strength .. " makes " .. got)
      end
    end
  end
end

-- Resetting a section.
develop.reset(r, { "exposure", "contrast" })
check(r.exposure == 0 and r.contrast == 0 and r.look == "Warm", "a section's reset")

-- Auto. `spread` is a histogram whose pixels lie evenly from `a` to `b`.
local function spread(a, b)
  local t = {}

  for i = 0, 255 do t[i + 1] = i >= a and i <= b and 100 or 0 end
  return t
end

local function auto(red, green, blue, luma)
  local a = develop.new()

  develop.auto(a, { r = red, g = green or red, b = blue or red, luma = luma or green or red })
  return a
end

local a = auto(spread(0, 255))
check(math.abs(a.exposure) <= 0.1 and a.temperature == 0 and a.tint == 0 and a.contrast == 0
      and math.abs(a.whites) < 0.35, "a whole picture is changed: " .. develop.line(a))
a = auto(spread(10, 90))
check(a.exposure > 0.5 and a.blacks < 0 and a.contrast > 0, "a dark picture: " .. develop.line(a))
a = auto(spread(150, 250))
check(a.exposure < -0.3, "a light picture: " .. develop.line(a))
a = auto(spread(40, 240), spread(20, 200), spread(0, 120))
check(a.temperature < 0 and a.temperature >= -0.2, "a warm picture is not cooled: " .. develop.line(a))
a = auto(spread(0, 160), spread(40, 240), spread(0, 160))
check(a.tint > 0 and a.tint <= 0.2, "a green picture's tint: " .. develop.line(a))
a = auto(spread(0, 0))
check(develop.plain(a), "black: " .. develop.line(a))

local halves = spread(0, 0)
halves[256] = 100
a = auto(halves)
check(math.abs(a.exposure) <= 1.5 and a.contrast == 0, "half black, half white: " .. develop.line(a))

print(("develop.lua: %d checks, %d failed"):format(checks, failed))
os.exit(failed == 0 and 0 or 1)
