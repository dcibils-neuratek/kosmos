-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Every drive this machine found, and the filesystems on each.
--
-- The Drives app's model (USB step 6e, `docs/drives.html`), apart from the
-- window so it can be asked at a prompt and held to what a test put on a
-- stick. Two sources, and nothing new asked of either:
--
--   the USB driver, `/Devices/blocks`   each stick: what it says it is, how
--                                       many blocks, how long a block is
--   the drive server, `/Drives`         each filesystem it found: its name,
--                                       type, size, how much is free, and which
--                                       stick and partition it is on
--
-- and the machine's own disk, `sys.disk()`, whose size is known and whose
-- partitions are not read yet: the drive server reads sticks, and the disk
-- is the kernel's. **What is not known is said, not guessed** - a stick's
-- partition table and the space no filesystem claims come from the drive
-- server later, and until then the space no volume accounts for is "not in
-- a filesystem Kosmos reads", which is true whatever is there.

local drivelist = {}

local have_blocks, blocks = pcall(use, "/Kosmos/Libraries/blocks.lua")

local function trimmed(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--
-- The drives, sticks first by the number the USB driver gave them, then the
-- machine's own. Each is { kind, name, bytes, unit, volumes, unclaimed },
-- `volumes` in partition order, `unclaimed` what no volume accounts for.
--
-- In bytes, said to a person by `files.size` as every size is. This had a
-- second way of saying one, a decimal past a gigabyte where that one has a
-- decimal under ten.
--
function drivelist.drives()
  local out = {}
  local volumes = (fs.volumes and fs.volumes("/Drives")) or {}
  local units = have_blocks and blocks.units() or 0

  for unit = 0, (units or 0) - 1 do
    local info = blocks.info(unit)

    if info and (info.blocks or 0) > 0 then
      local name = trimmed((info.vendor or "") .. " " .. (info.product or ""))
      local drive = {
        kind = "USB stick", unit = unit,
        name = name ~= "" and name or ("USB stick " .. unit),
        bytes = info.blocks * (info.block_size or 512),
        volumes = {},
      }
      local claimed = 0

      for _, v in ipairs(volumes) do
        if v.unit == unit then
          drive.volumes[#drive.volumes + 1] = v
          claimed = claimed + (v.bytes or 0)
        end
      end

      table.sort(drive.volumes, function(a, b)
        return (a.partition or 0) < (b.partition or 0)
      end)

      drive.unclaimed = math.max(0, drive.bytes - claimed)
      out[#out + 1] = drive
    end
  end

  -- **The SATA disks** (`roadmap.md`, *SATA*, A2): the machine's own,
  -- through `/Devices/disks`, after the sticks. `/Drives` lists the volumes
  -- on one a person keeps files in - Windows' - with the SATA driver's unit
  -- and DRIVES_UNIT_DISK's bit (`drivesproto.h`, `docs/drives.md`, *Internal
  -- disks*); the rest of it, the firmware's and Kosmos's own partitions
  -- among them, is unclaimed here.
  local DISK_BIT = 0x80000000
  local disks = have_blocks and blocks.units(blocks.DISKS) or 0

  for unit = 0, (disks or 0) - 1 do
    local info = blocks.info(unit, blocks.DISKS)

    if info and (info.blocks or 0) > 0 then
      local bytes = info.blocks * (info.block_size or 512)
      local drive = {
        kind = "SATA drive", unit = unit, sata = true,
        name = trimmed(info.product) ~= "" and trimmed(info.product) or ("SATA drive " .. unit),
        bytes = bytes, volumes = {}, internal = true,
      }
      local claimed = 0

      for _, v in ipairs(volumes) do
        if v.unit == DISK_BIT + unit then
          drive.volumes[#drive.volumes + 1] = v
          claimed = claimed + (v.bytes or 0)
        end
      end

      table.sort(drive.volumes, function(a, b)
        return (a.partition or 0) < (b.partition or 0)
      end)

      drive.unclaimed = math.max(0, bytes - claimed)
      out[#out + 1] = drive
    end
  end

  local disk = sys.disk and sys.disk()

  if type(disk) == "table" and (disk.bytes or 0) > 0 then
    out[#out + 1] = { kind = "Internal drive", name = "Internal drive",
                      bytes = disk.bytes, volumes = {}, internal = true,
                      unclaimed = disk.bytes }
  end

  return out
end

--
-- **The partition that is `/Home`**, known by the GUID the machine was
-- started with (`opt/kosmos/home`, on every stick since 0.10.62). The drive
-- server lists it as it lists any partition - it does not read kfs, and the
-- disk server has it open - so it read "Untitled" and "not opened", the one
-- volume on the machine that is open (Diego, on the M700, 27 September).
--
local function named_by(word, volume)
  local want = sys.boot and sys.boot(word)

  return type(want) == "string" and type(volume.id) == "string"
         and volume.id:upper() == ("gpt:" .. want):upper()
end

function drivelist.is_home(volume)
  return named_by("opt/kosmos/home", volume)
end

--
-- **And `/Sandboxes`, guests' disks on a drive of their own**
-- (`docs/linux.md` L1): the partition `opt/kosmos/sandboxes` names, served
-- by a disk server of its own, the same way - and `/Models`, language
-- models (`docs/xavier.md`, *Where the models live*), a third. One row a
-- drive a disk server holds: its word, what it is called, where it opens.
--
local HELD = {
  { word = "opt/kosmos/home", name = "Home", path = "/Home" },
  { word = "opt/kosmos/sandboxes", name = "Sandboxes", path = "/Sandboxes" },
  { word = "opt/kosmos/models", name = "Models", path = "/Models" },
}

local function held(volume)
  for _, h in ipairs(HELD) do
    if named_by(h.word, volume) then return h end
  end

  return nil
end

-- What a volume is called: its label, or the name of the drive a disk
-- server holds it as.
function drivelist.label(volume)
  local h = held(volume)

  return h and h.name or volume.name
end

-- Whether it opens: one the drive server reads, or one a disk server holds.
function drivelist.opens(volume)
  return volume.readable or held(volume) ~= nil
end

-- Where a volume opens in Tracker.
function drivelist.path(volume)
  local h = held(volume)

  return h and h.path or ("/Drives/" .. volume.name)
end

--
-- **The drives a monitor watches**, each with where its counts are read
-- (`.device`, `.programs` under `path`) and what to draw it as: `/Home`
-- first - the machine's disk, a stick, or memory - each stick's volumes
-- that open, each share connected now, and `/Temporary`. Each is
-- { key, path, name, kind = "disk" | "usb" | "share" | "mem", sub }.
--
-- Disk Monitor's own until System Monitor's Overview wanted the same list
-- (`docs/sysmonitor.md` S3): one copy, here, where the drives are known.
-- A share asked of a server not connected would start a connection, which
-- looking must never do, so only those connected now are listed.
--
local shares_lib = nil

local function netshares()
  shares_lib = shares_lib or use("/Kosmos/Libraries/netshares.lua")
  return shares_lib
end

function drivelist.monitored()
  local out = {}
  local home_on

  for _, d in ipairs(drivelist.drives()) do
    for _, v in ipairs(d.volumes or {}) do
      if drivelist.is_home(v) then
        home_on = d
      elseif drivelist.opens(v) then
        -- Where the volume is served, from the one library that knows:
        -- `/Sandboxes` for its partition, which a disk server counts - it
        -- was read at `/Drives/<name>`, whose server counts nothing, and
        -- Linux's disk being written showed as no activity at all (Diego on
        -- the M700, 14 October 2026: "i dont see activity in the usb drive").
        local path = drivelist.path(v)

        out[#out + 1] = { key = path, path = path, name = d.name, kind = "usb",
                          sub = "USB stick \u{b7} " .. path }
      end
    end
  end

  local disk = sys.disk and sys.disk()
  local home = { key = "/Home", path = "/Home", kind = "disk", name = "Home" }

  if home_on then
    home.kind, home.name, home.sub = "usb", home_on.name, "USB stick \u{b7} /Home"
  elseif type(disk) == "table" and (disk.bytes or 0) > 0 then
    home.name, home.sub = "Internal drive", "the machine's disk \u{b7} /Home"
  else
    home.kind, home.name, home.sub = "mem", "Home", "in memory \u{b7} /Home"
  end

  table.insert(out, 1, home)

  -- Shares connected now, each one's first: a share asked of a server not
  -- connected would start a connection, which looking must never do.
  local status = fs.share_status and fs.share_status() or {}
  local listing = fs.list(netshares().ROOT) or {}

  for _, s in ipairs(netshares().servers(status, listing, nil, {})) do
    if s.state == "connected" and s.label then
      for _, share in ipairs(fs.list(netshares().ROOT .. "/" .. s.label) or {}) do
        local where = netshares().ROOT .. "/" .. s.label .. "/" .. share

        out[#out + 1] = { key = where, path = where, kind = "share", name = share,
                          sub = "a share on " .. tostring(s.name) .. " \u{b7} SMB" }
      end
    end
  end

  out[#out + 1] = { key = "/Temporary", path = "/Temporary", kind = "mem",
                    name = "Memory", sub = "/Temporary" }
  return out
end

return drivelist
