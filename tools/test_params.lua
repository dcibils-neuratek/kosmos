-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **Parameters declared once, on the host** (`user/lib/params.lua`,
-- `docs/photoedit.md` P0): a grade's declaration read back as defaults, a
-- row's text, a knob's place, a hostile Look and the numbers C receives.
--
--     build/host/lua tools/test_params.lua [lenient]
--
-- `lenient` is the control: the hostile Look is taken as it came rather than
-- through `valid`, and the checks that nothing undeclared or out of range
-- gets through must fail.
local params = dofile("user/lib/params.lua")
local control = arg[1]

local fails, checks = 0, 0
local function check(ok, what)
  if ok then checks = checks + 1 else fails = fails + 1 print("  " .. what) end
end

local GRADE = params.declare{
  { name = "exposure", label = "Exposure", min = -5, max = 5, default = 0, step = 0.01,
    unit = " EV", signed = true },
  { name = "contrast", label = "Contrast", min = -1, max = 1, default = 0, step = 0.01,
    scale = 100, signed = true },
  { name = "temperature", min = -1, max = 1, default = 0, step = 0.01, scale = 100, unit = "%" },
  { name = "blend", label = "Blend", kind = "choice", options = { "normal", "multiply", "screen" } },
  { name = "invert", kind = "toggle" },
  { name = "radius", min = 0.1, max = 250, default = 2, step = 0.1, unit = " px" },
}

-- 1: defaults and the order C reads.
do
  local d = GRADE:defaults()
  check(d.exposure == 0 and d.contrast == 0 and d.blend == "normal" and d.invert == false and d.radius == 2,
        "the defaults are not the declared ones")
  local s = GRADE:struct(d)
  check(#s == 6 and s[1] == 0 and s[4] == 0 and s[5] == 0 and s[6] == 2, "the struct of the defaults is wrong")
  s = GRADE:struct{ exposure = 1.25, blend = "screen", invert = true }
  check(s[1] == 1.25 and s[2] == 0 and s[4] == 2 and s[5] == 1, "the struct does not follow the declared order")
  check(#GRADE:changed(d) == 0, "the defaults count as changed")
  local c = GRADE:changed{ exposure = 0.5, blend = "normal", invert = true }
  check(#c == 2 and c[1] == "exposure" and c[2] == "invert", "changed names are wrong or out of order")
end

-- 2: what a row shows, and typing it back.
do
  local cases = {
    { "exposure", 0.5, "+0.50 EV" }, { "exposure", -1.234, "-1.23 EV" }, { "exposure", 0, "0.00 EV" },
    { "exposure", -0.001, "0.00 EV" }, { "contrast", 0.2, "+20" }, { "contrast", -0.07, "-7" },
    { "temperature", 0.33, "33%" }, { "radius", 12.3, "12.3 px" },
    { "blend", "multiply", "multiply" }, { "invert", true, "On" },
  }
  local bad = 0
  for _, c in ipairs(cases) do
    local got = GRADE:format(c[1], c[2])
    if got ~= c[3] then bad = bad + 1 print(("    %s %s: %q, not %q"):format(c[1], tostring(c[2]), got, c[3])) end
  end
  check(bad == 0, ("%d rows show the wrong text"):format(bad))

  bad = 0
  for _, c in ipairs(cases) do
    local back = GRADE:parse(c[1], c[3])
    local want = GRADE:clamp(c[1], c[2])
    if type(want) == "number" then want = GRADE:parse(c[1], GRADE:format(c[1], want)) end
    if back ~= want then bad = bad + 1 print(("    %s %q read back as %s"):format(c[1], c[3], tostring(back))) end
  end
  check(bad == 0, ("%d rows do not read back what they show"):format(bad))
  check(GRADE:parse("exposure", "  0.75 EV ") == 0.75 and GRADE:parse("exposure", "0.75") == 0.75,
        "typing a value with or without its unit is not read")
  check(GRADE:parse("exposure", "9") == 5 and GRADE:parse("exposure", "-0.005") ~= nil, "a value past the range is not held to it")
  check(GRADE:parse("exposure", "lots") == nil and GRADE:parse("exposure", "nan") == nil
        and GRADE:parse("exposure", "inf") == nil and GRADE:parse("blend", "dissolve") == nil,
        "a value that is not one was read")
  check(GRADE:parse("contrast", "+20") == 0.2, "a scaled row did not read back its value")
end

-- 3: the knob.
do
  check(GRADE:position("contrast", 0) == 0.5 and GRADE:position("contrast", -1) == 0
        and GRADE:position("contrast", 1) == 1, "the knob is not where the value puts it")
  local bad = 0
  for i = 0, 200 do
    local v = GRADE:value_at("radius", i / 200)
    if v < 0.1 or v > 250 or math.abs(v * 10 - math.floor(v * 10 + 0.5)) > 1e-9 then bad = bad + 1 end
    if GRADE:value_at("radius", GRADE:position("radius", v)) ~= v then bad = bad + 1 end
  end
  check(bad == 0, ("%d knob places are off the step or do not come back"):format(bad))
  check(GRADE:value_at("contrast", 5) == 1 and GRADE:value_at("contrast", 0 / 0) == -1, "a knob past the ends is not held")
end

-- 4: a hostile Look.
do
  local look = {
    exposure = 99, contrast = 0 / 0, temperature = "warm", blend = "dissolve", invert = 1,
    radius = 3.14159, evil = "os.exit()", [1] = "a list entry", nested = { exposure = 1 },
  }
  local clean, problems
  if control == "lenient" then clean, problems = look, {} else clean, problems = GRADE:valid(look) end
  local unknown = 0
  for k in pairs(clean) do if type(k) ~= "string" or not GRADE.by_name[k] then unknown = unknown + 1 end end
  check(unknown == 0, ("%d undeclared names got through"):format(unknown))
  check(clean.exposure == 5, "a number past the range got through")
  check(clean.contrast == 0 and clean.temperature == 0, "a NaN or a string got through as a number")
  check(clean.blend == "normal" and clean.invert == false, "a choice or toggle that is not one got through")
  check(clean.radius == 3.1, "a good number was not snapped to its step")
  check(#problems == 7, ("%d problems said, not 7"):format(#problems))
  local _, p2 = GRADE:valid("not a table")
  check(#p2 == 1, "a Look that is not a table was not refused")
end

-- 5: bad declarations are refused.
do
  local bad = {
    { { name = "x", min = 1, max = 0, default = 0 } },
    { { name = "x", min = 0, max = 1, default = 2 } },
    { { name = "x", min = 0, max = 1, default = 0 }, { name = "x", min = 0, max = 1, default = 0 } },
    { { name = "x y", min = 0, max = 1, default = 0 } },
    { { name = "x", kind = "choice", options = {} } },
    { { name = "x", kind = "choice", options = { "a" }, default = "b" } },
    { { name = "x", kind = "dial" } },
    { { name = "x", min = 0, max = 1, default = 0, step = 0 } },
  }
  local let = 0
  for _, d in ipairs(bad) do if pcall(params.declare, d) then let = let + 1 end end
  check(let == 0, ("%d bad declarations were taken"):format(let))
end

print(("params: %d checks, %d failed%s"):format(checks + fails, fails,
      control and " (the " .. control .. " control: it must fail)" or ""))
os.exit(fails == 0 and 0 or 1)
