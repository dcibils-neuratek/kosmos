-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- exportsheet.lua's arithmetic on this Mac: the size a picture is exported
-- at, and the name of its file.

function use(path)
  if path:find("ui.lua", 1, true) then return { theme = {} } end
  return {}
end

local sheet = dofile("user/lib/exportsheet.lua")
local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then failed = failed + 1 print("FAIL: " .. what) end
end

local function size(want_w, want_h, ...)
  local w, h = sheet.size(...)

  check(w == want_w and h == want_h, ("%s of %dx%d is %dx%d"):format(..., select(2, ...), select(3, ...), w, h))
end

size(5120, 3413, "full", 5120, 3413)
size(2560, 1707, "long", 5120, 3413)
size(1707, 2560, "long", 3413, 5120)
size(600, 400, "long", 600, 400)              -- never larger
size(300, 200, "half", 600, 400)
size(301, 201, "half", 601, 401)
size(1024, 683, "custom", 5120, 3413, 1024)
size(600, 400, "custom", 600, 400, 6000)
size(1, 1, "custom", 5000, 2, 1)              -- a side is a pixel at the least
size(600, 400, "custom", 600, 400, 0)

local function named(want, text, kind)
  local got = sheet.file(text, kind)

  check(got == want, ("%q as %s is %s"):format(text, kind, tostring(got)))
end

named("Harbour.jpg", "Harbour", "jpeg")
named("Harbour.jpg", "Harbour.JPG", "jpeg")
named("Harbour.jpg", "  Harbour.jpeg ", "jpeg")
named("Harbour.jpg.png", "Harbour.jpg", "png")
named("St. Ives.webp", "St. Ives", "webp")
named(nil, "   ", "png")
named(nil, "a/b", "png")
named(".jpg.jpg", ".jpg", "jpeg")

if failed > 0 then print(("FAIL: %d of %d checks on the Export sheet"):format(failed, checks)) os.exit(1) end
print(("PASS: %d checks on the Export sheet's sizes and names"):format(checks))
