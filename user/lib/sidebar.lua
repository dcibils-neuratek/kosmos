-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The sidebar Tracker and every Open and Save window share: Home and
-- Desktop, the places a person keeps, what they pinned, the Trash, the
-- drives, and the network.
--
-- `drives.html`: "An app's Open and Save windows have the same sidebar as
-- Tracker: Places and Drives. You go through whichever is quicker." The
-- same sidebar, so it is the same code. It came here out of `tracker.lua`
-- on 18 September as a tree - Places, System and Drives in a framed well -
-- and Tracker then stopped using that tree and listed the drawing's rows
-- itself (`docs/tracker2.html`), so the panel and Tracker showed two
-- different sidebars. **Since 7 December 2026 it is Tracker's rows**
-- (`docs/openpanel.md` O2), moved here as they were, and the tree is gone:
-- the panel draws what Tracker draws, with the kit's `ui.sidebar`.
--
-- What it builds is the rows `ui.sidebar` draws. What a caller does with a
-- row - go there, open a file, make a place of a drop - stays the caller's,
-- because Tracker makes and removes places and an Open window only gets
-- around.
--
--   local side = sidebar.new{ network = function() return rows end }
--   local items, by_id = side.items()
--   ui.sidebar{ ..., items = items }
--   side.refresh()              -- after a place is made, and on Refresh
--   side.volumes(true)          -- what /Drives answers now, not at last draw
--   side.chosen(by_id, path)    -- the row to mark for a folder shown
--
-- One per window, because the volume cache belongs to the window that drew
-- it.
--
-- **The system's own mounts are not rows** - `/Kosmos`, `/Temporary` and
-- the rest. They are one press away through the place button's menu and
-- the trail, which start at `/`; the sidebar is where a person works.

local files    = use("/Kosmos/Libraries/files.lua")
local placelib = use("/Kosmos/Libraries/places.lua")
local drivelist = use("/Kosmos/Libraries/drivelist.lua")

local sidebar = {}

-- A volume's name where a person reads it, and where it opens: the one that
-- is `/Home` by that name (`drivelist.label`, `drivelist.path`) - it read
-- "Untitled" on the M700 before it learned "Home".
sidebar.volume_label = drivelist.label
sidebar.volume_path = drivelist.path

--
-- **The Network group for a window without Tracker's clock** - the Open and
-- Save panel: the servers `/Network` lists, which smbfs answers from what it
-- already knows, and All of the network. Tracker builds a richer group from
-- `fs.share_status` on its own clock (`netshares.rows`), with Connect...,
-- each server's state and its shares; this one is only somewhere to go.
-- Nothing when this machine has no SMB client at all.
--
function sidebar.network_listed()
  if not (fs.share_status and fs.share_status()) then return {} end

  local out = { { heading = true, id = "#network", name = "Network" } }

  for _, name in ipairs(fs.list("/Network") or {}) do
    local n = type(name) == "table" and name.name or name

    if type(n) == "string" and n ~= "" then
      local path = files.join("/Network", n)

      out[#out + 1] = { id = path, name = n, icon = "server", path = path }
    end
  end

  out[#out + 1] = { id = "/Network", name = "All of the network", icon = "globe",
                    path = "/Network", accent = true }

  return out
end

function sidebar.new(o)
  o = o or {}

  --
  -- **What `/Drives` answered, once per refresh**, shared by the drives and
  -- by any place on a drive. Both are drawn in the same pass, and asking
  -- twice would be the same question twice on the way to a frame.
  --
  -- `fs.volumes` rather than a listing, because a listing gives names and
  -- then costs a `getattr` for each one; this returns the filesystem, the
  -- size and how much is free in a single call.
  --
  local volumes_seen = nil

  local function volumes_now()
    if volumes_seen == nil then
      volumes_seen = {}

      -- A computer's own disk's partitions that are not a person's - the
      -- firmware's, Windows' reserved one, Kosmos's own - are the Drives
      -- window's to show, and not places (`drivelist.in_places`).
      for _, v in ipairs((fs.volumes and fs.volumes("/Drives")) or {}) do
        if drivelist.in_places(v) then volumes_seen[#volumes_seen + 1] = v end
      end
    end

    return volumes_seen
  end

  local self = {}

  --
  -- **The rows, as the drawings order them** (`docs/rightclick.html`,
  -- `roadmap.md` 6w): Home and Desktop, the places a person keeps, what they
  -- pinned, and the Trash last - the place things go out of; then the
  -- drives, and the Network group under them (`docs/sharing.html`). The
  -- drawing's Recent is not here yet: it would be a row that leads nowhere
  -- until something keeps a list of recent files (`openpanel.md` O8).
  --
  -- Returned with the rows by id, for a press to find its row.
  --
  function self.items()
    local items, by = {}, {}

    local function add(name, path, icon, extra)
      local it = { id = path or ("#" .. name), name = name, path = path,
                   icon = icon }

      for k, v in pairs(extra or {}) do it[k] = v end

      items[#items + 1] = it
      by[it.id] = it
    end

    add("Home", "/Home", "home")
    add("Desktop", "/Home/Desktop", "folder")

    local mine = {}

    for _, p in ipairs(placelib.STANDARD) do
      if fs.getattr(p.path) then mine[#mine + 1] = { p.name, p.path, p.icon } end
    end

    --
    -- The places a person made, the drawing's `MyPhotos on PHOTOS 2024`,
    -- each found again by what its volume *is* rather than by its name or
    -- its unit, both of which change on a replug (`places.lua` has the rule
    -- and `tools/test_places.lua` the proof). A place whose drive is away
    -- stays, dim and going nowhere (`quiet`), which is `drives.html`'s
    -- "Unplug the drive and MyPhotos stays in Places, greyed out". Only a
    -- place on a drive asks `/Drives` anything.
    --
    for _, p in ipairs(placelib.read(fs)) do
      local volumes = p.attrs.volume and volumes_now() or {}
      local path = placelib.resolve(p.attrs, volumes)

      mine[#mine + 1] = { p.name, path, "folder", { place = p,
                                                    quiet = (path == nil) } }
    end

    for _, m in ipairs(mine) do add(m[1], m[2], m[3], m[4]) end

    add("Trash", files.TRASH, "trash")

    local drives = volumes_now() or {}

    if #drives > 0 then items[#items + 1] = { gap = true, rule = true } end

    for _, v in ipairs(drives) do
      add(drivelist.label(v), drivelist.path(v), "drive",
          { volume = v, button = o.can_eject and o.can_eject(v, drives) and "eject" or nil })
    end

    local network = o.network and o.network() or {}

    if #network > 0 then items[#items + 1] = { gap = true, rule = true } end

    for _, it in ipairs(network) do
      items[#items + 1] = it
      by[it.id] = it
    end

    return items, by
  end

  --
  -- **Read again**: after a place is made or removed, and on Refresh.
  --
  -- `list` is what `/Drives` answered already, for a window that asked on its
  -- worker.
  function self.refresh(list)
    volumes_seen = nil

    if list then
      volumes_seen = {}

      for _, v in ipairs(list) do
        if drivelist.in_places(v) then volumes_seen[#volumes_seen + 1] = v end
      end
    end
  end

  --
  -- What `/Drives` answers - fresh when asked for, because a place has to
  -- key on what is plugged in *now*, not at the last draw.
  --
  function self.volumes(fresh)
    if fresh then volumes_seen = nil end

    return volumes_now()
  end

  --
  -- The chosen row is the place you are in, when you are in one - and a
  -- server's row for the server itself, whose id is not its path.
  --
  function self.chosen(by, path)
    if by[path] then return path end

    for id, it in pairs(by) do
      if it.server and it.path == path and not it.indent then return id end
    end

    return nil
  end

  return self
end

return sidebar
