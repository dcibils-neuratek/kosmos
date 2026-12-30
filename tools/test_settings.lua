--  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- The settings list, on this machine.
--
-- `user/lib/settings.lua` is what Preferences draws itself from: every
-- setting the system has, which file it lives in and what kind of thing it
-- is. It is a table and two functions over it, so all of it can be checked
-- here rather than by opening a window and looking.
--
-- **The read-modify-write is the part worth testing hardest.** Two places
-- share `/Home/Preferences/appearance` and two share `/Home/Preferences/tracker`, so a write that
-- rebuilt the file from what one process happened to know would silently
-- drop the other's keys. That is not a crash; it is a setting that comes
-- back wrong an hour later, which is the kind of bug a window test would
-- never see.
--

-- The settings kit, as `use` reaches it in a process.
use = use or function(path) return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/"))) end

package.path = "user/lib/?.lua;" .. package.path

-- `settings.lua` names `fs.read` as its default, and there is no namespace
-- here. Every call below passes its own reader and writer, so the global is
-- only needed for the file to load.
fs = { read = function() return nil end, write = function() return true end }

local settings = dofile("user/lib/settings.lua")

local checks, fails = 0, {}

local function check(ok, why)
  checks = checks + 1
  if not ok then fails[#fails + 1] = why end
end

--
-- Every item names a category that exists, and every category has items.
--
local known = {}

for _, c in ipairs(settings.CATEGORIES) do known[c.id] = true end

for _, it in ipairs(settings.ITEMS) do
  check(known[it.category],
        ("%s/%s names category %q, which is not in CATEGORIES")
        :format(it.group, it.label, tostring(it.category)))
  check(type(it.group) == "string" and it.group ~= "",
        ("an item in %s has no group"):format(it.category))
  check(type(it.kind) == "string",
        ("%s/%s has no kind"):format(it.group, tostring(it.label)))
end

for _, c in ipairs(settings.CATEGORIES) do
  check(not (c.program and #settings.groups(c.id) > 0),
        ("category %q opens a program and also has settings nobody sees"):format(c.id))
  -- File types' rows are the applications' (`filetypes.page`), not ITEMS,
  -- and a category with a program opens it instead of a page.
  check(c.from_applications or c.from_consent or c.program or #settings.groups(c.id) > 0,
        ("category %q has no settings in it, so the sidebar would show an "
         .. "empty page"):format(c.id))
end

--
-- A choice's default is one of its choices. A default that is not on the
-- list is a control that opens showing a value it cannot go back to.
--
for _, it in ipairs(settings.ITEMS) do
  if it.kind == "choice" and it.choices then
    local found = false

    for _, ch in ipairs(it.choices) do
      if ch[1] == it.default then found = true end
    end

    check(found, ("%s/%s defaults to %s, which is not one of its choices")
                 :format(it.group, it.label, tostring(it.default)))
  end
end

--
-- Anything stored names both a file and a key.
--
for _, it in ipairs(settings.ITEMS) do
  if it.file or it.key then
    check(it.file and it.key,
          ("%s/%s names a %s and not the other")
          :format(it.group, it.label, it.file and "file" or "key"))
  end
end

--
-- `groups` keeps the order of ITEMS, and divides by group.
--
local g = settings.groups("appearance")

check(g[1] and g[1].name == "Look",
      "the first group of Appearance is not Look, so groups() lost the order")
check(#g >= 3, "Appearance should have Look, Size and Icons at least")

--
-- get() falls back to the default, and reads what is there.
--
local look = settings.ITEMS[1]

check(settings.get(look, function() return nil end) == "endeavour",
      "a setting with no file on disk did not come back as its default")

check(settings.get(look, function() return { palette = "studio" } end)
      == "studio", "a setting on disk did not come back")

check(settings.get(look, function() return "not a table" end) == "endeavour",
      "a settings file holding something that is not a table was not "
      .. "ignored - a damaged file should read as the default")

--
-- **set() keeps what it did not touch.** The whole reason for read, change,
-- write.
--
local wrote
local file = { palette = "classic", wallpaper = "nebula" }

settings.set(look, "studio",
             function() return file end,
             function(_, t) wrote = t; return true end)

check(wrote and wrote.palette == "studio", "set() did not change the key")
check(wrote and wrote.wallpaper == "nebula",
      "set() dropped `wallpaper`, which another place in the system wrote. "
      .. "Read, change, write - never compose the file from what this "
      .. "process knows")

--
-- The default is stored as nothing, so a place that never chose follows a
-- default that changes. Held on the Scale row: the look is the one row that
-- says otherwise, below.
--
local scale_item

for _, it in ipairs(settings.ITEMS) do
  if it.key == "scale" and it.file == settings.APPEARANCE then
    scale_item = it
    break
  end
end

check(scale_item ~= nil, "there is no Scale setting in /Home/Preferences/appearance")

wrote = nil
settings.set(scale_item, scale_item and scale_item.default,
             function() return { scale = 150 } end,
             function(_, t) wrote = t; return true end)

check(wrote and wrote.scale == nil,
      "setting a value back to the default stored it, so this place would "
      .. "freeze today's default instead of following tomorrow's")

--
-- **Every scale offered is one the window manager takes** (16 December
-- 2026: 125% was offered and refused, and nothing on the screen changed).
--
do
  local source = io.open("user/bin/programs/wm.lua"):read("a")
  local least = tonumber(source:match("LEAST = (%d+)"))
  local most = tonumber(source:match("MOST = (%d+)"))

  check(least and most, "the window manager names no smallest and largest scale")

  for _, it in ipairs(settings.ITEMS) do
    if it.key == "scale" then
      local offered = {}

      for _, c in ipairs(it.choices or {}) do offered[#offered + 1] = c[1] end
      if it.least then offered[#offered + 1], offered[#offered + 2] = it.least, it.most end

      check(#offered > 0, "a row for the scale offers none")

      for _, n in ipairs(offered) do
        check(n >= least and n <= most and n == math.floor(n),
              ("%s offers %d%%, which the window manager refuses"):format(it.category, n))
      end
    end
  end
end

--
-- **The look is written by name even when it is the default** (0.10.148):
-- the file is what a desktop starting up reads, and a machine on Plex says
-- so. It was stored as nothing for a version, and the display harness's
-- Plex phase is what noticed - the Appearance panel had always written it.
--
wrote = nil
settings.set(look, look.default,
             function() return { palette = "studio" } end,
             function(_, t) wrote = t; return true end)

check(wrote and wrote.palette == look.default,
      "choosing the default look stored nothing, so /Home/Preferences/appearance no "
      .. "longer says which look this machine wears")

--
-- **And choosing a look forgets the faces beside it.** A look is a whole,
-- and a restart after choosing one must not bring back faces an older panel
-- wrote into the same file. Everything else in the file stays.
--
wrote = nil
settings.set(look, "endeavour",
             function()
               return { palette = "studio", scale = 125,
                        fonts = { ui = { font = "spleen", px = 16 } } }
             end,
             function(_, t) wrote = t; return true end)

check(wrote and wrote.fonts == nil,
      "choosing a look kept the faces saved beside it, so a restart would "
      .. "put them back over the look")
check(wrote and wrote.scale == 125,
      "choosing a look dropped the scale - `clears` is for stale keys only")

--
-- Choosing the look already in force still clears stale faces, rather than
-- deciding nothing changed and leaving them.
--
wrote = nil
settings.set(look, "studio",
             function()
               return { palette = "studio",
                        fonts = { ui = { font = "spleen", px = 16 } } }
             end,
             function(_, t) wrote = t; return true end)

check(wrote ~= nil and wrote.fonts == nil,
      "choosing the look already in force left stale faces in the file, "
      .. "because the value alone had not changed")

--
-- Two settings may share a file and a key on purpose - Scale is on two
-- pages - and both must be the same item's worth of information.
--
local scales = {}

for _, it in ipairs(settings.ITEMS) do
  if it.file == settings.APPEARANCE and it.key == "scale" and it.label == "Scale" then
    scales[#scales + 1] = it
  end
end

check(#scales == 2, "Scale should appear on both Appearance and Displays")

if #scales == 2 then
  check(scales[1].default == scales[2].default
        and #scales[1].choices == #scales[2].choices,
        "the two Scale rows disagree about their choices or default, so the "
        .. "same setting would look different depending on where it is "
        .. "opened")
end

--
-- **The Theme setting offers every look that ships, and no other.**
--
-- Two lists of the same thing in two files, which is a list that drifts -
-- and it did, the day it was written: Endeavour went into `themes.lua` and
-- not into `settings.lua`, so Preferences showed four looks by name and the
-- fifth as the raw word `endeavour`. Nothing was broken; it just looked
-- like somebody had not finished.
--
-- The looks are files on the machine, `/Kosmos/Themes/<Name>.theme`, which
-- `themes.lua` reads with `fs.read`; here they are the tree's.
fs = fs or { read = function(path)
  local f = io.open((path:gsub("^/Kosmos/Themes/", "user/themes/")), "rb")

  if not f then return nil end

  local text = f:read("a")
  f:close()
  return text
end }

local themes = dofile("user/lib/themes.lua")
local theme_item

for _, it in ipairs(settings.ITEMS) do
  if it.label == "Theme" then theme_item = it end
end

check(theme_item ~= nil, "there is no Theme setting at all")

if theme_item then
  local offered = {}

  for _, c in ipairs(theme_item.choices or {}) do offered[c[1]] = c[2] end

  for _, name in ipairs(themes.order) do
    check(offered[name] ~= nil,
          ("the look %q ships and Preferences does not offer it, so it "
           .. "would show as its own raw name"):format(name))
  end

  check(#(theme_item.choices or {}) == #themes.order,
        ("Preferences offers %d looks and %d ship")
        :format(#(theme_item.choices or {}), #themes.order))

  --
  -- **The default is the first look, in both files.** The window manager
  -- wears `themes.order[1]` on a machine that chose nothing; Preferences'
  -- row has a `default` of its own. Two statements of one fact, held
  -- together here since the default moved from Plex to Endeavour (0.10.149).
  --
  check(theme_item.default == themes.order[1],
        ("Preferences' look defaults to %q and the desktop wears %q")
        :format(tostring(theme_item.default), tostring(themes.order[1])))
end

-- Preferences' Automation page: a group for each program, a switch for each
-- application, and turning one off leaves the others as they were.
do
  local file = { allowed = {
    { driver = "automations", driver_name = "Automations", app = "a", app_name = "Mail", on = true },
    { driver = "/Home/x.lua", driver_name = "x", app = "a", app_name = "Mail", on = false },
    { driver = "automations", driver_name = "Automations", app = "b", app_name = "Groove", on = true } } }
  local read = function() return file end
  local write = function(_, t) file = t return true end
  local groups = settings.drivers(read, write)

  check(#groups == 2 and groups[1].name == "Automations may use" and #groups[1].items == 2
        and groups[2].items[1].note == "Not allowed", "the automation page's groups")
  groups[1].items[1].set(false)
  check(groups[1].items[1].get() == false and groups[1].items[2].get() == true
        and file.allowed[2].on == false, "one permission taken back changed another")
  file = {}
  check(settings.drivers(read, write)[1].items[1].kind == "value", "the automation page with nothing asked")
end

--
-- **Each application that has said something** (`settings.notifiers`,
-- Preferences' Notifications): newest first, one row a sender, noted with
-- the last thing it said, on until turned off - and turning one off or on
-- again keeps what else the file holds, Do Not Disturb and the others off.
--
do
  -- A file, so a copy each way: what was not written was not kept.
  local function copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = copy(v) end
    return out
  end

  local stored = { dnd = true, off = { ["/a/old.lua"] = true } }
  local file = stored
  local function read() return copy(stored) end
  local function write(_, t) stored = copy(t) file = stored return true end
  local entries = {
    { from = "/a/groove.lua", name = "groove", title = "First" },
    { from = "/a/cafesa3d.lua", name = "cafesa3d", title = "Render finished" },
    { from = "/a/groove.lua", name = "groove", title = "Second" },
  }
  local g = settings.notifiers(entries, function(e) return e.name end,
                               function(e) return e.from end, read, write)

  check(g.name == "Applications" and #g.items == 2,
        ("two senders made %d rows"):format(#g.items))
  check(g.items[1].label == "groove" and g.items[1].note == "Last: Second"
        and g.items[2].label == "cafesa3d",
        "the applications were not newest first, each with the last it said")
  check(settings.get(g.items[1], read) == true, "an application nobody turned off was off")

  settings.set(g.items[2], false)
  check(type(file.off) == "table" and file.off["/a/cafesa3d.lua"] == true
        and file.off["/a/old.lua"] == true and file.dnd == true,
        "turning one application off lost what the file held")
  check(settings.get(g.items[2], read) == false, "an application turned off read as on")

  settings.set(g.items[2], true)
  check(file.off["/a/cafesa3d.lua"] == nil and file.off["/a/old.lua"] == true,
        "turning one back on did not take it out of the list, or took another")

  check(#settings.notifiers({}, nil, nil, read, write).items == 0,
        "nobody having said anything made rows")
end

-- The pointer's rest before focus follows: Diego's seven, 8 October -
-- "0ms, 100ms, 250ms, 500ms, 1 sec, 1.5 seconds, 2 seconds".
do
  local got = {}

  for _, it in ipairs(settings.ITEMS) do
    if it.key == "focus_delay_ms" then
      for _, c in ipairs(it.choices or {}) do got[#got + 1] = tostring(c[1]) end
    end
  end

  check(table.concat(got, ",") == "0,100,250,500,1000,1500,2000",
        "focus follows the pointer after " .. table.concat(got, ",") .. " ms, not Diego's seven")
end

-- The dock's Alignment is offered only at the whole width
-- (`docs/dockposition.html`): left out while the dock floats, there when it
-- is the whole width, and every row with no `read` at all; and its Style is
-- what brings it.
do
  local function rows(dock_is)
    local read = dock_is and function() return { dock = dock_is } end or nil
    local out = {}

    for _, g in ipairs(settings.groups("appearance", read)) do
      for _, it in ipairs(g.items) do out[it.key or ""] = true end
    end

    return out
  end

  check(not rows("floating").dock_align, "the dock's Alignment was offered while it floats")
  check(rows("whole").dock_align, "the dock's Alignment was not offered at the whole width")
  check(rows(nil).dock_align and rows("floating").dock_edge,
        "a row was left out with no read, or the Edge with one")

  local style

  for _, it in ipairs(settings.ITEMS) do
    if it.key == "dock" and it.category == "appearance" then style = it end
  end

  check(style and settings.governs(style), "the dock's Style does not bring its Alignment in and out")
end

-- The one bar (`docs/dockposition.html`, *One bar and no strip*): a third
-- choice of Bar; its Alignment offered whatever the dock's Style, and the
-- Style, Size and Magnification not offered for it - it is always the
-- whole length, its size its own, its icons never grown - and the Bar
-- what brings them in and out.
do
  local function rows(file)
    local out = {}

    for _, g in ipairs(settings.groups("appearance", function() return file end)) do
      for _, it in ipairs(g.items) do out[it.key or ""] = true end
    end

    return out
  end

  local bar

  for _, it in ipairs(settings.ITEMS) do
    if it.key == "bar" and it.category == "appearance" then bar = it end
  end

  local one = false

  for _, c in ipairs(bar and bar.choices or {}) do
    if c[1] == "one" and c[2] == "One bar" then one = true end
  end

  check(one, "Appearance's Bar has no One bar")

  local o = rows({ bar = "one", dock = "floating" })

  check(o.dock_align and o.dock_edge, "the one bar was not offered its Icons and its Edge")
  check(not o.dock and not o.dock_size and not o.dock_magnify,
        "the one bar was offered the dock's Style, Size or Magnification")

  local d = rows({ bar = "dock", dock = "floating" })

  check(d.dock and d.dock_size and d.dock_magnify and not d.dock_align,
        "the dock lost its Style, Size or Magnification, or floating was offered an Alignment")
  check(bar and settings.governs(bar), "the Bar does not bring the dock's rows in and out")
end

if #fails > 0 then
  print(("FAIL: %d of %d checks on the settings list:"):format(#fails, checks))
  for _, f in ipairs(fails) do print("  " .. f) end
  os.exit(1)
end

print(("PASS: %d checks on the settings list, on this machine (every item "
       .. "in a category that exists, every choice's default on its own "
       .. "list, and a write that keeps what another program put in the "
       .. "file)."):format(checks))
