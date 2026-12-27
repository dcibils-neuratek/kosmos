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

-- `drivesproto.h`: a volume's `first` and `sectors` are of 512 bytes.
local SECTOR = 512

--
-- **What every drive says of itself beyond its volumes** (`docs/drivesapp.md`
-- D1): a key that stays the drive's across a refresh, how it is connected,
-- its partition table, and the space no partition holds - from where each
-- partition starts and how long it is, which the drive server gives since
-- 0.12.282, rather than from the size each filesystem says it has.
--
local function finish(d)
  d.id = d.sata and ("sata:" .. d.unit) or d.unit and ("usb:" .. d.unit) or "disk"
  d.connection = d.sata and "SATA" or (d.unit and "USB") or "Built in"
  d.table = d.volumes[1] and d.volumes[1].table or nil

  local spanned, known = 0, #d.volumes > 0

  for _, v in ipairs(d.volumes) do
    if (v.sectors or 0) > 0 then
      spanned = spanned + v.sectors * SECTOR
    else
      known = false
    end
  end

  if known then d.unclaimed = math.max(0, d.bytes - spanned) end
end

--
-- **Which port a stick is on, and its ids** (`/Devices/usb`, `usb.lua`).
-- The USB driver does not say yet which block unit is which device
-- (`drivesapp.md`, *Every piece*: "the USB driver says which unit is which
-- port"), so this is said only where there is no choosing to do: one stick
-- among the drives and one storage device on the bus. Two of each and
-- neither is named - what is not known is said, not guessed.
--
local have_usb, usb = pcall(use, "/Kosmos/Libraries/usb.lua")

local USB_GENERATION = { "USB 1", "USB 1", "USB 2", "USB 3", "USB 3.1" }

local function attach_usb(list)
  if not have_usb then return end

  local sticks = {}

  for _, d in ipairs(list) do
    if d.connection == "USB" then sticks[#sticks + 1] = d end
  end

  if #sticks ~= 1 then return end

  local storage = {}

  for _, u in ipairs(usb.devices() or {}) do
    if u.kind == "stick" or u.kind == "storage" then storage[#storage + 1] = u end
  end

  if #storage ~= 1 then return end

  local u = storage[1]

  sticks[1].usb = {
    port = u.port, generation = USB_GENERATION[u.speed],
    place = ("%02x:%02x.%x"):format(u.pci >> 8, (u.pci >> 3) & 0x1f, u.pci & 7),
    ids = ("%04x:%04x"):format(u.vendor, u.product),
  }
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
-- Each also carries `id`, `connection` ("USB", "SATA", "Built in") and
-- `table` ("GPT", "MBR", "none" or nil); `opts.usb` adds a stick's port and
-- ids where they can be told (`attach_usb`), which costs one more question
-- of the USB driver and only the Drives window asks it.
--
function drivelist.drives(opts)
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
  -- through `/Devices/disks`, after the sticks. `/Drives` lists every
  -- partition on one, with the SATA driver's unit and DRIVES_UNIT_DISK's bit
  -- (`drivesproto.h`, `docs/drives.md`, *Internal disks*), and says what each
  -- is to Kosmos in its `role`: the firmware's, the machine's, `/Home`,
  -- `/Sandboxes`, or a person's.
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

  for _, d in ipairs(out) do finish(d) end

  if opts and opts.usb then attach_usb(out) end
  if opts and opts.held then drivelist.held_facts(out) end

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

-- And by what the partition is, where that says more than its format.
local WHY_ROLE = {
  held = "a disk server holds it, and no boot word says which drive it is",
  kosmos = "a Kosmos disk nothing serves; Kosmos opens only the ones it was started with",
  machine = "the machine's own, holding no files of a person's",
}

function drivelist.why_closed(volume)
  if drivelist.opens(volume) then return nil end

  return WHY_ROLE[volume.role or ""] or WHY[volume.filesystem]
         or ("Kosmos recognises " .. volume.filesystem .. " and does not read it yet")
end

local function commas(n)
  local s = tostring(math.floor(n or 0))

  return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

--
-- **A format's family**, which is its colour in the Drives window's map
-- and its swatch in the rows (`docs/drivesapp.html`): Mac, Windows, Linux,
-- FAT, Kosmos, and the rest.
--
local FAMILY = {
  ["HFS+"] = "mac", ["HFS"] = "mac", ["APFS"] = "mac",
  ["NTFS"] = "windows", ["BitLocker"] = "windows", ["ReFS"] = "windows",
  ["ext2"] = "linux", ["ext3"] = "linux", ["ext4"] = "linux", ["XFS"] = "linux",
  ["Btrfs"] = "linux", ["F2FS"] = "linux", ["JFS"] = "linux", ["swap"] = "linux",
  ["LUKS"] = "linux",
  ["FAT12"] = "fat", ["FAT16"] = "fat", ["FAT32"] = "fat", ["exFAT"] = "fat",
  ["kfs"] = "kosmos",
}

function drivelist.family(volume)
  return FAMILY[volume and volume.filesystem] or "other"
end

-- What a format is called in full, where its short name says too little.
local FORMAT_NAMES = {
  ["HFS+"] = "HFS+, Mac OS Extended", ["HFS"] = "HFS, Mac OS Standard",
  ["APFS"] = "APFS, the Apple File System",
  ["ReFS"] = "ReFS, Windows' Resilient File System",
  ["BitLocker"] = "BitLocker, Windows' encryption", ["LUKS"] = "LUKS, Linux's encryption",
  ["kfs"] = "kfs, Kosmos's own", ["swap"] = "Linux swap",
  ["ISO 9660"] = "ISO 9660, a CD's or DVD's", ["UDF"] = "UDF, a DVD's or a Blu-ray's",
  ["unknown"] = "Not one Kosmos recognises",
}

function drivelist.format_name(volume)
  return FORMAT_NAMES[volume.filesystem] or volume.filesystem
end

-- What a drive mostly holds, for its line in the sidebar: its largest
-- volume's format, Kosmos's own as "Kosmos" - or, on the machine's own
-- disk, how many partitions are listed, since only some of them are.
function drivelist.holds(drive)
  if #drive.volumes == 0 then return nil end

  if drive.internal then
    return #drive.volumes == 1 and "1 partition" or (#drive.volumes .. " partitions")
  end

  local most

  for _, v in ipairs(drive.volumes) do
    if not most or (v.bytes or 0) > (most.bytes or 0) then most = v end
  end

  return most.filesystem == "kfs" and "Kosmos" or most.filesystem
end

-- The partition table, in words.
local TABLES = {
  GPT = "GUID Partition Table (GPT)", MBR = "Master Boot Record (MBR)",
  none = "None: the whole drive is one volume",
}

function drivelist.table_name(drive)
  return TABLES[drive.table or ""]
end

--
-- **The drive laid out**, in the order its sectors run: each volume, and
-- each stretch of a megabyte or more that no volume holds. Each piece is
-- { volume, index, first, sectors } or { free = true, first, sectors }.
-- Every partition is listed, the machine's own disk's too (`docs/drives.md`,
-- *Internal disks*), so the space between them is free; on that disk it is
-- never `usable`, since the Drives window changes nothing there.
--
-- A free piece is `usable` when a partition could be made in it: one that
-- starts on a megabyte, as every tool since 2008 starts one, and is at
-- least a megabyte long - so the megabyte before the first partition, where
-- the table itself is, is free and not room for anything (the drawing's
-- "New Partition... no free space" beside it). A GPT keeps its second copy
-- in the last 33 sectors, which are not room either.
--
local SHOWN_GAP = 1024 * 1024 // SECTOR

local function usable(drive, first, sectors)
  local start = math.max(first, SHOWN_GAP)
  local stop = first + sectors - ((drive.table == "GPT") and 33 or 0)

  start = (start + SHOWN_GAP - 1) // SHOWN_GAP * SHOWN_GAP
  return stop - start >= SHOWN_GAP
end

function drivelist.pieces(drive)
  local out = {}
  local total = (drive.bytes or 0) // SECTOR
  local placed = #drive.volumes > 0

  for _, v in ipairs(drive.volumes) do
    if (v.sectors or 0) == 0 then placed = false end
  end

  local function gap(first, last)
    if last - first + 1 >= SHOWN_GAP then
      out[#out + 1] = { free = true,
                        first = first, sectors = last - first + 1,
                        usable = not drive.internal and usable(drive, first, last - first + 1)
                                 or nil }
    end
  end

  if not placed then
    -- Where the volumes are is not known: each in its order, and what no
    -- volume accounts for after them.
    for i, v in ipairs(drive.volumes) do
      out[#out + 1] = { volume = v, index = i, first = v.first, sectors = v.sectors }
    end

    if (drive.unclaimed or 0) >= SHOWN_GAP * SECTOR then
      out[#out + 1] = { free = true, unread = drive.internal or #drive.volumes == 0 or nil,
                        sectors = drive.unclaimed // SECTOR }
    end

    return out
  end

  local order = {}

  for i, v in ipairs(drive.volumes) do order[#order + 1] = { v = v, i = i } end
  table.sort(order, function(a, b) return (a.v.first or 0) < (b.v.first or 0) end)

  local at = 0

  for _, o in ipairs(order) do
    local first = o.v.first or 0

    gap(at, first - 1)
    out[#out + 1] = { volume = o.v, index = o.i, first = first, sectors = o.v.sectors }
    at = math.max(at, first + o.v.sectors)
  end

  gap(at, total - 1)
  return out
end

--
-- **Everything known about a drive and one of its partitions**, as label
-- and value rows in three groups - Drive, Partition, Filesystem - which the
-- Drives window shows as three columns (`docs/drivesapp.html`): the
-- hardware as its driver reported it, the partition as its table has it,
-- and the filesystem as its superblock says. A fact nobody gave is left out
-- rather than guessed. `free`, a piece of `drivelist.pieces` with no
-- volume, puts the stretch of free space where a partition would be.
--
-- A row is { group, label, value }, and `dim` when the value is a note
-- about a fact rather than the fact.
--
local BELONGS = {
  firmware = "the firmware, which starts the machine from it; read only here",
  machine = "the machine: Windows keeps it for itself",
}

function drivelist.details(drive, volume, free)
  local rows = {}

  local function add(group, label, value, dim)
    if value ~= nil and value ~= false and value ~= "" then
      rows[#rows + 1] = { group = group, label = label, value = tostring(value), dim = dim }
    end
  end

  local function sector_at(n)
    return "sector " .. commas(n)
  end

  if drive then
    local u = drive.usb

    add("Drive", "Vendor", drive.vendor)
    add("Drive", "Model", drive.product)
    add("Drive", "Connected by",
        u and ("%s, port %d of %s"):format(u.generation or "USB", u.port, u.place)
        or drive.connection == "USB" and "USB, as mass storage"
        or drive.connection == "SATA" and "SATA"
        or "the machine itself")
    add("Drive", "USB ids", u and u.ids)
    add("Drive", "Capacity", drive.bytes and (files.size(drive.bytes) .. " - "
                                              .. commas(drive.bytes) .. " bytes"))
    add("Drive", "Sectors", drive.blocks and (commas(drive.blocks) .. " of "
                                              .. (drive.block_size or SECTOR) .. " bytes"))
    add("Drive", "Table", drivelist.table_name(drive))
    add("Drive", "Not in a partition",
        #drive.volumes > 0 and (drive.unclaimed or 0) > 0 and files.size(drive.unclaimed))
  end

  local span = volume or free

  if free and not volume then
    add("Partition", "Number",
        not free.unread and "none: free space"
        or "none: nothing here Kosmos recognises")
  elseif volume then
    add("Partition", "Number", (volume.partition or 0) + 1)
    add("Partition", "Type", drivelist.part_type(volume))
    add("Partition", "Belongs to", BELONGS[volume.role or ""])
    add("Partition", "In use as", drivelist.held_path(volume)
                                   and (drivelist.held_path(volume) .. ", served by its disk server"))
  end

  if span and (span.sectors or 0) > 0 then
    local first = span.first

    if first then
      add("Partition", "Starts at", sector_at(first) .. ", "
                                    .. files.size(first * SECTOR) .. " in")
      add("Partition", "Ends at", sector_at(first + span.sectors - 1))
    end

    add("Partition", "Size", files.size(span.sectors * SECTOR) .. " - "
                             .. commas(span.sectors) .. " sectors")

    if volume and first then
      local bytes = first * SECTOR

      add("Partition", "Aligned",
          bytes % (1024 * 1024) == 0 and "to 1 MB"
          or bytes % 4096 == 0 and "to 4 KB, not to 1 MB"
          or "no: it starts inside a 4 KB block")
    end
  end

  if volume then
    add("Filesystem", "Format", drivelist.format_name(volume))
    add("Filesystem", "Kind", volume.detail)
    add("Filesystem", "Block size", volume.block_size and files.size(volume.block_size))

    if (volume.label or "") ~= "" then
      add("Filesystem", "Label", volume.label)
    elseif volume.filesystem == "HFS+" or volume.filesystem == "HFS" then
      add("Filesystem", "Label", "kept in its catalog, read with HFS+", true)
    end

    add("Filesystem", "Size", volume.fs_bytes and files.size(volume.fs_bytes))
    add("Filesystem", "Used", volume.used and files.size(volume.used)
                              or volume.free_exact and volume.bytes and volume.free
                              and files.size(volume.bytes - volume.free))
    add("Filesystem", "Free", volume.free and volume.free > 0 and files.size(volume.free))
    add("Filesystem", "Identity", volume.id)
    add("Filesystem", "Opens", drivelist.opens(volume) and drivelist.path(volume)
                               or drivelist.why_closed(volume))
  end

  return rows
end

--
-- **The same, as text**, for Copy Details: the drive's name, then each
-- group under its name, a fact a line.
--
function drivelist.details_text(drive, volume, free)
  local lines = { drive and drive.name or "No drive" }
  local last

  for _, r in ipairs(drivelist.details(drive, volume, free)) do
    if r.group ~= last then
      lines[#lines + 1] = ""
      lines[#lines + 1] = (r.group == "Partition" and volume)
                          and ("Partition " .. ((volume.partition or 0) + 1)) or r.group
      last = r.group
    end

    lines[#lines + 1] = "  " .. r.label .. ": " .. r.value
  end

  return table.concat(lines, "\n") .. "\n"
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
  return volume.role == "home" or named_by("opt/kosmos/home", volume)
end

--
-- **And `/Sandboxes`, guests' disks on a drive of their own**
-- (`docs/linux.md` L1): the partition `opt/kosmos/sandboxes` names, served
-- by a disk server of its own, the same way - and `/Models`, language
-- models (`docs/xavier.md`, *Where the models live*), a third. One row a
-- drive a disk server holds: its word, what it is called, where it opens.
--
local HELD = {
  { word = "opt/kosmos/home", name = "Home", path = "/Home", role = "home" },
  { word = "opt/kosmos/sandboxes", name = "Sandboxes", path = "/Sandboxes",
    role = "sandboxes" },
  { word = "opt/kosmos/models", name = "Models", path = "/Models", role = "models" },
}

--
-- The drive server says which a partition is (`role`, `drivesproto.h`), from
-- the same words; the words are asked here as well for a volume listed
-- without one - an older server, or a stick's `/Home` named `usb`.
--
local function held(volume)
  for _, h in ipairs(HELD) do
    if volume.role == h.role or named_by(h.word, volume) then return h end
  end

  return nil
end

-- What a volume is called: its label, or the name of the drive a disk
-- server holds it as.
function drivelist.label(volume)
  local h = held(volume)

  return h and h.name or volume.name
end

--
-- **What a partition is, by name, in the Drives window** (6 December 2026,
-- Diego on the M700: "the drives app still dont recognize my kfs
-- partition"): Kosmos Home and Kosmos Sandboxes for the two a disk server
-- holds, the EFI system partition, and Windows for a computer's own NTFS
-- volume with no label of its own. `label` is the short name, which a
-- place in Tracker's sidebar goes by.
--
local DISK_BIT = 0x80000000

function drivelist.title(volume)
  local h = held(volume)

  if h then return "Kosmos " .. h.name end
  if volume.role == "firmware" then return "EFI system partition" end

  if volume.filesystem == "NTFS" and (volume.unit or 0) >= DISK_BIT
     and (volume.label or "") == "" then
    return (volume.name:gsub("^Untitled", "Windows"))
  end

  return volume.name
end

-- Whether a volume is on a stick, which a person can take out.
function drivelist.on_stick(volume)
  return (volume.unit or 0) < DISK_BIT
end

--
-- **Whether a volume is a place a person goes**, for Tracker's sidebar: on a
-- computer's own disk, only a person's - the firmware's partition,
-- Windows' reserved one and Kosmos's own are listed in the Drives window
-- and left out of the sidebar, where `/Home` has its own place already.
--
function drivelist.in_places(volume)
  return (volume.unit or 0) < DISK_BIT or volume.role == nil
end

--
-- **The facts of the partitions a disk server holds**, asked of that server
-- (`/Home/.super`, DISK_OP_SUPER): its superblock's block size, blocks and
-- free blocks. The drive server cannot read them - the block driver refuses
-- it every sector of a partition a disk server guards - and asking the one
-- process that has the partition open is the right way round anyway. Only
-- the Drives window asks (`opts.held`); one question a held drive.
--
function drivelist.held_facts(list)
  for _, d in ipairs(list) do
    for _, v in ipairs(d.volumes or {}) do
      local path = drivelist.held_path(v)
      local sb = path and fs.read(path .. "/.super")

      if type(sb) == "table" and sb.formatted and (sb.block_size or 0) > 0 then
        v.block_size = sb.block_size
        v.fs_bytes = (sb.blocks or 0) * sb.block_size
        v.detail = "version " .. tostring(sb.version)

        if sb.free_blocks then
          v.free = sb.free_blocks * sb.block_size
          v.free_exact = true
          v.used = v.fs_bytes - v.free
        end
      end
    end
  end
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

-- Where a disk server serves it - `/Home`, `/Sandboxes`, `/Models` - or nil:
-- a partition Kosmos stands on, which the Drives window never changes.
function drivelist.held_path(volume)
  local h = held(volume)

  return h and h.path or nil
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
      elseif drivelist.opens(v) and (drivelist.in_places(v) or drivelist.held_path(v)) then
        -- Where the volume is served, from the one library that knows:
        -- `/Sandboxes` for its partition, which a disk server counts - it
        -- was read at `/Drives/<name>`, whose server counts nothing, and
        -- Linux's disk being written showed as no activity at all (Diego on
        -- the M700, 14 October 2026: "i dont see activity in the usb drive").
        local path = drivelist.path(v)
        local kind = d.sata and "disk" or "usb"

        out[#out + 1] = { key = path, path = path, name = d.name, kind = kind,
                          sub = (d.sata and "SATA drive" or "USB stick") .. " \u{b7} " .. path }
      end
    end
  end

  local disk = sys.disk and sys.disk()
  local home = { key = "/Home", path = "/Home", kind = "disk", name = "Home" }

  if home_on and not home_on.sata then
    home.kind, home.name, home.sub = "usb", home_on.name, "USB stick \u{b7} /Home"
  elseif home_on then
    home.sub = "Internal disk \u{b7} /Home"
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
