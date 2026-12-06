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
local files = use("/Kosmos/Libraries/files.lua")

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
        volumes = {}, vendor = trimmed(info.vendor), product = trimmed(info.product),
        blocks = info.blocks, block_size = info.block_size or 512,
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
        vendor = trimmed(info.vendor), product = trimmed(info.product),
        blocks = info.blocks, block_size = info.block_size or 512,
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
-- **What a partition's type says it is** (6 December 2026: "the Drives app
-- can give as much info as possible"), from the table it is in. MBR's type
-- byte, then GPT's type GUIDs - the common ones, as the UEFI specification,
-- Microsoft, Apple and the Discoverable Partitions Specification give them.
-- A type not here is shown as its number, which is still a fact.
--
local MBR_TYPES = {
  [0x00] = "Empty", [0x01] = "FAT12", [0x04] = "FAT16, under 32 MB",
  [0x05] = "Extended", [0x06] = "FAT16", [0x07] = "NTFS, exFAT or HPFS",
  [0x0B] = "FAT32", [0x0C] = "FAT32 (LBA)", [0x0E] = "FAT16 (LBA)",
  [0x0F] = "Extended (LBA)", [0x11] = "Hidden FAT12", [0x14] = "Hidden FAT16",
  [0x16] = "Hidden FAT16", [0x17] = "Hidden NTFS or exFAT", [0x1B] = "Hidden FAT32",
  [0x1C] = "Hidden FAT32 (LBA)", [0x1E] = "Hidden FAT16 (LBA)",
  [0x27] = "Windows recovery", [0x42] = "Windows dynamic disk",
  [0x82] = "Linux swap", [0x83] = "Linux", [0x85] = "Linux extended",
  [0x8E] = "Linux LVM", [0xA5] = "FreeBSD", [0xA6] = "OpenBSD", [0xA8] = "Apple UFS",
  [0xA9] = "NetBSD", [0xAB] = "Apple boot", [0xAF] = "Apple HFS or HFS+",
  [0xBE] = "Solaris boot", [0xBF] = "Solaris", [0xEE] = "GPT protective",
  [0xEF] = "EFI system", [0xFB] = "VMware VMFS", [0xFD] = "Linux RAID",
}

local GPT_TYPES = {
  ["C12A7328-F81F-11D2-BA4B-00A0C93EC93B"] = "EFI system",
  ["21686148-6449-6E6F-744E-656564454649"] = "BIOS boot",
  ["E3C9E316-0B5C-4DB8-817D-F92DF00215AE"] = "Microsoft reserved",
  ["EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"] = "Microsoft basic data",
  ["DE94BBA4-06D1-4D40-A16A-BFD50179D6AC"] = "Windows recovery",
  ["5808C8AA-7E8F-42E0-85D2-E1E90434CFB3"] = "Windows dynamic disk metadata",
  ["AF9B60A0-1431-4F62-BC68-3311714A69AD"] = "Windows dynamic disk data",
  ["E75CAF8F-F680-4CEE-AFA3-B001E56EFC2D"] = "Windows Storage Spaces",
  ["0FC63DAF-8483-4772-8E79-3D69D8477DE4"] = "Linux filesystem",
  ["4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709"] = "Linux root (x86-64)",
  ["B921B045-1DF0-41C3-AF44-4C6F280D3FAE"] = "Linux root (AArch64)",
  ["933AC7E1-2EB4-4F13-B844-0E14E2AEF915"] = "Linux home",
  ["BC13C2FF-59E6-4262-A352-B275FD6F7172"] = "Linux extended boot",
  ["0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"] = "Linux swap",
  ["E6D6D379-F507-44C2-A23C-238F2A3DF928"] = "Linux LVM",
  ["A19D880F-05FC-4D3B-A006-743F0F84911E"] = "Linux RAID",
  ["CA7D7CCB-63ED-4C53-861C-1742536059CC"] = "LUKS",
  ["48465300-0000-11AA-AA11-00306543ECAC"] = "Apple HFS+",
  ["7C3457EF-0000-11AA-AA11-00306543ECAC"] = "Apple APFS",
  ["426F6F74-0000-11AA-AA11-00306543ECAC"] = "Apple boot",
  ["55465300-0000-11AA-AA11-00306543ECAC"] = "Apple UFS",
  ["53746F72-6167-11AA-AA11-00306543ECAC"] = "Apple Core Storage",
  ["516E7CB6-6ECF-11D6-8FF8-00022D09712B"] = "FreeBSD UFS",
  ["516E7CBA-6ECF-11D6-8FF8-00022D09712B"] = "FreeBSD ZFS",
  ["516E7CB5-6ECF-11D6-8FF8-00022D09712B"] = "FreeBSD swap",
  ["6A898CC3-1DD2-11B2-99A6-080020736631"] = "ZFS",
  ["AA31E02A-400F-11DB-9590-000C2911D1B8"] = "VMware VMFS",
  ["8A9DC8A8-83CF-4F7F-962B-43157A68F14A"] = "Kosmos",
}

function drivelist.part_type(volume)
  if volume.table == "GPT" and volume.type_guid then
    return GPT_TYPES[volume.type_guid:upper()] or volume.type_guid
  end

  if volume.table == "MBR" and volume.part_type then
    local name = MBR_TYPES[volume.part_type]
    local code = ("0x%02X"):format(volume.part_type)

    return name and (name .. " (" .. code .. ")") or code
  end

  return nil
end

-- Why a volume does not open, in a sentence for its row.
local WHY = {
  ["BitLocker"] = "encrypted by BitLocker, which Kosmos does not open",
  ["LUKS"] = "encrypted, which Kosmos does not open yet",
  ["swap"] = "Linux's swap space, which holds no files",
  ["kfs"] = "a Kosmos volume another server holds",
  ["unknown"] = "a format Kosmos does not recognise",
}

function drivelist.why_closed(volume)
  if drivelist.opens(volume) then return nil end

  return WHY[volume.filesystem]
         or ("Kosmos recognises " .. volume.filesystem .. " and does not read it yet")
end

local function commas(n)
  local s = tostring(math.floor(n or 0))

  return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

--
-- **Everything known about a drive and one of its volumes**, as label and
-- value rows for the Drives window's details: the hardware as its driver
-- reported it, the partition as its table has it, and the filesystem as its
-- superblock says. A fact nobody gave is left out rather than guessed.
--
function drivelist.details(drive, volume)
  local rows = {}

  local function add(group, label, value)
    if value ~= nil and value ~= false and value ~= "" then
      rows[#rows + 1] = { group = group, label = label, value = tostring(value) }
    end
  end

  if drive then
    local table_kind = drive.volumes[1] and drive.volumes[1].table

    add("Drive", "Vendor", drive.vendor)
    add("Drive", "Model", drive.product)
    add("Drive", "Connected by", drive.sata and "SATA" or (drive.internal and "the machine")
                                 or "USB, as mass storage")
    add("Drive", "Capacity", drive.bytes and (files.size(drive.bytes) .. " - "
                                              .. commas(drive.bytes) .. " bytes"))
    add("Drive", "Sectors", drive.blocks and (commas(drive.blocks) .. " of "
                                              .. (drive.block_size or 512) .. " bytes"))
    add("Drive", "Partition table",
        table_kind == "GPT" and "GUID Partition Table (GPT)"
        or table_kind == "MBR" and "Master Boot Record (MBR)"
        or table_kind == "none" and "None: the whole drive is one volume")
    add("Drive", "Partitions", drive.volumes and #drive.volumes)
    add("Drive", "Not in a partition", (drive.unclaimed or 0) > 0 and files.size(drive.unclaimed))
  end

  if volume then
    local sector = (drive and drive.block_size) or 512

    add("Partition", "Number", (volume.partition or 0) + 1)
    add("Partition", "Type", drivelist.part_type(volume))
    add("Partition", "Starts at", volume.first and ("sector " .. commas(volume.first) .. ", "
                                                    .. files.size(volume.first * sector) .. " in"))
    add("Partition", "Size", volume.sectors and (files.size(volume.sectors * sector) .. " - "
                                                 .. commas(volume.sectors) .. " sectors"))
    add("Filesystem", "Format", volume.filesystem)
    add("Filesystem", "Kind", volume.detail)
    add("Filesystem", "Label", volume.label)
    add("Filesystem", "Block size", volume.block_size and files.size(volume.block_size))
    add("Filesystem", "Used", volume.free_exact and volume.bytes and volume.free
                              and files.size(volume.bytes - volume.free))
    add("Filesystem", "Free", volume.free and volume.free > 0 and files.size(volume.free))
    add("Filesystem", "Identity", volume.id)
    add("Filesystem", "Opens", drivelist.opens(volume) and drivelist.path(volume)
                               or drivelist.why_closed(volume))
  end

  return rows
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
    home.sub = "Internal disk \u{b7} /Home"
  else
    home.kind, home.sub = "mem", "RAM disk \u{b7} /Home"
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
                          sub = tostring(s.name) .. " \u{b7} SMB" }
      end
    end
  end

  out[#out + 1] = { key = "/Temporary", path = "/Temporary", kind = "mem",
                    name = "RAM disk", sub = "/Temporary" }
  return out
end

return drivelist
