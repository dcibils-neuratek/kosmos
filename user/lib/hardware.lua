-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What the machine is, in words: its name, and its network hardware.
--
--   local hardware = use("/Kosmos/Libraries/hardware.lua")
--
--   hardware.name(sys.info())      "LENOVO 20W000T9US ThinkPad T14 Gen 2i"
--   hardware.model(sys.info())     { model = "ThinkPad T14 Gen 2i",
--                                    maker = "Lenovo", code = "20W000T9US" }
--   hardware.kind(sys.info(), bat) "laptop", "desktop", "small" or "tower"
--   hardware.network(sys.bus())    network controllers, driven and not
--   hardware.audio(sys.bus())      sound controllers, driven and not
--
-- **Two rows were wrong on the ThinkPad, and both were a label standing in
-- for a reading.** `neofetch` said `Host  QEMU q35 x86-64`, the Makefile's
-- platform string, and About said it beside "Platform:". And it said
-- `Network  virtio-net at 0.0.0.0` on a machine with no virtio-net, because
-- any network stack that answered was called virtio-net and its address is
-- four zero bytes until somebody configures one. Three programs printed the
-- first and three named the second, so the answer is here, once.
--
-- Nothing here is invented. A name is what the firmware wrote, as the kernel
-- handed it over; a card is a device the bus enumeration found, named by its
-- numbers. When there is nothing to read these return nothing, and the
-- caller says what it has instead.

local hardware = {}

--------------------------------------------------------------------------
-- The machine's name.
--------------------------------------------------------------------------

--
-- The firmware's manufacturer, product and version, trimmed and joined in
-- that order - or nil when it gave none, and `info.machine_source` says why.
--
-- **Placeholders are shown as written.** A board nobody finished says "To
-- Be Filled By O.E.M." in its tables, and Linux's neofetch keeps a list of
-- strings like that to delete. This does not: a list would be this file
-- deciding which of the firmware's words count, and a machine that calls
-- itself that is saying something true about itself.
--
function hardware.name(info)
  local words = {}

  for _, field in ipairs { "machine_vendor", "machine_product",
                           "machine_version" } do
    local text = info and info[field]

    text = (type(text) == "string") and text:match("^%s*(.-)%s*$") or ""

    if text ~= "" then words[#words + 1] = text end
  end

  if #words == 0 then return nil end

  return table.concat(words, " ")
end

--
-- **The machine as a person names it**: its model, its maker and the
-- firmware's own code for it - Preferences' System page and This Machine's
-- header, which had this rule inside it (`docs/prefsystem.md`).
--
-- **The model is the product, except on a Lenovo**, which writes its
-- machine type in the product - "10J0S1CK00" - and the name a person
-- knows it by in the version: "ThinkCentre M700". QEMU's version is its
-- machine type's, "pc-q35-11.1", and is the code.
--
-- **And Apple's codes, for the Macs Kosmos has booted on** (question 3):
-- the firmware calls a Mac Pro "MacPro6,1", which says nothing to a
-- person. Every other machine keeps the firmware's words.
--
-- The maker in its own case, but for a name written all in capitals past
-- an acronym's length: "LENOVO" is "Lenovo", "QEMU" stays. Returns nil
-- when the firmware named nothing.
--
hardware.APPLE_MODELS = {
  ["MacPro6,1"] = "Mac Pro (Late 2013)",
}

local function trimmed(text)
  return (type(text) == "string") and text:match("^%s*(.-)%s*$") or ""
end

function hardware.model(info)
  local maker = trimmed(info and info.machine_vendor)
  local product = trimmed(info and info.machine_product)
  local version = trimmed(info and info.machine_version)

  if maker == "" and product == "" and version == "" then return nil end

  local model, code = product, version

  if maker:upper() == "LENOVO" and version ~= "" then model, code = version, product end

  if hardware.APPLE_MODELS[product] then
    model, code = hardware.APPLE_MODELS[product], product
  end

  if model == "" then model, code = code, "" end

  if maker == maker:upper() and #maker > 4 then
    maker = maker:sub(1, 1) .. maker:sub(2):lower()
  end

  -- "Apple Inc." is Apple, as a person says the maker.
  maker = maker:gsub(",?%s+Inc%.?$", "")

  return { model = model, maker = maker, code = code }
end

--
-- **What kind of computer it is, for its picture**: "laptop", "desktop",
-- "small" or "tower". From the firmware's chassis type (`machine_chassis`,
-- SMBIOS's Chassis Information with its lock bit off), numbered as DSP0134
-- 7.4.1 and dmidecode's `dmi_chassis_type` number it:
--
--   03h Desktop  04h Low Profile Desktop  05h Pizza Box  06h Mini Tower
--   07h Tower    08h Portable  09h Laptop  0Ah Notebook  0Bh Hand Held
--   0Dh All In One  0Eh Sub Notebook  0Fh Space-saving  10h Lunch Box
--   11h Main Server Chassis  1Eh Tablet  1Fh Convertible  20h Detachable
--   22h Embedded PC  23h Mini PC  24h Stick PC
--
-- Without one - a board with no SMBIOS, a firmware that wrote 02h,
-- Unknown - a battery says laptop and anything else is a desktop.
--
hardware.CHASSIS = {
  [0x03] = "desktop", [0x04] = "desktop", [0x0D] = "desktop",
  [0x06] = "tower", [0x07] = "tower", [0x11] = "tower",
  [0x05] = "small", [0x0F] = "small", [0x10] = "small", [0x22] = "small",
  [0x23] = "small", [0x24] = "small",
  [0x08] = "laptop", [0x09] = "laptop", [0x0A] = "laptop", [0x0B] = "laptop",
  [0x0E] = "laptop", [0x1E] = "laptop", [0x1F] = "laptop", [0x20] = "laptop",
}

function hardware.kind(info, battery)
  local said = hardware.CHASSIS[(info and info.machine_chassis) or 0]

  if said then return said end
  if battery and battery.present == 1 then return "laptop" end

  return "desktop"
end

--------------------------------------------------------------------------
-- Names for the numbers on the bus.
--
-- `machine` had these for its bus listing and they moved here, so a card is
-- called the same thing in every program that mentions one. The kernel
-- decodes none of these numbers, for `hal_bus_scan`'s reason: turning
-- 0x1af4:0x1041 into "virtio-net" is a table, and a table in a driver is a
-- driver deciding how somebody else prints.
--------------------------------------------------------------------------

hardware.VENDORS = {
  [0x1af4] = "Red Hat / virtio",
  [0x8086] = "Intel",
  [0x10ec] = "Realtek",
  [0x14e4] = "Broadcom",
  [0x1b36] = "Red Hat / QEMU",
  [0x1234] = "QEMU / Bochs",           -- QEMU's standard VGA, `-vga std`
}

-- PCI class codes, high byte, and only the ones a machine here can show.
hardware.CLASSES = {
  [0x01] = "storage controller",
  [0x02] = "network controller",
  [0x03] = "display controller",
  [0x04] = "multimedia device",
  [0x06] = "bridge",
  [0x09] = "input device",
  [0x0c] = "serial bus controller",
}

-- virtio device types, for a board whose bus reports the type directly
-- rather than a vendor and a device. `class` is zero there, which is how
-- the two shapes are told apart.
hardware.VIRTIO = {
  [1] = "virtio-net", [2] = "virtio-blk", [3] = "virtio-console", [4] = "virtio-rng",
  [16] = "virtio-gpu", [18] = "virtio-input", [19] = "virtio-vsock",
  [25] = "virtio-sound",
}

-- A virtio device's type from its PCI device number: 1040h plus the type
-- for a modern device, and for a transitional one the legacy numbers the
-- specification lists (virtio 1.1, 4.1.2.1) - QEMU's random number source
-- is 1005h.
local VIRTIO_LEGACY = { [0x1000] = 1, [0x1001] = 2, [0x1003] = 3, [0x1005] = 4,
                        [0x1009] = 9 }

function hardware.virtio_type(device)
  if device >= 0x1040 then return device - 0x1040 end

  return VIRTIO_LEGACY[device]
end

-- Where a device is, in its board's own terms: a PCI address - bus, slot and
-- function, with the bus in `where`'s high byte now that a PC's scan follows
-- its bridges - or the device-tree window it was found in.
function hardware.place(d)
  if d.class == 0 then return "window " .. tostring(d.where) end

  return ("%02x:%02x.%d"):format(d.where >> 8, (d.where >> 3) & 0x1f,
                                 d.where & 7)
end

function hardware.vendor(d)
  return hardware.VENDORS[d.vendor] or ("vendor 0x%04x"):format(d.vendor)
end

--------------------------------------------------------------------------
-- The network controllers.
--------------------------------------------------------------------------

--
-- Two lists, driven and not driven, each entry `{ name, place }`.
--
-- A device is a network controller when its PCI class says so, 02h, or on a
-- board whose bus is device-tree windows when its virtio type is 1. `name`
-- is "virtio-net" for virtio's, and the vendor with both numbers otherwise -
-- `Intel 8086:15fc` - unless it is a card in `hardware.NETWORK_NAMES`, the
-- ones this system drives, because a guess at a model would be the kind of
-- row this file exists to stop.
--
-- **The undriven list is the point.** A laptop's Ethernet is found on the
-- bus whether or not anything drives it, and "no card" beside it is absence
-- and silence read alike - `hal_bus_scan`'s comment is the long version.
--
--
-- **The network cards this system drives, by name** - the chips the e1000
-- tg3 and r8169 drivers take (`user/drivers/net/`), named as
-- Linux's `e1000e` and `e1000` name them in `hw.h`, and `tg3.h` its own. Only these: a card not here keeps its vendor
-- and two numbers, which is true, rather than a guessed model, which is not.
-- The M700 read "Intel 8086:15b8" in Network Monitor's card on 12 October.
--
hardware.NETWORK_NAMES = {
  [0x8086] = {
    [0x100e] = "82540EM Gigabit Ethernet",      -- QEMU's e1000
    [0x10d3] = "82574L Gigabit Ethernet",       -- QEMU's e1000e
    [0x156f] = "Ethernet I219-LM", [0x1570] = "Ethernet I219-V",
    [0x15b7] = "Ethernet I219-LM", [0x15b8] = "Ethernet I219-V",
    [0x15b9] = "Ethernet I219-LM",
    [0x15d7] = "Ethernet I219-LM", [0x15d8] = "Ethernet I219-V",
    [0x15e3] = "Ethernet I219-LM", [0x15d6] = "Ethernet I219-V",
  },
  [0x14e4] = {
    [0x1682] = "BCM57762 Gigabit Ethernet",     -- the Mac Pro 2013's two ports
    [0x1686] = "BCM57766 Gigabit Ethernet",     -- the iMac 2019's, believed
  },
  [0x10ec] = {
    [0x8168] = "RTL8111/8168 Gigabit Ethernet",
    [0x8161] = "RTL8111/8168 Gigabit Ethernet",
  },
}

function hardware.network(bus)
  local driven, undriven = {}, {}

  for _, d in ipairs(bus or {}) do
    local name

    -- `radio` is a Wi-Fi card, which a page about a cable leaves out.
    if d.class == 0 then
      if d.device == 1 then name = hardware.VIRTIO[1] end
    elseif (d.class >> 16) == 0x02 then
      local known = (hardware.NETWORK_NAMES[d.vendor] or {})[d.device]

      name = (d.vendor == 0x1af4) and hardware.VIRTIO[1]
             or known and ("%s %s"):format(hardware.vendor(d), known)
             or ("%s %04x:%04x"):format(hardware.vendor(d), d.vendor, d.device)
    end

    if name then
      local list = d.claimed and driven or undriven

      list[#list + 1] = { name = name, place = hardware.place(d), radio = (d.class >> 8) == 0x0280 }
    end
  end

  return driven, undriven
end

--------------------------------------------------------------------------
-- The sound controllers.
--------------------------------------------------------------------------

--
-- The same two lists for class 04h, multimedia, which is where a PC's sound
-- controller is, and virtio's type 25 on a board of windows. The name
-- carries the whole class code, because the HDA driver takes subclass 03h
-- alone (`hal/pc/hda.c`), and a controller with another subclass sits on the
-- bus with no driver - which is the question a ThinkPad's silence asks.
--
function hardware.audio(bus)
  local driven, undriven = {}, {}

  for _, d in ipairs(bus or {}) do
    local name

    if d.class == 0 then
      if d.device == 25 then name = hardware.VIRTIO[25] end
    elseif (d.class >> 16) == 0x04 then
      name = (d.vendor == 0x1af4) and hardware.VIRTIO[25]
             or ("%s %04x:%04x, class %06x"):format(hardware.vendor(d),
                                                   d.vendor, d.device,
                                                   d.class)
    end

    if name then
      local list = d.claimed and driven or undriven

      list[#list + 1] = { name = name, place = hardware.place(d) }
    end
  end

  return driven, undriven
end


--
-- **A cable's link in a person's words** (6 December 2026; Diego: "1000
-- Mbps, full duplex", "100 Mbps, half duplex", or "No link" when the cable
-- is out), from `fs.net_info`'s `wired_link` - what the card's driver
-- wrote in its ring. A driver that says its link and not its speed is
-- "Connected"; one that says nothing at all is nil, and nothing is shown.
--
function hardware.link_words(link)
  if type(link) ~= "table" or link.state == "none" then return nil end
  if link.state == "down" then return "No link" end

  local mbps = math.tointeger(link.mbps) or 0

  if mbps <= 0 then return link.state == "up" and "Connected" or nil end

  local speed = mbps >= 1000 and mbps % 1000 == 0 and ((mbps // 1000) .. " Gbps") or (mbps .. " Mbps")

  if mbps == 1000 then speed = "1000 Mbps" end

  return link.duplex and (speed .. ", " .. link.duplex .. " duplex") or speed
end

return hardware
