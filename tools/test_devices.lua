-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- `user/lib/devices.lua` on the host (`docs/machine.md` M2): the M700's
-- bus and USB ports, as its drivers answered on 18 October 2026, handed
-- in as tables, and the one list This Machine draws held to it - every
-- device in its group, driven or not, by whom, and hung from what By
-- connection.

fs = { read = function() return nil end }
sys = {}
use = function(path)
  return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
end

local devices = dofile("user/lib/devices.lua")
local checks, fails = 0, {}

local function check(ok, why)
  checks = checks + 1
  if not ok then fails[#fails + 1] = why end
end

local function at(b, d, f) return (b << 8) | (d << 3) | f end

-- The M700's bus: what `sys.bus()` answers there, abridged.
local bus = {
  { where = at(0, 0, 0),    vendor = 0x8086, device = 0x191f, class = 0x060000, claimed = false },
  { where = at(0, 2, 0),    vendor = 0x8086, device = 0x1912, class = 0x030000, claimed = true },
  { where = at(0, 0x14, 0), vendor = 0x8086, device = 0xa12f, class = 0x0c0330, claimed = true },
  { where = at(0, 0x16, 0), vendor = 0x8086, device = 0xa13a, class = 0x078000, claimed = false },
  { where = at(0, 0x17, 0), vendor = 0x8086, device = 0xa102, class = 0x010601, claimed = true },
  { where = at(0, 0x1f, 0), vendor = 0x8086, device = 0xa146, class = 0x060100, claimed = false },
  { where = at(0, 0x1f, 3), vendor = 0x8086, device = 0xa170, class = 0x040300, claimed = true },
  { where = at(0, 0x1f, 6), vendor = 0x8086, device = 0x15b8, class = 0x020000, claimed = true },
}

-- Its USB ports, as `lsusb` printed them - and a stranger nothing reads.
local xhci = at(0, 0x14, 0)
local usb = {
  { controller = 0, port = 3, pci = xhci, kind = "mouse", driven = true,
    vendor = 0x1532, product = 0x0043, name = "Razer DeathAdder Chroma",
    class = 0, subclass = 0, protocol = 0 },
  { controller = 0, port = 5, pci = xhci, kind = "keyboard", driven = true,
    vendor = 0x25a7, product = 0xfa70, name = "2.4G Wireless Receiver" },
  { controller = 0, port = 18, pci = xhci, kind = "stick", driven = true, speed_name = "SuperSpeed",
    vendor = 0x0951, product = 0x1666, name = "DataTraveler 3.0" },
  { controller = 0, port = 7, pci = xhci, kind = "none", driven = false,
    vendor = 0x0403, product = 0x6001, name = "FT232R USB UART",
    class = 0xff, subclass = 0xff, protocol = 0xff },
}

local list, counts = devices.gather {
  cpu = { name = "Intel(R) Core(TM) i7-6700 CPU @ 3.40GHz", implementer = "GenuineIntel",
          cores = 8, cores_present = 8 },
  memory = { total_mb = 8049, free_mb = 7821 },
  bus = bus, usb = usb,
  gpu = { model = "Intel HD Graphics 530", detail = "page flips" },
  drives = { { kind = "USB stick", volumes = { { name = "KOSMOS" }, { name = "Home" },
                                               { name = "Sandboxes" } } } },
  net = { address = "192.168.1.28" },
}

local by = {}
for _, d in ipairs(list) do by[d.id] = d end

local function id_of(where) return "pci:" .. where end

-- Every source made a card: the processor, memory, eight on the bus, four
-- on the ports.
check(counts.total == 14, ("%d devices, not 14"):format(counts.total))
check(counts.driven == 10 and counts.undriven == 4,
      ("%d driven and %d not, not 10 and 4"):format(counts.driven, counts.undriven))

-- In its group, driven by whom.
local function holds(id, group, driver, why)
  local d = by[id]

  check(d and d.group == group and d.driver == driver,
        ("%s: %s, %s by %s - not %s by %s"):format(why, id,
         d and d.group or "absent", d and tostring(d.driver) or "-", group,
         tostring(driver)))
end

holds("cpu", "Processor", "Nebula", "the processor")
check(by.cpu.name == "Intel Core i7-6700" and by.cpu.maker == "Intel",
      ("the processor was not called as CPU Monitor calls it: %q by %q"):format(by.cpu.name,
       tostring(by.cpu.maker)))
holds("memory", "Memory", "Nebula", "the memory")
holds(id_of(at(0, 2, 0)), "Graphics", "intelgpu", "the GPU")
holds(id_of(xhci), "USB", "xhci", "the USB controller")
holds(id_of(at(0, 0x17, 0)), "Storage", "ahci", "the SATA controller")
holds(id_of(at(0, 0x1f, 3)), "Audio", "hda", "the sound")
holds(id_of(at(0, 0x1f, 6)), "Network", "e1000", "the network card")
holds("usb:0:3", "USB", "xhci", "the mouse")
holds("usb:0:5", "USB", "xhci", "the keyboard")
holds("usb:0:18", "Storage", "xhci", "the stick")
holds("usb:0:7", "USB", nil, "the UART nothing reads")
holds(id_of(at(0, 0x16, 0)), "Other", nil, "the management engine")

-- Named as the system knows them, and a stranger by its class.
check(by[id_of(at(0, 2, 0))].name == "Intel HD Graphics 530",
      "the GPU was not named by its driver: " .. tostring(by[id_of(at(0, 2, 0))].name))
check(by[id_of(at(0, 0x1f, 6))].name == "Intel Ethernet I219-V",
      "the network card was not named: " .. tostring(by[id_of(at(0, 0x1f, 6))].name))
check(by[id_of(at(0, 0x1f, 6))].detail == "192.168.1.28",
      "the network card's line was not its address")
-- Its class in words since the UI review (1 December 2026); the hex is
-- the Full report's.
check(by[id_of(at(0, 0x16, 0))].detail == "Other device" and not by[id_of(at(0, 0x16, 0))].picture,
      "the management engine was not a dim chip with its class")
check(by[id_of(at(0, 0x16, 0))].label == "ME",
      "the management engine's chip did not say ME")
check(by["usb:0:7"].detail == "class ff/ff/ff" and not by["usb:0:7"].driven,
      "the UART was not listed undriven with its class")
check(by["usb:0:18"].busy == "in use" and by["usb:0:18"].detail == "KOSMOS, Home and Sandboxes on it",
      "the stick did not say what is on it: " .. tostring(by["usb:0:18"].detail))
check(by["usb:0:18"].place == "USB port 18 · SuperSpeed · 0951:1666",
      "the stick did not say the speed it is connected at: " .. tostring(by["usb:0:18"].place))
check(by["usb:0:3"].picture == "mouse" and by["usb:0:5"].picture == "keyboard"
      and by["usb:0:18"].picture == "stick",
      "a USB device was not drawn as what it is")

-- In group order: the processor first, Other last.
check(list[1].id == "cpu", "the processor was not first")
check(list[#list].group == "Other", "Other was not last")

-- By connection: the processor at the root, the bus behind the host
-- bridge, the ports under their controller.
local roots, children = devices.tree(list)
local hb = id_of(at(0, 0, 0))

check(#roots == 1 and roots[1].id == "cpu", "the tree had more than the processor at its root")
check(by[hb].parent == "cpu", "the host bridge did not hang from the processor")
check(by[id_of(at(0, 2, 0))].parent == hb, "the GPU did not hang from the host bridge")
check(#(children[id_of(xhci)] or {}) == 4, "the controller did not hold its four ports")

local ports = {}
for _, c in ipairs(children[id_of(xhci)] or {}) do ports[#ports + 1] = c.id end
check(table.concat(ports, " ") == "usb:0:3 usb:0:5 usb:0:18 usb:0:7",
      "the ports were not in the order the driver listed them: " .. table.concat(ports, " "))

-- The M700's GPU: its driver answers, though the bus says no interrupt
-- was claimed for it.
local unclaimed = {}
for i, d in ipairs(bus) do unclaimed[i] = d end
unclaimed[2] = { where = at(0, 2, 0), vendor = 0x8086, device = 0x1912, class = 0x030000, claimed = false }

local again = devices.gather { bus = unclaimed, gpu = { model = "Intel HD Graphics 530" } }
local gpu_card
for _, d in ipairs(again) do if d.id == id_of(at(0, 2, 0)) then gpu_card = d end end

check(gpu_card and gpu_card.driven and gpu_card.driver == "intelgpu"
      and gpu_card.name == "Intel HD Graphics 530",
      "a GPU its driver answers for was not driven by intelgpu")
check(by["memory"].parent == "cpu", "the memory did not sit beside the processor")

-- A machine that answers nothing still has a processor, and nothing else.
local bare = devices.gather {}

check(#bare == 1 and bare[1].id == "cpu", "an empty machine was not one processor")

--
-- The processor named by `pulse.split_name`, as CPU Monitor names it, and
-- its rated speed kept beside it: the T14's brand string, a generation
-- before the maker.
--
local t14 = devices.gather { cpu = { name = "11th Gen Intel(R) Core(TM) i5-1145G7 @ 2.60GHz",
                                     vendor = "GenuineIntel", cores = 8 } }

check(t14[1].name == "Intel Core i5-1145G7" and t14[1].rated == "2.60 GHz"
      and t14[1].present == 8,
      "the T14's processor was " .. tostring(t14[1].name) .. " at " .. tostring(t14[1].rated))
check(by.cpu.rated == "3.40 GHz", "the M700's rated speed was not kept")

local arm = devices.gather { cpu = { implementer = "ARM", part = "Cortex-A72", arch = "AArch64" } }

check(arm[1].name == "ARM Cortex-A72", "an ARM core without a brand string was " .. tostring(arm[1].name))

--
-- **`devices.read("kernel")` asks no driver**: a `use` of the USB, GPU,
-- drive or address libraries would be a driver asked, so the libraries
-- are counted as they are loaded.
--
do
  local asked = {}
  local plain_use = use

  use = function(path)
    asked[#asked + 1] = path
    return plain_use(path)
  end
  fs.read = function(path)
    if path == "/Devices/cpu" then return { name = "Intel(R) Core(TM) i7-6700 CPU @ 3.40GHz" } end
    if path == "/Devices/memory" then return { total_mb = 16384, free_mb = 12000 } end
    return nil
  end
  sys.info = function() return { cpus = 4, cpus_present = 4 } end
  sys.bus = function() return bus end

  local list, counts = devices.read("kernel")

  check(#asked == 0, "read(\"kernel\") asked " .. table.concat(asked, ", "))
  check(list[1].name == "Intel Core i7-6700" and counts.total == #bus + 2,
        "read(\"kernel\") did not give the processor, the memory and the bus: "
        .. tostring(counts.total))

  use = plain_use
  fs.read = function() return nil end
  sys.info, sys.bus = nil, nil
end

--
-- **The machine as a person names it** (`hardware.model`), from the
-- firmware's strings on the three machines and QEMU: a Lenovo's name is
-- its version, Apple's code is looked up, everyone else's product is it.
--
local hardware = dofile("user/lib/hardware.lua")

local function named(vendor, product, version)
  local m = hardware.model { machine_vendor = vendor, machine_product = product,
                             machine_version = version }

  return m and ("%s | %s | %s"):format(m.model, m.maker, m.code) or "nil"
end

for _, case in ipairs {
  { "LENOVO", "20W1S1Y500", "ThinkPad T14 Gen 2i", "ThinkPad T14 Gen 2i | Lenovo | 20W1S1Y500" },
  { "LENOVO", "10J0S1CK00", "ThinkCentre M700", "ThinkCentre M700 | Lenovo | 10J0S1CK00" },
  { "Apple Inc.", "MacPro6,1", "1.0", "Mac Pro (Late 2013) | Apple | MacPro6,1" },
  { "QEMU", "Standard PC (Q35 + ICH9, 2009)", "pc-q35-11.1",
    "Standard PC (Q35 + ICH9, 2009) | QEMU | pc-q35-11.1" },
  { "  LENOVO ", " 20W1S1Y500", "", "20W1S1Y500 | Lenovo | " },
  { "", "", "", "nil" },
} do
  local got = named(case[1], case[2], case[3])

  check(got == case[4], ("%q, %q, %q named %q"):format(case[1], case[2], case[3], got))
end

check(hardware.model(nil) == nil, "a machine with no firmware names was named")

--
-- And what kind of machine it is, for its picture: the chassis byte as
-- DSP0134 7.4.1 numbers it, and a battery where the firmware said nothing.
--
for _, case in ipairs {
  { 0x09, nil, "laptop" }, { 0x0A, nil, "laptop" }, { 0x1F, nil, "laptop" },
  { 0x03, nil, "desktop" }, { 0x0D, nil, "desktop" },
  { 0x07, nil, "tower" }, { 0x06, nil, "tower" },
  { 0x23, nil, "small" }, { 0x10, nil, "small" },
  { 0x03, { present = 1 }, "desktop" },
  { 0, { present = 1 }, "laptop" }, { 0x02, { present = 1 }, "laptop" },
  { 0, { present = 0 }, "desktop" }, { 0, nil, "desktop" },
} do
  local got = hardware.kind({ machine_chassis = case[1] }, case[2])

  check(got == case[3], ("chassis %02xh%s is %s, not %s"):format(case[1],
        case[2] and " with a battery" or "", case[3], got))
end

check(hardware.kind(nil, nil) == "desktop", "a machine that said nothing was not a desktop")

--
-- **A cable's link in words** (`hardware.link_words`): speed and duplex as
-- the driver wrote them, "No link" with the cable out, nothing from a card
-- that says nothing.
--
for _, case in ipairs {
  { { state = "up", mbps = 1000, duplex = "full" }, "1000 Mbps, full duplex" },
  { { state = "up", mbps = 100, duplex = "half" }, "100 Mbps, half duplex" },
  { { state = "up", mbps = 10000, duplex = "full" }, "10 Gbps, full duplex" },
  { { state = "up", mbps = 2500, duplex = "full" }, "2500 Mbps, full duplex" },
  { { state = "unsaid", mbps = 480 }, "480 Mbps" },
  { { state = "up", mbps = 0 }, "Connected" },
  { { state = "down", mbps = 0 }, "No link" },
  { { state = "down", mbps = 1000, duplex = "full" }, "No link" },
  { { state = "unsaid", mbps = 0 }, nil },
  { { state = "none" }, nil },
  { nil, nil },
} do
  local got = hardware.link_words(case[1])

  check(got == case[2], ("a link of %s said %q, not %q"):format(
    case[1] and (tostring(case[1].state) .. " " .. tostring(case[1].mbps)) or "nil",
    tostring(got), tostring(case[2])))
end

if #fails > 0 then
  print(("FAIL: %d of %d devices checks"):format(#fails, checks))
  for _, why in ipairs(fails) do print("  " .. why) end
  os.exit(1)
end

print(("PASS: %d devices checks"):format(checks))
