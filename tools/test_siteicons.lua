-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Sites' icons, on the Mac (`user/lib/siteicons.lua`): which file an
-- address has, which addresses have none, when an icon is wanted again,
-- and the ones no longer kept for deleted.

local icons = assert(loadfile("user/lib/siteicons.lua"))()
local failures, checks = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print(("not ok %d - %s"):format(checks, what))
  end
end

local files = {}
fs = {
  getattr = function(path) return files[path] end,
  read = function(path) return files[path] and "bytes" end,
  list = function()
    local out = {}
    for path in pairs(files) do out[#out + 1] = path:match("([^/]+)$") end
    return out
  end,
  send = function(path, msg) if msg.type == "delete" then files[path] = nil end return true end,
}

local decoded, rounded, corner = 0, 0, 0xff102030
gfx = { png = function(bytes)
  if bytes == "" then error("no picture") end
  decoded = decoded + 1
  return { size = function() return 64, 64 end, get = function() return corner end,
           cut_round = function() rounded = rounded + 1 end }
end }

local DIR = icons.DIR .. "/"

check(icons.path("https://www.Example.org:8080/a/b?c#d") == DIR .. "example.org.png", "a host, plain")
check(icons.path("http://10.0.2.2/") == DIR .. "10.0.2.2.png", "an address by number")
check(icons.path("https://a:b@example.org/") == DIR .. "example.org.png", "a name before the host")
check(icons.path("file:///Home/a.html") == nil, "a file has none")
check(icons.path("about:blank") == nil, "about has none")
check(icons.path("data:text/html,x") == nil, "data has none")
check(icons.path("https:///x") == nil, "no host")
check(icons.path("https://../") == nil, "a host that climbs")
check(icons.path("https://" .. ("a"):rep(61) .. "/") == nil, "a host too long for a name")
check(icons.path("https://[::1]/") == nil, "a host with colons")
check(icons.path(nil) == nil, "nothing")

local A = "https://example.org/"
check(icons.wanted(A, 100), "one that is not there")
check(not icons.wanted("about:blank", 100), "never one off the web")
check(icons.surface(A) == nil, "none to draw")
files[DIR .. "example.org.png"] = { modified = 1000 }
check(icons.surface(A) == nil, "still none until it is forgotten")
icons.forget(A)
check(icons.surface(A) ~= nil and icons.surface("https://www.example.org/x") ~= nil, "drawn")
check(decoded == 1, "decoded once")
check(rounded == 1, "a square icon's corners rounded")
icons.forget(A)
corner = 0x00ffffff
check(icons.surface(A) ~= nil and rounded == 1, "an icon on a clear ground left as it is")
check(not icons.wanted(A, 1000 + icons.FRESH), "a fresh one")
check(icons.wanted(A, 1001 + icons.FRESH), "an old one")
check(not icons.wanted(A, nil), "an old one without a clock")

files[DIR .. "gone.example.png"] = { modified = 1000 }
check(icons.surface("https://gone.example/") ~= nil, "a second")
check(icons.tidy({ ["example.org"] = true }) == 1, "one let go")
check(files[DIR .. "gone.example.png"] == nil and files[DIR .. "example.org.png"] ~= nil, "the right one")
check(icons.surface("https://gone.example/") == nil, "and not drawn after")

files[DIR .. "gone.example.png"] = {}
icons.look_again()
check(icons.surface("https://gone.example/") ~= nil, "one that came since, looked for again")

-- A favorite in a list of files has its site's icon.
local lent, drew = {}, nil
use = function(path)
  if path:match("siteicons") then return icons end
  if path:match("ui%.lua") then return { lend_picture = function(name, s) lent[name] = s end } end
  return setmetatable({}, { __index = function() return function() end end })
end
local list = assert(loadfile("user/lib/files.lua"))()
local g = { lent = function(_, _, _, w, h, name) drew = name .. " " .. w .. "x" .. h end,
            icon = function(_, _, _, name) drew = name end }

list.icon(g, 0, 0, { name = "E", kind = "file", attrs = { type = "favorite", address = A } }, "/Home/Favorites/E", 32)
check(drew == "siteicon:example.org 32x32" and lent["siteicon:example.org"], "a favorite's file with its icon")
list.icon(g, 0, 0, { name = "F", kind = "file", attrs = { type = "favorite", address = "https://none.example/" } },
          "/Home/Favorites/F", 32)
check(drew == "html.png", "and one without, a web page's")

local ch, colour = icons.letter("https://www.example.org/")
local again, same = icons.letter("http://example.org/x")
check(ch == "E" and again == ch and same == colour, "a host's letter and its one colour")

print(("%s: sites' icons, %d checks"):format(failures == 0 and "PASS" or "FAIL", checks))
if failures > 0 then error("failed") end
