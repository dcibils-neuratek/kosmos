-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The places inside applications the launcher pad finds
-- (`user/lib/launchplaces.lua`): what each application declares, read from
-- its own file as binfs reads it, and Preferences' pages and settings.

package.path = "user/lib/?.lua;" .. package.path
fs = { read = function() return nil end, write = function() return true end }
use = function(path) return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/"))) end

local grid = dofile("user/lib/launchgrid.lua")
local launchplaces = dofile("user/lib/launchplaces.lua")
local settings = dofile("user/lib/settings.lua")

local BIN_CHUNK = 1376                   -- binproto.h
local checks, fails = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then
    fails = fails + 1
    print("  " .. what)
  end
end

local all, apps = launchplaces.of_settings(settings, function() return nil end), {}

for _, path in ipairs(arg) do
  local lines, title, bytes, listed = {}, nil, 0, true

  for line in io.lines(path) do
    if line ~= "" and not line:match("^%-%-") then break end

    title = title or line:match("^%-%- kosmos: name (.-)%s*$")

    if line:match("^%-%- kosmos: section none") then listed = false end

    local said = line:match("^%-%- kosmos: (.*)$")
    local kind = said and said:match("^(%a+) ")

    if kind == "place" or kind == "command" or kind == "words" then
      lines[#lines + 1] = said
      bytes = bytes + #said + 1
    end
  end

  check(bytes <= BIN_CHUNK, path .. " declares more places than a /bin reply holds")

  local own, words = launchplaces.declared(table.concat(lines, "\n"),
                                           { title = title, icon = "app", program = path })
  local wanted = 0

  for _, l in ipairs(lines) do if not l:match("^words") then wanted = wanted + 1 end end

  check(#own == wanted, path .. " declares a place that does not read as `value | Name | words`")
  for _, p in ipairs(own) do all[#all + 1] = p end
  if title and listed then apps[#apps + 1] = { name = title, title = title, program = path, words = words } end
end

for _, p in ipairs(launchplaces.of_system()) do all[#all + 1] = p end

local function best(typed)
  local found, at = grid.search(apps, all, typed)

  return found[at] or { item = {} }, found
end

local function has(found, name, args)
  for _, f in ipairs(found) do
    if f.item.name == name and (not args or f.item.args == args) then return true end
  end
end

for typed, args in pairs({ wallpaper = "wallpaper", wallpap = "wallpaper", ethernet = "ethernet",
                           wifi = "wifi", lock = "lock", vpn = "vpn", scale = "displays --row scale",
                           volume = "sound --row volume" }) do
  local f = best(typed)

  check(f.item.args == args, ("`%s` opens %s %s"):format(typed, tostring(f.item.name), tostring(f.item.args)))
end

local first, found = best("screen")

check(first.item.name == "Screenshot", "`screen` opens " .. tostring(first.item.name))

for _, name in ipairs({ "Remote Screen", "Wallpaper", "Displays", "Resolution", "Scale", "Brightness",
                        "Screen sharing", "Lock Screen" }) do
  check(has(found, name), "`screen` does not find " .. name)
end

check(best("settings").item.title == "Preferences", "`settings` does not open Preferences")

local scales = 0

for _, p in ipairs(all) do if p.name == "Scale" then scales = scales + 1 end end
check(scales == 1, "Scale is listed " .. scales .. " times")

if fails > 0 then
  print(("FAIL: %d of %d checks on the launcher pad's places."):format(fails, checks))
  os.exit(1)
end

print(("PASS: %d checks on the launcher pad's places: %d of them, declared and in Preferences."):format(checks, #all))
