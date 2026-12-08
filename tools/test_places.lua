-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Tracker's shortcut places, checked on this computer with no machine booted.
--
-- `user/lib/places.lua` decides what a place remembers and how it is found
-- again, and the decision that matters is one a person would only notice
-- after it went wrong: that a shortcut opens *its own* drive after a replug,
-- whatever that drive is called now and whatever else is plugged in.
--
--   build/host/lua tools/test_places.lua

package.path = "user/lib/?.lua;" .. package.path

local places = dofile("user/lib/places.lua")

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

--
-- What `fs.volumes("/Drives")` answers, trimmed to the fields a place reads.
-- The unit is there on purpose: it changes between these tables, as it does
-- on every replug, and nothing may depend on it.
--
local plugged = {
  { name = "PHOTOS", id = "fat:1A2B-3C4D", unit = 0, partition = 0 },
  { name = "BACKUP", id = "fat:0BAD-CAFE", unit = 0, partition = 1 },
  { name = "KOSMOS HOME", id = nil, unit = 1, partition = 0 },
}

--------------------------------------------------------------------------
-- Making a place.
--------------------------------------------------------------------------

local a, why = places.from_path("/Drives/PHOTOS/Italy", plugged)

check(a and a.kind == "place" and a.volume == "fat:1A2B-3C4D"
      and a.within == "/Italy" and a.volume_name == "PHOTOS" and not a.path,
      "a folder on a drive remembers the volume's identity and the path in it: "
      .. tostring(why))

local root = places.from_path("/Drives/PHOTOS", plugged)

check(root and root.within == "/", "a volume itself is its root, `/`")

local slashed = places.from_path("/Drives/PHOTOS/Italy/", plugged)

check(slashed and slashed.within == "/Italy",
      "a trailing slash is not part of the place")

local home = places.from_path("/Home/Music", plugged)

check(home and home.path == "/Home/Music" and not home.volume,
      "a folder not on a drive is remembered by its path")

local none, none_why = places.from_path("/Drives/KOSMOS HOME/notes", plugged)

check(none == nil and tostring(none_why):find("nothing to know it by"),
      "a volume with no identity is refused, not remembered by its name")

local gone, gone_why = places.from_path("/Drives/ELSEWHERE/x", plugged)

check(gone == nil and tostring(gone_why):find("not plugged in"),
      "a volume that is not there cannot be made a place")

check(places.suggest("/Drives/PHOTOS") == "PHOTOS"
      and places.suggest("/Drives/PHOTOS/Italy") == "Italy"
      and places.suggest("/Home/Music/") == "Music",
      "the offered name is the folder's, or the volume's at its root")

--------------------------------------------------------------------------
-- Finding it again - the part that is the whole point.
--------------------------------------------------------------------------

local now, called = places.resolve(a, plugged)

check(now == "/Drives/PHOTOS/Italy" and called == "PHOTOS",
      "a place resolves to its folder while its drive is plugged in")

check(places.resolve(root, plugged) == "/Drives/PHOTOS",
      "a place that is a whole volume resolves to the volume")

--
-- **Replugged: a new unit, and a new name** because another `PHOTOS` arrived
-- first. The shortcut follows the volume, not the name.
--
local replugged = {
  { name = "PHOTOS", id = "fat:9999-0000", unit = 5, partition = 0 },
  { name = "PHOTOS 2", id = "fat:1A2B-3C4D", unit = 6, partition = 0 },
}

now, called = places.resolve(a, replugged)

check(now == "/Drives/PHOTOS 2/Italy" and called == "PHOTOS 2",
      "after a replug under another name and unit, it finds its own volume: "
      .. tostring(now))

--
-- **The case that separates identity from name.** The real stick is away and
-- a *different* stick called `PHOTOS` is plugged in. Keyed on the name, the
-- shortcut would silently open somebody else's drive.
--
local imposter = {
  { name = "PHOTOS", id = "fat:5555-6666", unit = 2, partition = 0 },
}

now, why = places.resolve(a, imposter)

check(now == nil and why == "unplugged",
      "another drive with the same name is not this place's drive: "
      .. tostring(now))

now, why = places.resolve(a, {})

check(now == nil and why == "unplugged", "nothing plugged in is unplugged")

check(places.resolve(home, {}) == "/Home/Music",
      "a place not on a drive is always there")

check(places.resolve({ kind = "note" }, plugged) == nil,
      "something that is not a place resolves to nothing")

--------------------------------------------------------------------------
-- Reading `/Home/Places`.
--------------------------------------------------------------------------

local tree = {
  ["/Home/Places/myPhotos"] = { kind = "place", volume = "fat:1A2B-3C4D",
                                within = "/Italy", volume_name = "PHOTOS" },
  ["/Home/Places/Backup"]   = { kind = "place", volume = "fat:0BAD-CAFE",
                                within = "/" },
  ["/Home/Places/Music"]    = { kind = "place", path = "/Home/Music" },
  ["/Home/Places/readme"]   = { kind = "file" },
}

local store = {
  list = function(path)
    local names = {}

    for full in pairs(tree) do
      local rest = full:match("^" .. path:gsub("%-", "%%-") .. "/([^/]+)$")

      if rest then names[#names + 1] = rest end
    end

    table.sort(names)
    return names
  end,
  getattr = function(path) return tree[path] end,
}

local list = places.read(store)
local order = {}

for i, p in ipairs(list) do order[i] = p.name end

check(table.concat(order, ",") == "Backup,Music,myPhotos",
      "only places are listed, sorted without regard to case: "
      .. table.concat(order, ","))

check(list[3] and list[3].file == "/Home/Places/myPhotos"
      and list[3].attrs.within == "/Italy",
      "each place carries its file and what it points at")

check(#places.read({ list = function() return nil end,
                     getattr = function() return nil end }) == 0,
      "no `/Home/Places` yet is no places, not an error")

--------------------------------------------------------------------------
-- Pinned in an order, and found again (`roadmap.md` 6za).
--------------------------------------------------------------------------

local pinned = {
  ["/Home/Places/zeta"] = { kind = "place", path = "/Home/zeta", order = 1 },
  ["/Home/Places/Alpha"] = { kind = "place", path = "/Home/Alpha", order = 3 },
  ["/Home/Places/mid"] = { kind = "place", path = "/Home/roms", order = 2 },
  ["/Home/Places/old"] = { kind = "place", path = "/Home/old" },
  ["/Home/Places/usb"] = { kind = "place", volume = "fat:1A2B-3C4D",
                           within = "/Italy", volume_name = "PHOTOS" },
}

local pinstore = {
  list = function(dir)
    local out = {}

    for p in pairs(pinned) do
      local name = p:match("^" .. dir .. "/([^/]+)$")

      if name then out[#out + 1] = name end
    end

    table.sort(out)
    return out
  end,
  getattr = function(path) return pinned[path] end,
}

local pins = places.read(pinstore)
local pin_order = {}

for i, p in ipairs(pins) do pin_order[i] = p.name end

check(table.concat(pin_order, ",") == "old,usb,zeta,mid,Alpha",
      "places made before there was an order first, by name; then in the "
      .. "order pinned, whatever their names: " .. table.concat(pin_order, ","))

check(places.next_order(pins) == 4 and places.next_order({}) == 1,
      "the next place is given one past the highest order, and the first 1")

check(places.find(pins, "/home/ROMS/") and places.find(pins, "/Home/roms").name == "mid",
      "a folder is found as a place by where the place leads, in any case")

check(places.find(pins, "/Drives/PHOTOS/Italy", plugged)
      and not places.find(pins, "/Drives/PHOTOS/Italy", {}),
      "a place on a drive is found while its drive is plugged in, and not after")

check(places.find(pins, "/Home/rom") == nil,
      "a folder that is not a place is not found as one")

--------------------------------------------------------------------------
-- Where there are no files (`roadmap.md` 6zb): Tracker is for files.
--------------------------------------------------------------------------

check(not places.holds_files("/Running") and not places.holds_files("/running")
      and not places.holds_files("/Devices/cpu"),
      "/Running and /Devices hold no files, in any case and below")

check(places.holds_files("/Home") and places.holds_files("/Kosmos/Apps")
      and places.holds_files("/Drives") and places.holds_files("/Temporary")
      and places.holds_files("/RunningShoes"),
      "every other root holds files - and a name that only begins like one")

-- A share is a folder (`docs/sharing.md` N3): `/Network` and what is under
-- it - its servers, their shares - hold files.
check(places.holds_files("/Network") and places.holds_files("/network")
      and places.holds_files("/Network/MACPEER/Projects/many"),
      "/Network holds files: its servers' shares, in any case and below")

local root = {}

for _, n in ipairs({ "Devices", "Drives", "Home", "Kosmos", "Network",
                     "Running", "Temporary" }) do
  root[#root + 1] = { name = n, kind = "directory" }
end

local seen = {}

for _, e in ipairs(places.files_only("/", root)) do seen[#seen + 1] = e.name end

check(table.concat(seen, ",") == "Drives,Home,Kosmos,Network,Temporary",
      "the root as a window for people lists it: " .. table.concat(seen, ","))

local inside = { { name = "Running" }, { name = "cpu" } }

check(#places.files_only("/Home", inside) == 2,
      "a folder that is not the root is listed whole, a Running in it too")

--
-- The places a person keeps (`roadmap.md` 6w): the five, in the drawing's
-- order, each a folder in /Home with its own picture.
--
local names, paths = {}, true

for _, p in ipairs(places.STANDARD) do
  names[#names + 1] = p.name
  paths = paths and p.path == "/Home/" .. p.name and type(p.icon) == "string"
end

check(table.concat(names, ",") == "Documents,Downloads,Photos,Wallpapers,Movies,Captures,Music"
      and paths,
      "the places a person keeps are not Documents, Downloads, Photos, Wallpapers, Movies, "
      .. "Captures and Music, each a folder in /Home with a picture: "
      .. table.concat(names, ","))

--------------------------------------------------------------------------
-- The sidebar's rows (`sidebar.lua`, `docs/openpanel.md` O2): Tracker's
-- and the Open and Save panel's, from one function.
--------------------------------------------------------------------------

do
  local disk = {
    ["/Home/Places"] = { "MyPhotos", "Old" },
  }
  local attrs = {
    ["/Home/Places/MyPhotos"] = { kind = "place", volume = "fat:1A2B-3C4D", within = "/Italy",
                                  volume_name = "PHOTOS", order = 1 },
    ["/Home/Places/Old"] = { kind = "place", volume = "fat:DEAD-BEEF", within = "/",
                             volume_name = "GONE", order = 2 },
  }
  local asked = 0

  local saved_fs, saved_use, saved_sys = fs, use, sys

  sys = { boot = function() return nil end }

  fs = {
    list = function(dir) return disk[dir] end,
    getattr = function(path)
      if attrs[path] then return attrs[path] end
      -- Every standard place exists but Movies.
      if path:match("^/Home/") and path ~= "/Home/Movies" then return { kind = "directory" } end
      return nil
    end,
    volumes = function() asked = asked + 1 return plugged end,
  }

  function use(path)
    return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
  end

  local sidebar = dofile("user/lib/sidebar.lua")
  local side = sidebar.new{ network = function()
    return { { heading = true, id = "#network", name = "Network" },
             { id = "/Network/MAC", name = "MAC", path = "/Network/MAC", server = {} } }
  end }

  local items, by = side.items()
  local words = {}

  for _, it in ipairs(items) do words[#words + 1] = it.gap and "|" or it.name end

  local said = table.concat(words, ",")

  check(said == "Home,Desktop,Documents,Downloads,Photos,Wallpapers,Captures,Music,"
               .. "MyPhotos,Old,Trash,|,PHOTOS,BACKUP,KOSMOS HOME,|,Network,MAC",
        "the rows in the drawing's order, a missing place left out, the drives and the "
        .. "network after a rule: " .. said)

  check(by["/Drives/PHOTOS/Italy"] and by["/Drives/PHOTOS/Italy"].name == "MyPhotos",
        "a place on a plugged drive goes to its folder there")

  check(by["#Old"] and by["#Old"].quiet and not by["#Old"].path,
        "a place whose drive is away stays, quiet and going nowhere")

  check(asked == 1, "the drives asked once for the places and the drive rows together: " .. asked)

  side.items()
  check(asked == 1, "and not again until a refresh")
  side.refresh()
  side.items()
  check(asked == 2, "a refresh asks again")

  check(side.chosen(by, "/Home/Desktop") == "/Home/Desktop", "a folder that is a row is that row")
  check(side.chosen(by, "/Home/Desktop/inner") == nil, "a folder inside one marks nothing")
  check(side.chosen(by, "/Network/MAC") == "/Network/MAC", "a server's folder marks its row")

  fs, use, sys = saved_fs, saved_use, saved_sys
end

if failed == 0 then
  print(("PASS: %d checks on Tracker's shortcut places - made, named, and "
         .. "found again by what their volume is, on this machine; and the "
         .. "root without the names that hold no files."):format(checks))
else
  print(("FAIL: %d of %d checks"):format(failed, checks))
  os.exit(1)
end
