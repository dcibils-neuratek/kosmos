-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Deskbar's menu, read off the disk.
--
-- A folder per section, each holding launchers, and a folder inside one of
-- those is a submenu. This turns that into the shape the menu draws, and it
-- is the whole of the rule: **a thing appears in the menu because a
-- launcher file exists.** Nothing here invents an item, so there is no path
-- by which a program with no launcher can appear.
--
-- **Two such trees, merged** (`roadmap.md` 6zd): `/Kosmos/Deskbar`, the menu
-- as it ships - laid out from each application's header by the store that
-- serves them, so it cannot go stale - and `/Home/Deskbar`, holding only
-- what the person made. A section in both is one submenu; an item in both
-- is the person's; and a note of theirs, `kind = "hidden"`, under an item's
-- name takes the shipped one out (`menu.merge`).
--
-- Here rather than in `deskbar.lua` for `iconlayout.lua`'s reason, which is
-- the same reason: it is the part with the decisions in it - what counts,
-- what order things come in, how deep a folder may go - and a decision is
-- worth testing on the build machine, where a test costs no boot. The
-- Deskbar is then the part that draws, which is the part a test could not
-- have checked anyway.
--
-- `store` is anything answering `list(path)` and `getattr(path)`. In the
-- Deskbar that is `fs`; in `tools/test_deskbarmenu.lua` it is a table. The
-- indirection exists for the test and is one line in the caller.

local menu = {}

--
-- **What a row says, and the order rows come in**: an application's name
-- for a person when it declares one (`kosmos: name`, `title` here), else
-- the launcher's own name - and sorted by what is shown, ignoring case, so
-- This Machine sits under T rather than where `machine` would.
--
function menu.shown(item)
  return tostring(item.title or item.name or "")
end

local function by_shown(a, b)
  local x, y = menu.shown(a):lower(), menu.shown(b):lower()

  if x ~= y then return x < y end

  return tostring(a.name) < tostring(b.name)
end

--
-- One folder's rows: its subfolders, then its launchers, each sorted.
--
-- **Submenus first**, which is what the Deskbar did when sections lived in
-- program headers and the reason has not changed: a submenu is a heavier
-- thing to open than an item is to click, so the few that need one should
-- not be hunted for among the many that do not.
--
-- **Only `kind == "launcher"` counts.** Anything else somebody keeps in
-- these folders - a note, a picture, a folder of their own - is their
-- business, and a menu that listed it would be guessing at what they meant.
--
-- `depth` is a guard rather than a feature. A directory tree can contain a
-- cycle the moment anything can link, and a menu that recurses for ever is
-- a desktop that does not come up; twelve is far past any menu worth
-- having.
--
-- `exists`, when given, answers whether a launcher's program is still
-- there: a launcher to a program the system no longer has is not shown. It
-- was - Appearance's, on every machine seeded before it folded into
-- Preferences (`roadmap.md` 5zp) - and it opened nothing. The file stays;
-- it is the person's, and a program can come back.
--
function menu.read(store, path, depth, exists)
  depth = depth or 12

  local folders, launchers = {}, {}

  for _, name in ipairs(store.list(path) or {}) do
    local full = path .. "/" .. name
    local attrs = store.getattr(full) or {}

    if attrs.kind == "directory" then
      if depth > 0 then folders[#folders + 1] = { name = name, path = full } end
    elseif attrs.kind == "launcher"
           and (not exists or exists(tostring(attrs.program or ""))) then
      launchers[#launchers + 1] = {
        name = name,
        path = full,
        program = tostring(attrs.program or ""),
        args = tostring(attrs.args or ""),
        icon = attrs.icon,
        title = attrs.title,
        -- A page's own line (`kosmos: about`), which Welcome shows; nil
        -- for an application's launcher, whose words are the application's.
        about = attrs.about,
      }
    elseif attrs.kind == "hidden" then
      -- A person's note that a shipped item is not wanted: it takes that
      -- item out in `menu.merge`, and is never a row itself.
      launchers[#launchers + 1] = { name = name, path = full, hidden = true }
    end
  end

  table.sort(folders, by_shown)
  table.sort(launchers, by_shown)

  local items = {}

  for _, folder in ipairs(folders) do
    items[#items + 1] = {
      name = folder.name,
      path = folder.path,
      folder = true,
      items = menu.read(store, folder.path, depth - 1, exists),
    }
  end

  for _, one in ipairs(launchers) do items[#items + 1] = one end

  return items
end

--
-- The sections: every folder directly under the root, in the only order a
-- directory has, which is its own.
--
-- The four used to be named in `deskbar.lua` in a chosen order -
-- applications, system, preferences, demos. A folder cannot express that,
-- and the trade was taken deliberately: a name somebody can change is worth
-- more than an order they cannot see. **Diego took it back on 3 October
-- 2026** - "i want my order" - when the menu became five folders:
-- `merge_sections` puts the nine in `SECTION_ORDER` first, and only a
-- person's own folders still follow their names.
--
-- A file directly under the root is not a section. A launcher belongs in
-- one, and one loose in the root has nowhere to appear - so it does not,
-- rather than appearing in a section it was never put in.
--
function menu.sections(store, root, exists)
  local names = {}

  for _, name in ipairs(store.list(root) or {}) do
    local attrs = store.getattr(root .. "/" .. name) or {}

    if attrs.kind == "directory" then names[#names + 1] = name end
  end

  table.sort(names)

  local out = {}

  for _, name in ipairs(names) do
    out[#out + 1] = {
      name = name,
      path = root .. "/" .. name,
      items = menu.read(store, root .. "/" .. name, nil, exists),
    }
  end

  return out
end

--
-- **The two trees as one**: `shipped` and `home` are one folder's rows each,
-- as `menu.read` gives them, and what comes back is the rows the menu
-- shows.
--
-- By name, whatever its case, since a person who writes `quake` means
-- Quake: an item only in one is itself; a folder in both is one folder,
-- merged the same way; anything else in both is the person's - changed by
-- them, so theirs wins; and a person's hidden note takes the shipped item
-- of its name out and shows nothing. In `read`'s order: submenus first,
-- then launchers, each by name.
--
local function in_order(items)
  local folders, launchers = {}, {}

  for _, item in ipairs(items) do
    if item.folder then folders[#folders + 1] = item
    else launchers[#launchers + 1] = item end
  end

  table.sort(folders, by_shown)
  table.sort(launchers, by_shown)

  for _, one in ipairs(launchers) do folders[#folders + 1] = one end

  return folders
end

function menu.merge(shipped, home)
  local mine, taken, out = {}, {}, {}

  for _, item in ipairs(home or {}) do mine[item.name:lower()] = item end

  for _, item in ipairs(shipped or {}) do
    local theirs = mine[item.name:lower()]

    if not theirs then
      out[#out + 1] = item
    else
      taken[theirs] = true

      if theirs.hidden then
        -- Taken out by the person, and the note is not a row.
      elseif theirs.folder and item.folder then
        out[#out + 1] = { name = theirs.name, path = theirs.path,
                          folder = true,
                          items = menu.merge(item.items, theirs.items) }
      else
        out[#out + 1] = theirs
      end
    end
  end

  for _, item in ipairs(home or {}) do
    if not taken[item] and not item.hidden then
      if item.folder then
        -- A folder only the person has can still hold notes, which are
        -- never rows.
        out[#out + 1] = { name = item.name, path = item.path, folder = true,
                          items = menu.merge(nil, item.items) }
      else
        out[#out + 1] = item
      end
    end
  end

  return in_order(out)
end

--
-- One item filed under the section a header says - `applications`, or
-- `applications/Games` for a submenu - into `by` and `order`, the sections
-- made so far.
--
local function file_under(by, order, said, item)
  if said:lower() == "none" or said == "" then return end

  local where, group = said:match("^([^/]+)/(.+)$")

  where = where or said

  local name = where:sub(1, 1):upper() .. where:sub(2)
  local section = by[name]

  if not section then
    section = { name = name, items = {} }
    by[name] = section
    order[#order + 1] = section
  end

  local into = section.items

  if group then
    local sub = nil

    for _, it in ipairs(section.items) do
      if it.folder and it.name == group then sub = it end
    end

    if not sub then
      sub = { name = group, folder = true, items = {} }
      section.items[#section.items + 1] = sub
    end

    into = sub.items
  end

  into[#into + 1] = item
end

--
-- **The applications installed in `/Home/Apps`** (`docs/elf.md` step 5), as
-- sections to merge with the menu that ships: each filed by its header's
-- `section` - Doom under Applications - as `binfs` files the shipped
-- ones, the first letter a capital and a group after a slash a submenu,
-- and named by its folder. "The Deskbar lists the folders in /Home/Apps, so there is
-- nothing to unregister": deleting the folder takes it out of the menu.
--
-- `apps` is `filetypes.installed`'s list; `declared` is
-- `filetypes.declared`, so this reads nothing itself.
--
-- `stale`, when given, answers whether an application's copy was made for
-- another Kosmos - its folder's manifest names other protocols - and such
-- an item is marked `install = "stale"`: an amber arrow, and a click that
-- brings this build's (`docs/packages.md` P6).
--
function menu.installed(apps, declared, stale)
  local by, order = {}, {}

  for _, app in ipairs(apps or {}) do
    file_under(by, order, declared(app.source, "section") or "applications",
               { name = app.folder, program = app.program, args = "",
                 icon = declared(app.source, "icon"),
                 title = declared(app.source, "name"),
                 install = (stale and stale(app)) and "stale" or nil })
  end

  return order
end

--
-- **What the package server offers and this machine does not have**
-- (`docs/packages.md` P6; Diego, 27 November 2026: "so i might have the
-- jetski icon but its not really installed"): as sections to merge under the
-- installed ones, each item marked `install = "offered"` - a blue arrow -
-- with how much a click brings, dependencies and all, as its `hint`. `apps`
-- is `packages.offered_apps`'s list; an installed copy of the same name,
-- merged above it, takes its place.
--
local function size_of(bytes)
  local mb = (bytes or 0) / (1024 * 1024)

  if mb >= 10 then return ("%d MB"):format(math.floor(mb + 0.5)) end
  if mb >= 1 then return ("%.1f MB"):format(mb) end

  return ("%d KB"):format(math.max(1, (bytes or 0) // 1024))
end

menu.size_of = size_of

function menu.offered(apps)
  local by, order = {}, {}

  for _, app in ipairs(apps or {}) do
    file_under(by, order, app.section or "applications",
               { name = app.folder, program = app.program, args = "",
                 icon = (app.icon ~= "" and app.icon) or nil,
                 title = app.title, install = "offered",
                 hint = size_of(app.bytes), package = app.name })
  end

  return order
end

-- The same for the sections, which are the two roots' folders.
--
-- **The order the sections come in: Diego's** (3 October 2026, "i want my
-- order"), what the machine is for first (`docs/apps-review.md`): nine
-- from 1 December, and seven since 2 December, when Media and Graphics &
-- 3D became one and Preferences went into System (Diego: "so all system
-- related things are under 1 category", "media & graphics should be 1
-- category as well"): Media & Graphics, Work, Internet, Games, Demos,
-- Development, System, and any folder a person made after them, A to Z -
-- Applications among them, where a program that names no section is
-- still filed. `menu.sections` says why the order was a folder's name
-- until October, and what changed.
--
menu.SECTION_ORDER = { "Media & Graphics", "Work", "Internet", "Games", "Demos",
                       "Development", "System" }

local section_rank = {}

for i, name in ipairs(menu.SECTION_ORDER) do section_rank[name:lower()] = i end

function menu.merge_sections(shipped, home)
  local function as_folders(sections)
    local out = {}

    for i, s in ipairs(sections or {}) do
      out[i] = { name = s.name, path = s.path, folder = true, items = s.items }
    end

    return out
  end

  local out = {}

  for _, f in ipairs(menu.merge(as_folders(shipped), as_folders(home))) do
    out[#out + 1] = { name = f.name, path = f.path, items = f.items }
  end

  table.sort(out, function(a, b)
    local x = section_rank[a.name:lower()] or #menu.SECTION_ORDER + 1
    local y = section_rank[b.name:lower()] or #menu.SECTION_ORDER + 1

    if x ~= y then return x < y end

    return a.name:lower() < b.name:lower()
  end)

  return out
end

--
-- The short name of the application a launcher starts - `/Kosmos/Apps/
-- doom.lua`, `/bin/doom.lua` from before 27 September, and `doom`, the
-- three ways a launcher has recorded one - or nil for anything else.
--
local function short_of(program)
  local short = program:match("^/[Kk][Oo][Ss][Mm][Oo][Ss]/[Aa][Pp][Pp][Ss]/([^/]+)%.lua$")
                or program:match("^/[Bb][Ii][Nn]/([^/]+)%.lua$")

  if not short and program ~= "" and not program:find("/", 1, true) then
    short = (program:gsub("%.lua$", ""))
  end

  return short
end

--------------------------------------------------------------------------
-- **The menu as the Deskbar shows it, for whoever shows it** (`roadmap.md`,
-- *One kit, one door*): the Deskbar's menu, and the launcher pad's grid and
-- list, which are the same applications laid out another way.
--
-- The launcher pad read the three layers itself and without the Deskbar's
-- check, so a person's launcher to an application the system no longer has
-- - Appearance's, from before it folded into Preferences - was a tile there
-- that opened nothing, while the Deskbar beside it had taken it out.
--------------------------------------------------------------------------

-- The two roots: the menu as it ships, and the person's own.
menu.SHIPPED = "/Kosmos/Deskbar"
menu.HOME = "/Home/Deskbar"

--
-- **What `/Kosmos/Apps` can start**, by short name - each application's
-- attributes, as the store gives them. Not the Deskbar, which is not
-- something you start, and not `section none`: a window something else
-- opens with a file in it - Info - which has nothing to show opened on its
-- own from a menu.
--
--
-- **Hidden in a release** (`docs/release1.md`, question 14): Sandboxes and
-- Linux, which no x86-64 suite runs and QEMU cannot run at all, and
-- Automations until its consent step (A5) is built. A release is started
-- with `opt/kosmos/release=1` - the stick's words when built with
-- `RELEASE=1`, and the QEMU release's scripts - and they leave every menu
-- and the launcher pad. They stay on the disk and start by name.
--
menu.RELEASE_HIDDEN = { sandboxes = true, linux = true, automations = true }

function menu.release()
  local said = sys and sys.boot and sys.boot("opt/kosmos/release") or nil

  return said ~= nil and said ~= "" and said ~= "0"
end

function menu.programs(store, root)
  local out = {}
  local release = menu.release()

  root = root or "/Kosmos/Apps"

  for _, file in ipairs(store.list(root) or {}) do
    local attrs = store.getattr(root .. "/" .. file)

    if attrs and attrs.kind == "application" then
      local short = file:gsub("%.lua$", "")

      if short ~= "deskbar" and attrs.section ~= "none"
         and not (release and menu.RELEASE_HIDDEN[short]) then
        out[short] = attrs
      end
    end
  end

  return out
end

--
-- **Whether a launcher's program is still there**, as `menu.read`'s
-- `exists` asks it: a launcher to one of `/Kosmos/Apps`'s, by any of the
-- three names `short_of` reads, is shown when `programs` has it; a launcher
-- that names no program at all is not; and a path anywhere else is
-- somebody's own, and trusted.
--
-- `resolve`, when given, is `fs.program`: a launcher a person kept to a
-- window System Monitor replaced - their `procs` - still opens its page
-- (`ns.program`; `docs/sysmonitor.md` S9), so it is still shown.
--
function menu.present(programs, resolve)
  return function(program)
    if program == "" then return false end

    local short = short_of(program)

    if short and programs[short] == nil and resolve then
      local _, page = resolve(short)

      if page then return true end
    end

    if short then return programs[short] ~= nil end

    return true
  end
end

--
-- **Three layers** (four, below): the menu that ships, the applications installed in
-- `/Home/Apps` (`docs/elf.md` step 5) beside it - `installed` is
-- `menu.installed`'s sections - and the person's own on top; each launcher
-- shown only while `exists` says its program is there.
--
-- **And a fourth, beneath the installed ones**: `offered`, when given, is
-- `menu.offered`'s sections - an application the package server has and
-- this machine does not, so an installed copy of the same name is shown
-- rather than it.
--
function menu.layers(store, installed, exists, offered)
  local shipped = menu.sections(store, menu.SHIPPED, exists)

  if offered then shipped = menu.merge_sections(shipped, offered) end

  return menu.merge_sections(menu.merge_sections(shipped, installed),
                             menu.sections(store, menu.HOME, exists))
end

return menu
