-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Sandboxes: small operating systems, each in a virtual machine of its own.
--
-- `docs/sandboxes.md` S1. **The one door** for the Sandboxes window and the
-- `sandbox` program alike: what a sandbox is, which ones there are, which
-- are running and how they are doing, and starting, stopping and talking
-- to one. Neither of them does any of it itself.
--
--   /Home/Sandboxes/<name>/sandbox.txt     a sandbox: a line a fact
--   /Home/Sandboxes/Images/<image>/        an image: `Image`, `initramfs`,
--                                          and the package's `package.txt`
--
-- A running sandbox is one process, its monitor `vmm`, found at
-- `/Running/sandbox-<name>` and asked in `vmmproto.h`'s shapes. It keeps
-- its guest's console, so anybody may read it from where they left off.

local files = use("/Kosmos/Libraries/files.lua")
local regions = use("/Kosmos/Libraries/regions.lua")

-- The room for the clipboard's two rings, VMM_CLIP_ROOM in `vmmscreen.h`.
local CLIP_ROOM = 17 * 4096

local sandboxes = {}

sandboxes.ROOT = "/Home/Sandboxes"
sandboxes.IMAGES = "/Home/Sandboxes/Images"

local MB, ALIGN = 1024 * 1024, 2 * 1024 * 1024

-- Where the guest disk called `name` goes: on the sandboxes drive when one
-- is mounted with a filesystem on it, otherwise in /Home/Sandboxes. A boot
-- line can name /Sandboxes while its drive is out of the machine.
function sandboxes.disk_path(name)
  local sb = fs.read("/Sandboxes/.super")
  local drive = type(sb) == "table" and sb.formatted and "/Sandboxes" or sandboxes.ROOT

  return drive .. "/" .. name .. ".img"
end

-- The bytes free on the drive that holds `path`, or nil where it does not say.
function sandboxes.free(path)
  local sb = fs.read((path:match("^(/[^/]+)") or "/Home") .. "/.super")

  if type(sb) ~= "table" or not sb.free_blocks or not sb.block_size then return nil end
  return sb.free_blocks * sb.block_size
end

-- The time now, seconds since 1970 in UTC, for a guest's clock; 0 unknown.
local function clock_epoch()
  local dev = fs.read("/Devices/clock")

  return type(dev) == "table" and tonumber(dev.epoch) or 0
end

-- vmmproto.h
local OP_STATE, OP_READ, OP_KEYS, OP_STOP, OP_OWN = 1, 2, 3, 4, 5
local RUNNING = 1
local TEXT_MAX = 1536
local REQUEST = "<I4I4I8c" .. TEXT_MAX
local REPLY = "<I4I4i4I4I8I8I8I8I8I8I8I8I8c16" -- and the text after it
local REPLY_HEAD = string.packsize(REPLY)

-- The monitor's exit codes before its guest ran, as sentences (`vmm.c`).
local MONITOR_SAYS = {
  [11] = "it has no setup page",
  [12] = "its setup did not describe its RAM",
  [13] = "it could not map the guest's RAM",
  [14] = "couldn't lay out the guest's machine - its device tree, or its boot",
  [15] = "this machine cannot run a guest - its processor has no virtualization, or it is off",
  [16] = "there was no room for another guest",
  [17] = "Nebula refused the guest's RAM or its processor",
  [18] = "it could not start a thread on processor 0",
  [19] = "another program has its name in /Running - is it running already?",
  [20] = "it can't serve one of its folders",
  [21] = "it can't use its disk's file - is it there, and a whole number of sectors?",
  [22] = "it can't draw into its screen's region",
}

--------------------------------------------------------------------------
-- A sandbox, written down.
--------------------------------------------------------------------------

-- What a sandbox is, from its `sandbox.txt`: a line a fact, as a package's
-- manifest is. `folder` and `port` may come more than once.
function sandboxes.parse(text, name)
  local s = { name = name, image = "alpine", kind = "shell", command = "",
              processors = 1, memory = 256, starts = "by hand",
              folders = {}, ports = {}, network = "none" }

  for line in tostring(text or ""):gmatch("[^\n]+") do
    local key, value = line:match("^(%S+)%s*(.-)%s*$")

    if key == "folder" then
      s.folders[#s.folders + 1] = value
    elseif key == "port" then
      s.ports[#s.ports + 1] = value
    elseif key and key:sub(1, 1) ~= "#" then
      s[key] = value
    end
  end

  s.processors = math.tointeger(tonumber(s.processors)) or 1
  s.memory = math.tointeger(tonumber(s.memory)) or 256
  return s
end

function sandboxes.format(s)
  local lines = { "# A sandbox; docs/sandboxes.md. A line a fact." }

  for _, key in ipairs({ "image", "kind", "command", "processors", "memory", "network", "starts", "disk" }) do
    if key ~= "disk" or (s.disk or "") ~= "" then
      lines[#lines + 1] = ("%-11s %s"):format(key, tostring(s[key] or ""))
    end
  end

  for _, f in ipairs(s.folders or {}) do lines[#lines + 1] = ("%-11s %s"):format("folder", f) end
  for _, p in ipairs(s.ports or {}) do lines[#lines + 1] = ("%-11s %s"):format("port", p) end

  return table.concat(lines, "\n") .. "\n"
end

-- A name a sandbox may have: what fits `sandbox-<name>` in /Running.
function sandboxes.valid_name(name)
  return type(name) == "string" and name:match("^[%w%-]+$") ~= nil and #name <= 15
         and name ~= "Images"
end

function sandboxes.definition(name)
  local text = fs.read(sandboxes.ROOT .. "/" .. name .. "/sandbox.txt")

  if type(text) ~= "string" then return nil end

  return sandboxes.parse(text, name)
end

function sandboxes.save(s)
  if not sandboxes.valid_name(s.name) then
    return nil, "a sandbox's name is letters, digits and hyphens, at most 15"
  end

  files.make_folder(sandboxes.ROOT .. "/" .. s.name)
  return fs.write(sandboxes.ROOT .. "/" .. s.name .. "/sandbox.txt", sandboxes.format(s))
end

function sandboxes.delete(name)
  if sandboxes.state(name) then return nil, name .. " is running - stop it first" end

  return files.remove(sandboxes.ROOT .. "/" .. name)
end

--------------------------------------------------------------------------
-- Images.
--------------------------------------------------------------------------

-- The images there are: a folder each in Images with a kernel in it, its
-- title and size from its package's manifest when it came as one.
function sandboxes.images()
  local out = {}

  for _, name in ipairs(fs.list(sandboxes.IMAGES) or {}) do
    local at = sandboxes.IMAGES .. "/" .. name
    local kernel = fs.getattr(at .. "/Image")

    if kernel then
      local manifest = fs.read(at .. "/package.txt")
      local initrd = fs.getattr(at .. "/initramfs")
      local title = type(manifest) == "string" and manifest:match("\ntitle%s+([^\n]+)") or name
      local version = type(manifest) == "string" and manifest:match("\nabout%s+([^\n]+)") or ""

      out[#out + 1] = { name = name, title = title, about = version,
                        bytes = (kernel.size or 0) + (initrd and initrd.size or 0) }
    end
  end

  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

--------------------------------------------------------------------------
-- A running sandbox, asked.
--------------------------------------------------------------------------

local function ask(name, op, offset, text)
  local reply, why = fs.raw("/Running/sandbox-" .. name,
                            string.pack(REQUEST, op, #(text or ""), offset or 0,
                                        (text or ""):sub(1, TEXT_MAX)))

  if not reply or #reply < REPLY_HEAD then return nil, why end

  local err, state, code, length, at, written, ram, used, up, guest, exits, net_in, net_out, called =
    string.unpack(REPLY, reply)

  return { error = err, running = state == RUNNING, exit_code = code >= 0 and code or nil,
           text = reply:sub(REPLY_HEAD + 1, REPLY_HEAD + length), offset = at,
           written = written, ram = ram, ram_used = used, up_ticks = up, guest_ticks = guest,
           exits = exits, net_in = net_in, net_out = net_out, name = called:gsub("%z.*", "") }
end

-- How it is doing, or nil when it is not running.
function sandboxes.state(name)
  return ask(name, OP_STATE)
end

-- Its console from `offset`: the text, and where the next read starts.
function sandboxes.read(name, offset)
  local r, why = ask(name, OP_READ, offset or 0)

  if not r then return nil, why end

  return r.text, r.offset + #r.text, r
end

function sandboxes.type(name, text)
  return ask(name, OP_KEYS, 0, text)
end

-- How many processors Android is given: four on a PC that has them
-- (`cpu_arch` 2). On ARM one, where more were slower (`testing.md` 18.1255).
function sandboxes.processors()
  local info = sys.info() or {}

  return info.cpu_arch == 2 and math.min(4, info.cpus or 1) or 1
end

-- Stops it if it runs; lets its monitor go if it has ended.
function sandboxes.stop(name)
  return ask(name, OP_STOP)
end

-- The running ones, by the names /Running gives them.
function sandboxes.running()
  local out = {}

  for _, entry in ipairs(fs.list("/Running") or {}) do
    local name = tostring(entry):match("^sandbox%-(.+)$")

    if name then out[#out + 1] = name end
  end

  table.sort(out)
  return out
end

-- Every sandbox there is, defined or running, each with its state.
function sandboxes.all()
  local seen, out = {}, {}

  for _, name in ipairs(fs.list(sandboxes.ROOT) or {}) do
    local s = name ~= "Images" and sandboxes.definition(name)

    if s then
      seen[name] = true
      out[#out + 1] = s
    end
  end

  for _, name in ipairs(sandboxes.running()) do
    if not seen[name] then
      out[#out + 1] = sandboxes.parse("", name)
      out[#out].task = true
    end
  end

  for _, s in ipairs(out) do
    s.now = sandboxes.state(s.name)
  end

  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

--------------------------------------------------------------------------
-- Starting one.
--------------------------------------------------------------------------

--
-- **A folder, read**: `folder /Home/www /srv ro` in a definition, or
-- `--share /Home/www:/srv:ro` at the prompt - the folder in `/Home`, where
-- the guest sees it (`/work` unless said), and `ro` or `rw` (`rw` unless
-- said). Nil and why for one outside `/Home`.
--
function sandboxes.folder(text)
  local host, rest = tostring(text or ""):match("^(%S+)%s*(.-)$")
  local at, mode

  if host and host:find(":", 1, true) and rest == "" then
    host, at, mode = host:match("^([^:]+):?([^:]*):?([^:]*)$")
  else
    at, mode = rest:match("^(%S*)%s*(%S*)$")
  end

  host = host and host:gsub("/+$", "")

  if not host or not host:match("^/Home/[^/]") or host:find("/%.%.") then
    return nil, ("the folder must be in /Home; %s is not"):format(tostring(host))
  end

  at = (at and at ~= "") and at or "/work"

  if not at:match("^/[%w/._%-]*$") then return nil, "where the guest sees it is a path: " .. at end

  return { host = host, at = at, read_only = mode == "ro" }
end

function sandboxes.folder_text(f)
  return ("%s %s %s"):format(f.host, f.at, f.read_only and "ro" or "rw")
end

-- A port forwarded in, as a definition's `port` line or `--port` says it:
-- `8080:80` - Kosmos's 8080 carried to the guest's 80 - or `80`, the same
-- number on both sides. Its two numbers, or nil and why not.
function sandboxes.port(text)
  local from, to = tostring(text or ""):match("^%s*(%d+)%s*:?%s*(%d*)%s*$")

  from = math.tointeger(tonumber(from or ""))
  to = math.tointeger(tonumber(to ~= "" and to or "")) or from

  if not from or from < 1 or from > 65535 or to < 1 or to > 65535 then
    return nil, ("a port is a number, or Kosmos's:the guest's - not %q"):format(tostring(text))
  end

  return from, to
end

-- Bytes as hexadecimal, which a kernel's command line carries whole.
local function hex(text)
  return (text:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

--
-- **Started**: its image's kernel and initramfs read into a region that
-- becomes its RAM - through a window, so the bytes never become a Lua
-- string - a setup page saying where (`vmmproto.h`), and its monitor
-- started through the namespace (`fs.vm_start`), which registers it as
-- `/Running/sandbox-<name>`. Answers once it is found there, or nil and
-- why - the monitor's own reason when it ended before then.
--
function sandboxes.start(s)
  local image = sandboxes.IMAGES .. "/" .. tostring(s.image)
  local kernel = fs.getattr(image .. "/Image")
  local initrd = fs.getattr(image .. "/initramfs")

  if not sandboxes.valid_name(s.name) then return nil, "no such sandbox name: " .. tostring(s.name) end
  if sandboxes.state(s.name) then return nil, s.name .. " is running already" end
  if not kernel then return nil, ("no image called %s - pkg install %s"):format(s.image, s.image) end

  -- Its RAM given on touch: a page at a time as Linux or its monitor first
  -- touches it, so a sandbox given 256 MB costs what it uses.
  if (s.processors or 1) < 1 or (s.processors or 1) > 8 then
    return nil, "a sandbox has one to eight processors"
  end

  local ram_bytes = s.memory * MB
  local ram, window, setup = sys.memory(ram_bytes // 4096, "on touch"), sys.memory(64), sys.memory(1)

  if not ram or not window or not setup then
    return nil, ("no room for %d MB of RAM"):format(s.memory)
  end

  local function load(path, bytes, at)
    local done, step = 0, 64 * 4096

    while done < bytes do
      local want = math.min(step, bytes - done)

      if fs.read_into(path, window, done, want) ~= want then return false end

      sys.region_copy(ram, at + done, window, 0, want)
      done = done + want
    end

    return true
  end

  --
  -- **Which kernel, for which machine**: an arm64 `Image` - "ARM\x64" at
  -- 56 - loaded at the start of the RAM, or an x86-64 bzImage - "HdrS" at
  -- 0x202 - loaded so its protected-mode kernel is at 16 MB, its setup
  -- sectors just below (`docs/sandboxes.md` X2, `x86dev.h`). Each needs
  -- room from where it is loaded to unpack itself, and the initramfs goes
  -- after that. A kernel for the other machine is said, not tried.
  --
  if fs.read_into(image .. "/Image", window, 0, math.min(kernel.size, 4096)) ~= math.min(kernel.size, 4096) then
    return nil, "could not read " .. image .. "/Image"
  end

  local head = sys.region_read(window, 0, 4096)
  local x86 = #head >= 0x270 and head:sub(0x203, 0x206) == "HdrS"
  local on_x86 = (sys.info() or {}).cpu_arch == 2
  local kernel_at, room

  if x86 then
    local sects = head:byte(0x1f2)

    if sects == 0 then sects = 4 end

    kernel_at = 0x1000000 - (sects + 1) * 512
    room = 0x1000000 + string.unpack("<I4", head, 0x261)
  elseif head:sub(57, 60) == "ARM\x64" then
    kernel_at = 0
    room = math.max(string.unpack("<I8", head, 17), kernel.size)
  else
    return nil, image .. "/Image is not a Linux kernel this can start"
  end

  if x86 ~= on_x86 then
    return nil, ("%s is Linux for %s, and this machine is %s"):format(s.image,
      x86 and "x86-64" or "ARM", on_x86 and "x86-64" or "ARM")
  end

  if kernel_at + kernel.size > ram_bytes or not load(image .. "/Image", kernel.size, kernel_at) then
    return nil, ("%d MB is not room for %s's kernel"):format(s.memory, s.image)
  end

  local initrd_at, initrd_bytes = 0, initrd and initrd.size or 0

  if initrd_bytes > 0 then
    room = math.max(room, kernel_at + kernel.size)
    initrd_at = (room + ALIGN - 1) // ALIGN * ALIGN

    if initrd_at + initrd_bytes > ram_bytes - ALIGN or not load(image .. "/initramfs", initrd_bytes, initrd_at) then
      return nil, ("%d MB is not room for %s's kernel and initramfs"):format(s.memory, s.image)
    end
  end

  -- The guest's command and how it says it ended, on its command line: the
  -- command as hexadecimal, so its spaces and quotes are not the line's.
  local token = ("kosmos-end-%x"):format(sys.ticks() % 0x7fffffff)
  -- `quiet` and no `earlycon`: a sandbox's console is its command's, and
  -- the kernel's boot is in it only when the kernel has something to say.
  -- `psi=1`: Alpine's kernels build memory pressure in but leave it off,
  -- and Android's low-memory killer stops without it.
  local line = (x86 and "console=ttyS0" or "console=ttyAMA0") .. " quiet panic=-1 psi=1 kosmos.name=" .. s.name

  if s.command and s.command ~= "" then
    line = line .. " kosmos.run=" .. hex(s.command) .. " kosmos.end=" .. token
  end

  -- Its folders: each a `share<i>` the monitor serves, and where the guest
  -- mounts it, said on its command line.
  local shares, reach = "", {}

  for i, text in ipairs(s.folders or {}) do
    local f, why = sandboxes.folder(text)

    if not f then return nil, why end
    if i > 8 then return nil, "eight folders at most" end
    if not fs.getattr(f.host) then return nil, f.host .. " is not there" end

    reach[i] = (f.read_only and "r" or "w") .. f.host
    shares = shares .. f.host .. ("\0"):rep(256 - #f.host) .. string.pack("<I4I4", f.read_only and 1 or 0, 0)
    line = line .. (" kosmos.share%d=%s:%s"):format(i - 1, hex(f.at), f.read_only and "ro" or "rw")
  end

  -- Its network: none, or outgoing through the monitor's gateway (S4) -
  -- and its ports, Kosmos's carried to the guest's, which want the device
  -- whether or not it may reach out.
  local outgoing = s.network == "outgoing"
  local ports = ""

  for i, text in ipairs(s.ports or {}) do
    local from, to = sandboxes.port(text)

    if not from then return nil, to end
    if i > 4 then return nil, "four ports at most" end

    ports = ports .. string.pack("<I2I2", from, to)
  end

  if outgoing or #ports > 0 then line = line .. " kosmos.net=1" end

  -- Its disk (`docs/linux.md` L1): a file - in `/Sandboxes`, its own
  -- drive - the guest sees as `/dev/vda`; `:ro` after it, read only.
  local disk_path, disk_ro = nil, false

  if (s.disk or "") ~= "" then
    disk_path, disk_ro = tostring(s.disk):match("^(.-)(:ro)$")
    disk_path, disk_ro = disk_path or s.disk, disk_ro ~= nil

    local node = fs.getattr(disk_path)

    if not node then return nil, disk_path .. " is not there; `sandbox disk new` makes one" end
    if #disk_path > 255 then return nil, "the path of its disk is too long" end

    line = line .. " kosmos.disk=1"
  end

  -- Its screen (`docs/linux.md` L2): `WxH`, a width a multiple of 16 - a
  -- region made here, its header said (`vmmscreen.h`), handed to the
  -- monitor, and kept on `s.screen_region` for a window to draw from.
  local screen = nil

  if (s.screen or "") ~= "" then
    local w, h = tostring(s.screen):match("^(%d+)x(%d+)$")

    w, h = math.tointeger(tonumber(w)), math.tointeger(tonumber(h))

    if not w or not h or w < 64 or h < 64 or w > 4096 or h > 4096 or w % 16 ~= 0 then
      return nil, "a screen is WIDTHxHEIGHT, the width a multiple of 16"
    end

    -- Room for the largest it may become (`screen_most`, `WxH`), so a
    -- window resized needs no new region (`docs/linux.md` L5).
    local mw, mh = tostring(s.screen_most or ""):match("^(%d+)x(%d+)$")

    mw, mh = math.tointeger(tonumber(mw)) or w, math.tointeger(tonumber(mh)) or h
    mw, mh = math.max(mw, w), math.max(mh, h)

    if mw % 16 ~= 0 or mw > 4096 or mh > 4096 then
      return nil, "a screen's largest is WIDTHxHEIGHT, the width a multiple of 16"
    end

    -- The clipboard's rings after the pixels, on a page (`vmmscreen.h`).
    local clip = (4096 + mw * mh * 4 + 4095) // 4096 * 4096
    local region, why = regions.make(clip + CLIP_ROOM)

    if not region then return nil, why end

    sys.region_write(region.cap, 0, string.pack("<I4I4I4I4", 0x7263734b, w, h, w * 4))
    sys.region_write(region.cap, 40, string.pack("<I4I4", mw, mh))
    -- A touchscreen in place of the tablet when `pointer` is "touch".
    sys.region_write(region.cap, 56, string.pack("<I4", s.pointer == "touch" and 1 or 0))
    sys.region_write(region.cap, 60, string.pack("<I4", clip))
    screen = region
    s.screen_region = { cap = region.cap, at = region.at, width = w, height = h, clip = clip }
    line = line .. " kosmos.screen=1"
  end

  -- Words of its own for the guest's command line, `name=value` each - how
  -- Linux on Kosmos says where its modules are and whether its disk is set
  -- up yet (`docs/linux.md` L4). Not kept in `sandbox.txt`: whoever starts
  -- it says them.
  for _, word in ipairs(s.words or {}) do
    if not tostring(word):match("^kosmos%.[%w_]+=[%w]*$") then
      return nil, "a word for the guest is kosmos.NAME=VALUE, the value letters and digits"
    end

    line = line .. " " .. word
  end

  if #line > 1023 then return nil, "its command and folders are too long for a kernel's command line" end

  sys.region_write(setup, 0, string.pack("<I4I4I8I8I8I8I8", 0x4b766d6d, 5, ram_bytes,
                                          kernel_at, kernel.size, initrd_at, initrd_bytes)
                             .. line .. ("\0"):rep(1024 - #line)
                             .. s.name .. ("\0"):rep(16 - #s.name)
                             .. token .. ("\0"):rep(24 - #token)
                             .. shares .. ("\0"):rep((8 - #(s.folders or {})) * 264)
                             .. string.pack("<I4I4", outgoing and 1 or 0, 0)
                             .. ports .. ("\0"):rep(16 - #ports)
                             .. string.pack("<I8", math.tointeger(clock_epoch()) or 0)
                             .. (disk_path or "") .. ("\0"):rep(256 - #(disk_path or ""))
                             .. string.pack("<I4I4", disk_ro and 1 or 0, 0)
                             .. string.pack("<I4I4", screen and 1 or 0, 0)
                             .. string.pack("<I4I4", s.processors or 1, 0))

  local id, why = fs.vm_start(ram, setup, reach[1] and reach, outgoing or #ports > 0,
                              disk_path and (disk_ro and "r" or "w") .. disk_path, screen and screen.cap)

  -- **Its RAM let go of here**, started or not: the monitor holds its own
  -- capabilities to it and its setup, and this one kept every page the
  -- guest touched for as long as whoever started it ran - a Linux window
  -- that started Linux again kept the last one's gigabytes (the M700, 15
  -- October 2026: 2.9 GB in use with no guest running).
  sys.release(ram)
  sys.release(window)

  if not id then
    sys.release(setup)
    if screen then sys.release(screen.cap) s.screen_region = nil end
    return nil, why
  end

  -- Found in /Running, or ended first and said why - its own words, which
  -- it leaves in the setup page (`VMM_SETUP_WHY_AT`), after the sentence
  -- its exit code stands for.
  for _ = 1, 200 do
    if sandboxes.state(s.name) then
      sys.release(setup)
      if s.owned then ask(s.name, OP_OWN) end
      return id
    end

    local done, code = sys.wait(true)

    if done == id then
      local said = (sys.region_read(setup, 3584, 512) or ""):match("^([^%z]*)") or ""

      sys.release(setup)
      return nil, ("its monitor ended: %s%s"):format(MONITOR_SAYS[code] or ("code " .. tostring(code)),
                                                     said ~= "" and (" (" .. said .. ")") or "")
    end

    sys.sleep(5)
  end

  sys.release(setup)
  return nil, "its monitor never answered"
end

--
-- **A task**: an image and a command, run once and thrown away. `say` is
-- given the guest's console as it comes; answers the command's exit code,
-- and how long the sandbox took to come up and to finish, in seconds.
--
--
-- **A disk made** (`docs/linux.md` L1b): a file of `megabytes`, zeroes
-- throughout, grown a piece at a time so a disk of gigabytes is said as it
-- goes - `say(made, of)` in megabytes - rather than one call nobody hears
-- from for a minute. Zeroes, because a guest reads its whole disk and must
-- see nothing that was on the drive before. True, or nil and why.
--
function sandboxes.make_disk(path, megabytes, say)
  local mb = math.tointeger(tonumber(megabytes))
  -- 64 MB a step: a few seconds of a USB stick's writing, so what is said
  -- moves smoothly (it was 256, and a step a quarter of a minute).
  local STEP = 64

  if not mb or mb < 1 then return nil, "a disk's size is a whole number of megabytes" end
  if fs.getattr(path) then return nil, path .. " is there already" end

  for made = math.min(STEP, mb), mb + STEP - 1, STEP do
    local size = math.min(made, mb)
    local ok, why = fs.size(path, size * 1024 * 1024, size <= STEP)

    if not ok then
      fs.send(path, { type = "delete" })
      return nil, why or "the drive refused it"
    end

    if say then say(size, mb) end
    if size == mb then break end
  end

  return true
end

--
-- **What a sandbox's screen shows, in brief** (`docs/linux.md` L2): how many
-- frames the guest has flushed, and the colour of the pixel at its middle
-- as `#rrggbb` - away from the corner a console's cursor blinks in - for
-- `sandbox` to say, and a test to hold. Nil when it has no screen.
--
-- Text as hexadecimal, as a guest's command line carries anything with
-- spaces or quotes in it - for a word of `s.words`.
function sandboxes.hex(text)
  return hex(text)
end

function sandboxes.screen_probe(s)
  local r = s and s.screen_region

  if not r then return nil end

  local head = sys.region_read(r.cap, 0, 24)
  local middle = (r.height // 2) * r.width + r.width // 2
  local pixel = sys.region_read(r.cap, 4096 + middle * 4, 4)

  if not head or not pixel then return nil end

  local _, _, _, _, frames, shown = string.unpack("<I4I4I4I4I4I4", head)
  local p = string.unpack("<I4", pixel)

  return { frames = frames, shown = shown ~= 0,
           middle = ("#%06x"):format(p & 0xffffff) }
end

function sandboxes.run(image, command, memory, say, folders, network, ports, disk, screen, processors)
  local name = ("task-%d"):format(sys.ticks() % 100000)
  local s = sandboxes.parse("", name)
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local began = sys.ticks()

  s.image, s.command, s.kind, s.memory = image, command or "", "task", memory or 256
  s.processors = processors or 1
  s.owned = true
  s.folders = folders or {}
  s.network = network and "outgoing" or "none"
  s.ports = ports or {}
  s.disk = disk
  s.screen = screen

  local id, why = sandboxes.start(s)

  if not id then return nil, why end

  local up = (sys.ticks() - began) / hz
  local at, last = 0, nil

  repeat
    local text, next_at, r = sandboxes.read(name, at)

    if not text then break end

    -- The monitor's line about the guest switching itself off, and the
    -- kernel's - which `quiet` does not quieten - are what a task always
    -- does; said for a console watched, not for this.
    text = text:gsub("vmm: the guest switched itself off\n", "")
               :gsub("%[%s*[%d.]+%] reboot: Power down\n", "")

    if #text > 0 then say(text) end

    at, last = next_at, r

    if r.running or #text > 0 then sys.sleep(5) end
  until not r.running and #text == 0

  sandboxes.stop(name)                -- its monitor may go
  return last and last.exit_code or nil, up, (sys.ticks() - began) / hz, last,
         sandboxes.screen_probe(s)
end

-- Processor time the guest has had, as a share of `seconds` - for a card.
function sandboxes.busy(before, now)
  if not before or not now or now.up_ticks <= before.up_ticks then return 0 end

  return math.min(1, (now.guest_ticks - before.guest_ticks) / (now.up_ticks - before.up_ticks))
end

return sandboxes
