-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- What opens when the desktop does, read by the two programs that care.
--
-- **A module rather than the same four lines in both**, and the reason is
-- what happens when they drift. Preferences' Startup page draws the tick
-- boxes; the window manager opens what is ticked (`wm.lua`, `D.open_startup`;
-- the Deskbar did, until `docs/pewter.md` P1). If one of them decided on a
-- default and the other did not, the desktop would come up with three
-- windows on it and the panel would show nothing ticked - which is not a
-- cosmetic disagreement, it is a machine telling you two different things
-- about itself, and this codebase has been bitten by exactly that more than
-- once today.
--
local M = {}

-- The settings it is kept in, as the settings kit names them (`prefs.lua`).
M.NAME = "startup"

--
-- What a machine that has never been told opens.
--
-- **A default rather than an empty desktop**, because an empty desktop
-- shows you nothing about the machine you just booted - and on a first
-- boot, on new hardware, what a person wants to see is whether it works.
-- Tracker says the filesystem answers, and System Monitor says the machine
-- is alive and the scheduler running things - on its Overview, where
-- Processes was a window of its own until `docs/sysmonitor.md` S9.
--
-- **And the log, which is the one that earned its place on hardware.** A
-- laptop has no serial port, so the kernel's ring is the only complete
-- record of what the machine said about itself - and the moment it is
-- wanted is the first boot on a machine nobody has run this on before,
-- which is precisely the moment nobody has opened a window yet.
--
--
-- **`topbar` was first in this list and is gone entirely.** It was a second
-- strip across the top - five hard-coded shortcuts and a clock - and the
-- Deskbar is that strip now: the Kosmos menu, a button per window, and the
-- indicators. One bar rather than two, so there is nothing to open first.
--
-- The Deskbar itself is not in this list and never was: the desktop's own
-- file names it (`/Kosmos/Desktops/Astra.desktop`), because a desktop with
-- no way to start anything is not a desktop.
--
M.DEFAULT = { "tracker", "sysmon", "logview" }

--
-- **Absent and empty are different, and the difference is the whole
-- point.** No file means nobody has chosen, so the default stands. A file
-- holding an empty list means somebody unticked everything, and bringing
-- the default back would be the preferences panel refusing to be used.
--
function M.items()
  local saved = use("/Kosmos/Libraries/prefs.lua").read(M.NAME)

  if type(saved.items) == "table" then
    return saved.items, false
  end

  return M.DEFAULT, true
end

-- Whether program `name` opens with the desktop.
function M.has(name)
  for _, item in ipairs((M.items())) do
    if item == name then return true end
  end
  return false
end

-- Program `name` added to what opens with the desktop, or taken out.
-- Returns what the settings kit returned.
function M.set(name, on)
  local items = {}

  for _, item in ipairs((M.items())) do
    if item ~= name then items[#items + 1] = item end
  end
  if on then items[#items + 1] = name end

  return use("/Kosmos/Libraries/prefs.lua").write(M.NAME, { items = items })
end

--
-- **Welcome, by itself** (`docs/welcome.md` W4): which of its pages the
-- desktop opens it on, or nil. On a /Home that has never seen it, its
-- Welcome page; after an update with lines in What's new since the version
-- last seen, What's new; otherwise nothing - and nothing at all when Show
-- at Startup is off, in Welcome's ⋮ or on Preferences' Startup page.
-- Welcome's own settings (`prefs.open("welcome")`), apart from the items
-- above, so unticking everything there leaves this as it was.
--
function M.welcome()
  -- `opt/kosmos/welcome=off`, a machine's word: the display harness's
  -- suites, whose desktops were written without a window over the icons.
  if sys and sys.boot and sys.boot("opt/kosmos/welcome") == "off" then return nil end

  local w = use("/Kosmos/Libraries/prefs.lua").read("welcome")

  if w.startup == false then return nil end

  local seen = tostring(w.seen or "")

  if seen == "" then return "welcome" end
  -- Only for a change a person can see: an update with nothing but
  -- changes under the hood opens nothing (`welcome.md`, *What's New,
  -- redesigned*: the count is the changes a person can see).
  if use("/Kosmos/Libraries/changes.lua").grouped(seen).new.count > 0 then return "whatsnew" end
  return nil
end

return M
