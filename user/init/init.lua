-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The first Lua outside the kernel, and the first servers.
--
-- One image, several roles. The kernel starts a process per role and hands
-- each exactly the capabilities that role needs; nothing here can reach
-- anything it was not given, because there is no other way to name one.

-- A process is told one word: which role it is. Its capabilities are not
-- arguments, they are already in its table, and the first one is what it was
-- started for. A spawned *thread* gets its capabilities as arguments because
-- it is created by Lua; a process is created by the kernel, which grants
-- them before it can run.
local role = ...

local CAP = 0             -- by convention, a process's first capability

local ROLE_CLIENT   = 0
local ROLE_RAMFS    = 1
local ROLE_CLIENT_B = 2
local ROLE_SELFTEST = 3   -- needs no capability: checks the language itself
local ROLE_CONSOLE  = 4
local ROLE_SHELL    = 5
-- 6 was ROLE_RELOAD, which checked hot reload against a live server.
-- Hot reload went with ramfs; the number is left unused rather than
-- reassigned, because a role number that changes meaning is how a spawn
-- ends up starting the wrong thing.
local ROLE_INIT     = 7   -- starts everything else, and outlives it

local ROLE_SPAWNTEST = 8  -- checks what a spawn may and may not pass on
local ROLE_DEVICES   = 9  -- serves /Devices: what hardware was found
local ROLE_BINFS     = 11 -- serves /bin: the programs carried in the image
local ROLE_RUNNER    = 12 -- runs one program, in an address space of its own
local ROLE_LIBFS     = 13 -- serves /Kosmos/Libraries: the libraries carried in the image
local ROLE_APPFS     = 14 -- serves /Running: what each running program exposes
local ROLE_DISKFS    = 15 -- serves /Home: the block device, and only it
local ROLE_AUDIO     = 16 -- serves /Devices/audio: the one process that may play
local ROLE_NET       = 17 -- serves /Network: the one process that holds the card
local ROLE_POWERBUTTON = 18 -- drives the power key, where there is one
local ROLE_XHCI       = 19 -- drives the USB host controllers, where there are any
local ROLE_DRIVES     = 20 -- serves /Drives: every volume on every drive
local ROLE_BACKLIGHT  = 21 -- Intel's backlight PWMs: /Devices/backlight
local ROLE_INTELGPU   = 34 -- an Intel GPU's display engine, looked at once
local ROLE_BLUETOOTH  = 35 -- the Bluetooth host stack (`bluetooth.md` B2)
-- 40 is the Wi-Fi station, `wifid` (`docs/wifi.md`): spelled where it is
-- spawned, since this chunk is at Lua's 200 locals.
local ROLE_LLM        = 36 -- /Running/llm: a language model held (`xavier.md` X3)
local ROLE_E1000      = 22 -- an Intel Ethernet controller, where there is one
local ROLE_AHCI       = 31 -- a SATA controller, where there is one
local ROLE_VMTEST     = 32 -- a guest entered and left, said (`vmtest.c`)
local ROLE_SANDBOXFS  = 33 -- serves /Sandboxes: guests' disks (`docs/linux.md` L1)
local ROLE_MODELSFS    = 37 -- serves /Models: language models (`docs/xavier.md`)
local ROLE_NOTIFY     = 23 -- serves /Notifications: what applications have said
local ROLE_SMBFS      = 24 -- shares over the network: SMB 2 and 3 (`sharing.md`)
local ROLE_KEYRING    = 25 -- the passwords Kosmos keeps, sealed (`keyring.md`)
local ROLE_TILES      = 26 -- the map's tiles from the network: /Tiles (`maps.md`)
local ROLE_WINDOWSERVER = 27 -- holds the screen, composes (`astra-display.md` D3b-2)
local ROLE_MDNSD      = 28 -- /Discovery: multicast DNS (`sharing.md` N11c)
local ROLE_SMBD       = 29 -- this machine's folders, shared over SMB (`sharing.md` N12)
local ROLE_VMM        = 30 -- a sandbox's monitor (`docs/virtualization.md` V3)
local ROLE_WGD        = 38 -- /Network/VPN: WireGuard (`docs/vpn.md` V4)
local ROLE_NTFS       = 39 -- NTFS volumes for /Drives, from ntfs.elf (`ntfsproto.h`)

--
-- **Most of these roles never reach this file.** Every server and driver
-- among them is C, and `user/init/main.c` dispatches it before the
-- interpreter is opened - `/Devices`, `/bin` and `/Kosmos/Libraries` (one
-- `binfs.c` over two arrays, the programs' emitted by `tools/progs2c.py`),
-- `/Running`, `/Home`, the console, audio and the rest - so a process
-- serving one never has a `lua_State` at all. A server runs on behalf of
-- another process and therefore does not get a collector, and the way to
-- mean that is for there to be no collector in the process, rather than a
-- promise not to allocate. The roles this file answers are the first
-- process, the shell, a program's runner, the self-test and the spawn test,
-- each an `if role ==` below, and the clients, which fall through to the
-- end.

--
-- **A program's own image** (`docs/elf.md` step 4). A program whose header
-- says `-- kosmos: image doom.elf` runs in that image - the file of that name
-- beside it - rather than in this process's own: the way a program with C in
-- it is installed rather than compiled in. The shell's `run_program` and the
-- runner's `launch` both start a program through `IMAGES.spawn`, so the two
-- ways of starting one cannot disagree about it.
--
-- The file may be tens of megabytes and a process's heap is two, so no byte
-- of it passes through Lua: its first four kilobytes are read and planned
-- (`sys.elf_plan`), and each segment is read a window at a time into one
-- scratch region and copied from there to where it belongs in the image
-- (`sys.region_copy`). A region mapped here stays mapped - a share cannot be
-- unmapped - so the image is made once a file and kept, and the next start
-- of the same file begins from it.
--
local IMAGES = { WINDOW = 256 * 1024, made = {}, window = nil,
                 -- Where it says so when it makes one: Lua's `print`, which
                 -- reaches the log from any program; the shell writes to its
                 -- console instead, and says so where it is typed.
                 say = print,
                 -- **A system image, named rather than placed** (Diego, 15
                 -- November 2026: "One WebKit image", in "/Kosmos/WebKit"):
                 -- `-- kosmos: image webkit` is the WebKit image JetSki and
                 -- Mail both run in, kept on the disk and seen read only
                 -- (`ns.mount_system_apps`). Only a name in this list is
                 -- looked up this way, and the list is in the system's
                 -- image, so a header cannot name a file a person put
                 -- somewhere.
                 SYSTEM = { webkit = "/Kosmos/WebKit/webkit.elf",
                            -- And the media family's (`docs/media.md` M6,
                            -- Diego, 23 November 2026): Video, `listen`.
                            media = "/Kosmos/Media/media.elf" } }

-- The name in a program's header, or nil. The header is the comment its file
-- opens with, blank lines and all.
-- **An image for a GPU** (Flight on the M700, 20 November 2026): a
-- program whose image links a Vulkan driver names one per driver -
-- `-- kosmos: image k3dvk.elf`, and `-- kosmos: image on intel-gpu
-- k3dvk-anv.elf` for a machine with an Intel display controller - because
-- two of Mesa's drivers cannot be linked into one image: each carries its
-- own copy of Mesa's Vulkan runtime. The machine's own line wins when the
-- machine has that GPU; the plain line is the rest's, and the one used
-- when the GPU's image is not there. Asked of the PCI bus once.
IMAGES.GPUS = {
  ["intel-gpu"] = function(d) return d.vendor == 0x8086 and (d.class >> 16) == 0x03 end,
}
local gpus_here

local function has_gpu(kind)
  if not gpus_here then
    gpus_here = {}
    for _, d in ipairs(sys.bus and sys.bus() or {}) do
      for name, is in pairs(IMAGES.GPUS) do
        if is(d) then gpus_here[name] = true end
      end
    end
  end
  return gpus_here[kind] == true
end

-- The image `path` names, and the plain one when that was a GPU's.
--
-- **`optional`** after a system image's name (`-- kosmos: image webkit
-- optional`, Mail's): a machine without that image starts the program in
-- the system's own, and the program finds out by the kit it cannot reach
-- (`docs/mailweb.md`, *When there is no WebKit*). Without the word, a
-- missing image is a program that does not start, as JetSki's is.
--
function IMAGES.named(ns, path)
  local source = ns.read(path)

  if type(source) ~= "string" then return nil end

  local plain, chosen, optional

  for line in (source .. "\n"):gmatch("(.-)\n") do
    if line ~= "" and not line:match("^%-%-") then break end

    local kind, gpu_image = line:match("^%-%-%s*kosmos:%s*image%s+on%s+(%S+)%s+(%S+)")

    if kind then
      if not chosen and IMAGES.GPUS[kind] and has_gpu(kind) then chosen = gpu_image end
    else
      local name, rest = line:match("^%-%-%s*kosmos:%s*image%s+(%S+)%s*(.-)%s*$")

      if name and not plain then
        plain = name
        optional = rest == "optional"
      end
    end
  end

  if chosen then return chosen, plain end

  return plain, nil, optional
end

-- The image `file` holds, made the first time and kept: the region and its
-- length, or nil and why - the file named, and the rule it broke.
--
-- **`pace`, when given, is called between windows** - after each one has been
-- copied into the image, so the scratch window is free again. The window
-- manager passes `coroutine.yield`: it starts an application while it keeps
-- drawing, and an installed one is eighteen megabytes read off a disk, which
-- on the M700's stick held the whole desktop still for a second (Diego, 29
-- September). Everyone else passes nothing and waits, as a command line does.
function IMAGES.load(ns, file, pace)
  local attrs = ns.getattr(file)
  local size = attrs and attrs.size

  if math.type(size) ~= "integer" or size <= 0 then
    return nil, file .. ": not there"
  end

  local key = ("%s:%d:%s"):format(file, size, tostring(attrs.mtime or ""))
  local made = IMAGES.made[key]

  if made then return made.region, made.length end

  IMAGES.window = IMAGES.window or sys.memory(IMAGES.WINDOW // 4096)

  if not IMAGES.window then return nil, "no room to read " .. file end

  local function bytes_at(offset, n)
    local got = ns.read_into(file, IMAGES.window, offset, n)

    if got ~= n then return nil end

    return sys.region_read(IMAGES.window, 0, n)
  end

  local first = bytes_at(0, math.min(size, 4096))

  if not first then return nil, "couldn't read " .. file end

  local plan, why = sys.elf_plan(first, size)

  if plan then
    plan, why = sys.elf_plan(first, size, bytes_at(plan.head, 16) or "")
  end

  if not plan then return nil, file .. ": " .. tostring(why) end

  local region = sys.memory((plan.length + 4095) // 4096)

  if not region then return nil, "no room for " .. file .. "'s image" end

  for _, seg in ipairs(plan.segments) do
    local done = 0

    while done < seg.size do
      local want = math.min(IMAGES.WINDOW, seg.size - done)

      if ns.read_into(file, IMAGES.window, seg.offset + done, want) ~= want then
        return nil, ("%s: stopped after %d bytes"):format(file, seg.offset + done)
      end

      sys.region_copy(region, seg.at + done, IMAGES.window, 0, want)
      done = done + want

      if pace then pace() end
    end
  end

  IMAGES.made[key] = { region = region, length = plan.length }

  -- Said once an image, when it is made: the next start of the same file
  -- says nothing, which is how a start from the kept one can be told apart.
  IMAGES.say(("image: made %s, %d bytes"):format(file, plan.length))
  return region, plan.length
end

-- A runner for `path`, in its own image if it names one and in this
-- process's otherwise: the child's id, or nil and why. `pace` is
-- `IMAGES.load`'s.
function IMAGES.spawn(ns, path, role, caps, flags, pace)
  local image, plain, optional = IMAGES.named(ns, path)

  if not image then
    local id, why = sys.spawn(role, caps, flags)

    return id, id == nil and ("could not start a process for it: " .. tostring(why)) or nil
  end

  local file = IMAGES.SYSTEM[image]

  if file then
    local region, length

    if optional and not ns.getattr(file) then
      IMAGES.say(("%s: %s is not here, so the system's own image"):format(path, file))
    else
      region, length = IMAGES.load(ns, file, pace)

      if not region then return nil, length end
    end

    if not region then
      local id, why = sys.spawn(role, caps, flags)

      return id, id == nil and ("could not start a process for it: " .. tostring(why)) or nil
    end

    local id, why = sys.spawn_image(region, length, role, caps, flags)

    if not id then return nil, image .. ": " .. tostring(why) end

    return id
  end

  -- **Beside its program, or in the `build` folder beside it** - where the
  -- C Kit writes a project's image (`docs/tinycc.md`, Diego's decision 4:
  -- "beside the sources in a build directory"). Nothing else: a header
  -- names no path that climbs out of its program's folder.
  local leaf = image:match("^build/([^/]+)$") or image

  if leaf:find("/", 1, true) or leaf == "." or leaf == ".." or leaf == "" then
    return nil, image .. ": an image is a file beside its program, or in its build folder"
  end

  local folder = (path:match("^(.*)/[^/]*$") or "") .. "/"
  local region, length = IMAGES.load(ns, folder .. image, pace)

  -- A GPU's image that is not there: the plain one, as a machine without
  -- that GPU would have.
  if not region and plain and not plain:find("/", 1, true) then
    image = plain
    region, length = IMAGES.load(ns, folder .. plain, pace)
  end

  if not region then return nil, length end

  local id, why = sys.spawn_image(region, length, role, caps, flags)

  if not id then return nil, image .. ": " .. tostring(why) end

  return id
end

-- Whether this process can pass the screen on to a child.
--
-- Asking for the flag on a machine with no display is refused by the
-- kernel, and a refused spawn is a program that does not start - which is
-- the whole reason this exists.
--
-- Asked through `sys.screen()`, which is the only thing the kernel will
-- answer: it reports about *this* process, not about the machine. That is
-- the right answer to the question actually being asked - "may I pass this
-- on" - and it is a different question from "is there a display", which
-- nothing here can ask.
--
-- Remembered once true, and never re-asked after that. Ownership is set at
-- spawn and never taken away (`SYS_SCREEN_TAKE` suspends the console's
-- drawing, it does not move the grant), so a true answer cannot go back to
-- false. A false one is retried, because a process can be given the screen
-- later than it started.
local screen_seen = false

local function may_pass_screen()
  if not screen_seen then
    screen_seen = sys.screen() ~= nil
  end

  return screen_seen
end

--
-- The same question about sound, and asked for the same reason.
--
-- The kernel refuses a spawn that asks to pass on authority the parent does
-- not hold, so passing SPAWN_AUDIO on a machine with no sound device does
-- not silently do nothing - it fails the spawn, and the thing that fails to
-- start is the shell.
--
-- This is the *third* time in this function. The comment beside the shell's
-- spawn already records the first two, both about the screen, and the fix
-- was this exact shape both times. Adding audio without looking at it made
-- it three, and `make test` caught it the way it caught the others: a
-- machine with no display never reached a prompt.
--
local audio_seen = nil

local function may_pass_audio()
  if audio_seen == nil then
    local i = sys.info()

    audio_seen = (i ~= nil) and (i.audio_period or 0) > 0
  end

  return audio_seen
end

--
-- And the same question about the network card, for the fourth time.
--
-- Through `sys.info` rather than `sys.net`, and that is the whole lesson of
-- this one: `sys.net` is owner-only and has to be, because a MAC is an
-- identity and whoever can read frames can read everybody's. But *whether
-- there is a card* is a fact about the machine, and the shell has to be able
-- to ask it without holding one. Asking the wrong way made every launch say
-- "this process does not hold the network card".
--
-- Cached like the other two because it cannot change while the machine runs.
--
local net_seen = nil

local function may_pass_net()
  if net_seen == nil then
    local i = sys.info()

    net_seen = (i ~= nil) and (i.net_mtu or 0) > 0
  end

  return net_seen
end

local SPAWN_CONSOLE = 1
local SPAWN_SCREEN  = 2

-- The disk. The strongest grant there is - raw sectors are every file on the
-- machine whatever any namespace says - so exactly one process gets it and
-- everything else asks that process. Same shape as the console and the
-- screen, and the reason is stronger.
local SPAWN_DISK    = 4

-- Authority over every process, for the task manager and nothing else.
-- Declared by the program, granted by whoever launches it, and refused by
-- the kernel when the launcher does not hold it itself.
local SPAWN_PROCCTL = 8
local SPAWN_AUDIO   = 16

-- The audio band (`kernel/sched.h`): a thread of this process's may put
-- itself above every program, under the scheduler's budget. What `needs
-- audio` grants - a program that makes sound - and not the device, which is
-- SPAWN_AUDIO and the audio server's alone. Not hardware, so every machine
-- has it to give.
local SPAWN_AUDIO_BAND = 128

-- Where every processor is, a tick at a time (`kernel/profile.c`): what
-- `needs profile` grants, to `profile` and to whatever starts it. Not
-- hardware, so every machine has it to give.
local SPAWN_PROFILE = 256

-- The network card. The disk's grant, pointed outwards: a process that can
-- put a raw frame on the wire can claim any address on the network and read
-- every frame that reaches the machine, whatever any namespace says. So one
-- process gets it - the stack - and everything else asks that one.
local SPAWN_NET     = 32

-- Hardware itself: the right to be told where a device is, map its
-- registers and claim its interrupt. The kernel gives it to init alone, and
-- init passes it to a driver - never to anything that merely wants to talk
-- to one, which asks the driver instead.
local SPAWN_DEVICES = 64

local function line(s) sys.write(s .. "\n") end

--------------------------------------------------------------------------
-- Text on its way to the console, in pieces if it has to be.
--
-- A message is 2048 bytes. `ns.read` already assembles a value that spans
-- several; this is the other direction, and it was missing - `cat` on a
-- four-kilobyte program read it back perfectly and then died trying to
-- print it.
--
-- Splitting belongs here and not in `ns.write`, because a console is a
-- stream and a file is not: two writes to /Devices/console are one line after
-- another, and two writes to /Temporary/notes are the second replacing the
-- first. Only the caller knows which it meant.
--------------------------------------------------------------------------
local CONSOLE_CHUNK = 1400

--------------------------------------------------------------------------
-- The colours a console program may ask for, by name.
--
-- The wire carries 0xAARRGGBB and nothing else, so this is resolved on the
-- way out rather than travelling as a name. That is a decision and not a
-- shortcut: **a console program has no theme.** It never loads `ui.lua`,
-- and the console it is writing to may be the kernel's, which exists before
-- the desktop and has no palette to consult. Sending a name would mean
-- every reader of the protocol carrying a table like this one, and the
-- kernel is not going to.
--
-- The names and values are the theme's dark palette, because a console is
-- dark in both themes - `console` is 0xff0b0b0b either way.
--
-- What this gives up, and it is worth naming: output does not follow the
-- theme when it changes. If that turns out to matter, the field is already
-- the right width to carry a name instead, and the decision moves rather
-- than the protocol.
--------------------------------------------------------------------------
local CONSOLE_COLOURS = {
  text   = 0xffd8d8d8,          -- what the console draws in anyway
  dim    = 0xff8b949e,
  good   = 0xff3fb950,
  bad    = 0xffda3633,
  accent = 0xff1f6feb,
  tab    = 0xffffc700,          -- the BeOS yellow
  ring   = 0xff58a6ff,
}

--
-- A colour argument, however it was spelled. `nil` and an unknown name both
-- come back as 0, which every reader takes to mean "the console's own" - so
-- a typo is plain text rather than an error, which is the right failure for
-- something whose whole job is decoration.
--
local function colour_of(want)
  if type(want) == "number" then return want end
  return CONSOLE_COLOURS[want] or 0
end

local function write_text(ns, path, text, colour)
  if #text <= CONSOLE_CHUNK then
    return ns.write(path, text, colour)
  end

  local at = 1

  while at <= #text do
    local piece = text:sub(at, at + CONSOLE_CHUNK - 1)
    local ok, err = ns.write(path, piece, colour)

    if not ok then return nil, err end
    at = at + #piece
  end

  return true
end

--
-- No `describe_machine` here: `user/servers/devices.c` decodes the ID
-- registers now, and this was the same three tables and the same MIDR
-- arithmetic left behind when the devices server moved to C.
--
-- The division it was written to demonstrate is unchanged and is worth
-- restating, because it is the reason none of this is in the kernel:
-- `sys.info()` hands back raw ID registers and decodes nothing, so a
-- processor the kernel has never heard of gets described properly without
-- the kernel changing. What moved is which side of the syscall the lookup
-- table lives on, not whether the kernel holds one.
--

--------------------------------------------------------------------------
-- The protocol, which is now two protocols with one vocabulary.
--
-- design.md 4.4: `list`, `read`, `write`, `getattr`, `setattr`, over typed
-- records rather than byte streams. `read` returns a value and not a string,
-- which is the whole point - `fs.read("/Devices/temp")` gives `{ celsius = 47.2 }`
-- rather than "47200\n" for whoever asked to parse.
--
-- **What carries those verbs depends on who answers**, and that is the
-- change this file has been through. Every system server is C and takes a
-- *declared struct* - `/Devices`, `/Kosmos`, `/Running`, `/Temporary`,
-- `/Home` and the rest - each with a header in `user/include/` that both
-- sides compile against. A mount names which, and `request` below branches
-- on it.
--
-- Only applications' own names in `/Running` still take a table with a
-- `type`, and design.md 14 makes that field mandatory: with no static
-- types, a message that does not say what it is becomes a silent nil three
-- layers down. The window manager and application scripting speak this way
-- and always will - their vocabularies are open, which is exactly when a
-- table is right.
--
-- The two are not a compromise between them. A struct is for a boundary
-- where the shape is agreed and a caller being wrong should be impossible to
-- express; a table is for one where the shape is the caller's to choose.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- /Temporary is `user/servers/ramfs.c`, and `main.c` dispatches role 1 to it
-- before the interpreter is opened.
--
-- The seventh and last to move, and the only one whose conversion cost a
-- feature rather than only buying one. ramfs was what `ROLE_RELOAD`
-- reloaded and what `help("demos")` let you watch being reloaded, so with
-- it in C there is no server left whose code can be replaced while it runs.
-- Hot reload is gone from this system, deliberately - `design.md` records
-- the decision, and the honest word is *removed* rather than *outranked*.
--
-- What the C one does differently, beyond having no collector: it keeps a
-- flat table of paths instead of a tree plus a path map. The Lua version
-- held both and kept them in step by hand, which meant `write` had to
-- remember to touch two representations of one fact. A directory is now a
-- path with no value, and listing is a scan for children.
--

--------------------------------------------------------------------------
-- /Devices, which is C and speaks `devproto.h`.
--
-- **Out here, not inside the namespace**, since 27 September: the disk
-- server has no namespace and is handed the devices endpoint to read the
-- clock from (`roadmap.md` 6za step b), and a second copy of these layouts
-- would be a third place `devproto.h` is written. The namespace and the
-- disk server both ask through this one.
--------------------------------------------------------------------------

local DEV_REQUEST = "<I4c20"          -- op, name[20]
local DEV_FIELD   = "<I8I4c20c48"     -- number, kind, name[20], text[48]
local DEV_FIELD_BYTES = 80
local DEV_HEAD    = "<I4I4"           -- error, count

assert(#string.pack(DEV_REQUEST, 0, "") == 24,
       "namespace: the /Devices request layout does not match devproto.h")
assert(#string.pack(DEV_FIELD, 0, 0, "", "") == DEV_FIELD_BYTES,
       "namespace: the /Devices field layout does not match devproto.h")

local DEV_OPS = { list = 1, read = 2, getattr = 3,
                  errors = { "the kernel would not say", "no such device",
                             "the devices server did not understand that" } }

--
-- Which radio the Wi-Fi station drives, found rather than named: an Intel
-- card when the PCI bus has one, and otherwise a USB dongle when one is
-- plugged in. `opt/kosmos/wifi` overrides it (`simulated`, `usb`, `intel`,
-- or `off`, which returns nil).
--
local function wifi_radio()
  local word = sys.boot and sys.boot("opt/kosmos/wifi")

  if word then return word ~= "off" and word or nil end

  for _, d in ipairs(sys.bus and sys.bus() or {}) do
    if d.vendor == 0x8086 and ((d.class or 0) >> 8) == 0x0280 then return "intel+usb" end
  end

  return "usb"
end

local function trim(s) return (s:gsub("%z.*$", "")) end

local function dev_request(capability, op, rest)
  local code = DEV_OPS[op]

  if not code then
    return nil, "no such operation: " .. tostring(op)
  end

  --
  -- A name longer than the field is no device the server holds, and is
  -- answered as one. `string.pack` would raise instead - ending whoever
  -- asked with a line about packing - and cutting the name could find a
  -- different device that shares its first twenty bytes.
  --
  if #(rest or "") > 20 then return nil, DEV_OPS.errors[2] end

  local reply, why = sys.call_raw(capability,
                                  string.pack(DEV_REQUEST, code, rest or ""))

  if not reply then return nil, tostring(why) end

  if #reply < 8 then return nil, "a /Devices reply of the wrong size" end

  local err, count = string.unpack(DEV_HEAD, reply)

  if err ~= 0 then
    return nil, DEV_OPS.errors[err] or ("device error " .. tostring(err))
  end

  local names, value = {}, {}

  for i = 1, count do
    local at = 8 + (i - 1) * DEV_FIELD_BYTES + 1
    local number, kind, name, text = string.unpack(DEV_FIELD, reply, at)

    name = trim(name)
    names[i] = name
    value[name] = (kind == 1) and trim(text) or number
  end

  if op == "list" then return { ok = true, entries = names } end
  if op == "getattr" then return { ok = true, attrs = value } end

  return { ok = true, value = value }
end

--------------------------------------------------------------------------
-- The client side of the protocol: a namespace.
--
-- design.md 2: what a process has not mounted does not exist. Not permission
-- denied - no such path. That falls out of this being a lookup rather than a
-- check: an unmounted prefix matches nothing, so there is nothing to deny.
--
-- The mount table lives in the process, which is what makes the namespace
-- per process rather than global. Two processes can mount the same server at
-- different names, and neither can see the other's.
--------------------------------------------------------------------------

-- The windows System Monitor's pages replaced, and the page each name opens
-- (`ns.program`; `docs/sysmonitor.md` S9).
local RETIRED_WINDOWS = {
  procs = "processes", gpumon = "gpu", diskmon = "disks", netmon = "network",
}

local function new_namespace()
  local mounts = {}
  local mount_at = {}       -- the same mounts, by `key`

  local ns = {}

  --
  -- **A name is found whatever its case, and keeps the case it was given**
  -- (`roadmap.md` 6s): `/HOME/notes.txt` reaches the mount at `/Home`, and
  -- what is left of the path goes to the server as it was typed, for the
  -- server to fold in its own way. `key` is a mount's prefix folded once,
  -- when it is mounted, so a lookup folds only the path it is asked about,
  -- and once.
  --
  local function fold(path) return path:lower() end

  -- `path` is `prefix`, or inside it, whatever the case of either.
  local function within(path, key)
    local p = fold(path)

    return p == key or p:sub(1, #key + 1) == key .. "/"
  end

  --
  -- `root` is which part of the server appears here. Left out, the whole
  -- of it does, which is what every mount did before subtrees existed.
  --
  -- `proto` is which protocol the server speaks, and **a server in C always
  -- has one**: left out means a server that takes tables, and the namespace
  -- will send it tables. `request` refuses a table to any protocol it does
  -- not route.
  --
  --
  -- `also` is a second server behind the same name, asked about what is
  -- under it rather than about the name itself: smbfs beside the stack at
  -- `/Network` (`docs/sharing.md`, *`/Network` is already somebody's*).
  -- Only the `share_*` calls below take it.
  --
  function ns.mount(prefix, capability, root, proto, also, readonly)
    --
    -- Mounting over a prefix replaces what was there.
    --
    -- Without this, two mounts at the same path both sit in the table and
    -- which one answers depends on how `table.sort` happens to order two
    -- equal keys - and Lua's sort is not stable, so it can differ between
    -- runs of the same program.
    --
    -- The case that needs it is a terminal: it hands its child a
    -- `/Devices/console` of its own, and the child's runner has already mounted
    -- the real one there. The child must get exactly one console and it
    -- must be the terminal's.
    --
    for i, m in ipairs(mounts) do
      if m.key == fold(prefix) then
        table.remove(mounts, i)
        break
      end
    end

    local m = { prefix = prefix, key = fold(prefix), cap = capability,
                root = root, proto = proto, also = also, readonly = readonly }

    mounts[#mounts + 1] = m
    mount_at[m.key] = m

    -- Longest prefix first, so /a/b wins over /a regardless of mount order.
    table.sort(mounts, function(x, y) return #x.prefix > #y.prefix end)
  end

  --
  -- **The applications Kosmos carries on the disk** (Diego, 15 November
  -- 2026: "System app on disk", then "/Home/System, seen as /Kosmos").
  -- JetSki is 170 MB, and the system's image is held whole in memory, so it
  -- is not linked in: it is on the disk in `/Home/System/Apps/JetSki`, put
  -- there by the stick's build or, on a netboot, fetched from the package
  -- server when the disk's copy is missing or from another build
  -- (`systemapps`). Every program sees it here, as part of Kosmos and read
  -- only. A name in this list whose folder is not on the disk is a path
  -- that does not exist, as any other.
  --
  -- `/Home/System` is still reachable through `/Home`, as all of `/Home` is
  -- to every program today (`layout.md` §3, *the column is the drawing*).
  --
  -- **And Kosmos's WebKit** (Diego, 15 November 2026: "One WebKit image",
  -- "/Kosmos/WebKit"): the image JetSki and Mail both run in, with Web
  -- Inspector's pages, in `/Home/System/WebKit` and seen as `/Kosmos/WebKit`
  -- (`docs/mailweb.md`). A program names it `-- kosmos: image webkit`
  -- (`IMAGES.SYSTEM`).
  --
  ns.SYSTEM_APPS = { "JetSki", "Video", "Music", "Paint" }

  function ns.mount_system_apps(disk)
    for _, name in ipairs(ns.SYSTEM_APPS) do
      ns.mount("/Kosmos/Apps/" .. name, disk, "/Home/System/Apps/" .. name, "disk", nil, true)
    end

    ns.mount("/Kosmos/WebKit", disk, "/Home/System/WebKit", "disk", nil, true)
    ns.mount("/Kosmos/Media", disk, "/Home/System/Media", "disk", nil, true)
  end

  --
  -- Directories whose children are looked up when they are first used.
  --
  -- `/Running` is one: an application registers itself while it runs, so what is
  -- under there changes as programs come and go and cannot be mounted ahead
  -- of time. Asking the registry for a name and mounting what comes back is
  -- how that is done without a global tree - the answer is a capability, and
  -- what a capability is for is being held.
  --
  -- The registry is not asked to *forward*. It hands over the endpoint and
  -- steps out of the way, so a hung application blocks whoever chose to talk
  -- to it and nobody else. A registry that forwarded would be a single
  -- process every application could stop.
  --
  local autos = {}

  -- The names `lookup_into` mounted, by their folded prefix: what a registry
  -- said once, which `forget_if_gone` drops when it stops being true.
  local looked_up = {}

  local function lookup_into(prefix, cap, path)
    local name = path:sub(#prefix + 2):match("^([^/]+)")

    if not name then return nil end

    --
    -- Raw, because `/Running` is C. The capability comes back beside the bytes
    -- as it always did: `sys.call_raw` returns the reply's payload and the
    -- endpoint travels in the message rather than in it.
    --
    --
    -- Cut to the 23 bytes a registered name keeps, as `app_request` cuts it,
    -- so a window registered under a long title is found by that title -
    -- and `string.pack` never sees a string longer than its field.
    --
    local reply, got = sys.call_raw(cap, string.pack("<I4c24I4", 2, name:sub(1, 23), 0))

    if not reply or #reply < 4 or string.unpack("<I4", reply) ~= 0
       or not got or got < 0 then
      return nil
    end

    ns.mount(prefix .. "/" .. name, got)
    looked_up[fold(prefix .. "/" .. name)] = true
    return true
  end


  -- The deepest mount holding `path`: its whole path looked up, then each
  -- folder above it.
  local function match(path)
    local key = fold(path)

    while key do
      local m = mount_at[key]

      if m then
        local rest = path:sub(#m.prefix + 1)

        if rest == "" then rest = "/" end

        -- A mount may name a *subtree* of what the server holds: `/Home`
        -- is the disk's `/Home` folder rather than the whole of it, and
        -- one disk could appear at several places without several
        -- servers - which is what made the layout in `layout.md` possible
        -- with one disk and one server.
        --
        -- Prepended here rather than by the server, because the server has
        -- no idea what anybody mounted it as and should not: it answers
        -- about paths in its own space, and this is the one place that
        -- knows how this process's names map onto them.
        if m.root then
          rest = (rest == "/") and m.root or (m.root .. rest)
        end

        return m.cap, rest, m.prefix, m.proto, m.root, m.also, m.readonly
      end

      key = key:match("^(.*)/")
    end

    return nil
  end

  --
  -- **A name looked up is forgotten when what it named has gone.**
  --
  -- `resolve` below looks a registry's name up once and mounts it, so a
  -- program that keeps running keeps the capability it was given - for the
  -- process that was there then. When that process ends and another takes
  -- the name, every call from here went to the dead endpoint and failed:
  -- Preferences, open the whole time, moved the Deskbar to the bottom once
  -- and never again, because the Deskbar it moved had started itself again
  -- (Diego, 3 October: "it changes only one time and then does not change
  -- any more times"). `setprop`, new each time, looked the name up fresh.
  --
  -- So a call that finds the endpoint gone drops the mount and gives the
  -- capability back, and the caller asks once more - which looks the name
  -- up again. Only for names a registry gave: a mount somebody made by hand
  -- is theirs to replace.
  --
  local function forget_if_gone(path, err)
    if err ~= "no such capability" and err ~= "the endpoint no longer exists" then
      return false
    end

    local _, _, prefix = match(path)
    local key = prefix and fold(prefix)

    if not key or not looked_up[key] then return false end

    looked_up[key] = nil

    for i, m in ipairs(mounts) do
      if m.key == key then
        table.remove(mounts, i)
        mount_at[key] = nil
        pcall(sys.release, m.cap)
        break
      end
    end

    return true
  end

  local function resolve(path)
    --
    -- A registry is asked *before* the answer is taken, not after it fails.
    --
    -- The first version only looked a name up when nothing matched, and
    -- nothing ever failed to match: `/Running` is mounted, so `/Running/gallery` hit
    -- the registry itself with `/gallery` left over, and the registry was
    -- asked to read a property it has never heard of. The symptom was a
    -- clean, wrong answer - "no such operation: write" from a directory.
    --
    -- So: if the deepest thing matching is a registry and there is more path
    -- after it, look the child up. The mount that produces is longer, so the
    -- ordinary longest-prefix rule picks it from then on and this costs one
    -- exchange the first time and nothing afterwards.
    --
    local cap, rest, prefix, proto, root, also, readonly = match(path)

    for _, a in ipairs(autos) do
      if prefix == a.prefix and rest ~= "/" then
        if lookup_into(a.prefix, a.cap, path) then
          return match(path)
        end

        --
        -- It is not registered, and the registry is not a substitute for it.
        --
        -- The paragraph above fixed the case where the lookup *succeeds*.
        -- This is the same bug on the other branch, and it survived because
        -- it only shows when a name is absent: falling through here returns
        -- the registry's own mount, so asking a desktop that is not running
        -- to start profiling came back "no such operation: profile" - a
        -- clean, wrong answer from a directory, which is the exact sentence
        -- the comment above was written about.
        --
        -- `design.md` 2 says what the answer is. Nothing was denied; there
        -- is no such path in this process's world, and saying so lets a
        -- caller tell "you have no window manager" from "your window
        -- manager said no".
        --
        return nil
      end
    end

    if cap then return cap, rest, prefix, proto, root, also, readonly end

    -- Nothing matched at all. Still worth asking, for a registry mounted
    -- somewhere this path only partly overlaps.
    for _, a in ipairs(autos) do
      if within(path, fold(a.prefix)) and fold(path) ~= fold(a.prefix) then
        if lookup_into(a.prefix, a.cap, path) then
          return match(path)
        end
      end
    end

    return nil
  end

  --
  -- Mounts `capability` at `prefix`, and says that names under it are to be
  -- looked up rather than known in advance.
  --
  --
  -- **A path in its mount's own spelling** (`roadmap.md` 6s): `/home/x` is
  -- `/Home/x`, answered from the mount table without asking a server. What
  -- follows the mount keeps the case it was typed in - that part is the
  -- server's, and spelling it would be a walk. A path a person types comes
  -- through here (`files.abs`, `cd`), so one compared with the system's own
  -- - the Trash, the Desktop - is written the way they are.
  --
  function ns.canonical(path)
    path = tostring(path or "")

    for _, m in ipairs(mounts) do
      if within(path, m.key) then
        return m.prefix .. path:sub(#m.prefix + 1)
      end
    end

    return path
  end

  --
  -- **A program's file by its name** (`roadmap.md` 6s c2): in `/Kosmos/Apps`
  -- or `/Kosmos/Programs`, whichever holds it - a name is in one of the two,
  -- as its header decides, so the order asked in never changes the answer.
  -- A name with a slash is a path already. Here rather than in a library
  -- because every program has its namespace as `fs` and the shell has it as
  -- `ns`, so the prompt, the window manager and a launcher ask the same
  -- question the same way, with nothing to load; `/Kosmos/Programs/<name>`
  -- when neither has it, for the refusal to name.
  --
  function ns.program(name)
    name = tostring(name or "")

    -- A launcher or a startup list written before `/bin` was split, on 27
    -- September, says `/bin/clock.lua`: the program of that name, wherever
    -- it is now. A person's file is not rewritten to say it.
    name = name:match("^/[Bb][Ii][Nn]/([^/]+)%.lua$") or name

    -- **And Editor, which is Text Editor** since 28 September (`roadmap.md`
    -- 6zs): a launcher or a startup list that says `editor` starts it, the
    -- same way, rather than being rewritten.
    if name == "editor" then name = "texteditor" end

    --
    -- **And the four windows System Monitor replaced** (`docs/sysmonitor.md`
    -- S9, decision 3): Process Viewer, GPU Monitor, Disk Monitor and Network
    -- Monitor are its pages now, so their names - at the prompt, in `open`,
    -- in a launcher or a startup list a person wrote, by name or by the file
    -- they had - start System Monitor on that page. The page is the second
    -- answer, for whoever starts it to put before the words.
    --
    local page = RETIRED_WINDOWS[name:match("^/Kosmos/Apps/(%w+)%.lua$") or name]

    if page then return "/Kosmos/Apps/sysmon.lua", page end

    if name:sub(1, 1) == "/" then return name end

    for _, dir in ipairs({ "/Kosmos/Apps", "/Kosmos/Programs" }) do
      local path = dir .. "/" .. name .. ".lua"

      if ns.getattr(path) then return path end
    end

    -- **A system application on the disk**: `/Kosmos/Apps/JetSki/jetski.lua`
    -- for `jetski` (`ns.SYSTEM_APPS`).
    for _, folder in ipairs(ns.SYSTEM_APPS or {}) do
      if folder:lower() == name:lower() then
        local path = "/Kosmos/Apps/" .. folder .. "/" .. folder:lower() .. ".lua"

        if ns.getattr(path) then return path end
      end
    end

    --
    -- **And an installed application** (`docs/elf.md` step 5): one folder
    -- in `/Home/Apps`, its program the Lua file named after it -
    -- `/Home/Apps/Doom/doom.lua` for `doom`, whatever the folder's case.
    --
    if name:match("^[%w_%-]+$") then
      local path = "/Home/Apps/" .. name .. "/" .. name .. ".lua"

      if ns.getattr(path) then return path end
    end

    return "/Kosmos/Programs/" .. name .. ".lua"
  end

  function ns.mount_registry(prefix, capability, proto)
    ns.mount(prefix, capability, nil, proto)
    autos[#autos + 1] = { prefix = prefix, cap = capability }
  end

  --
  -- **A name of this process's own, answered in this process** (`roadmap.md`
  -- 6zb). A window registers its title under `/Running` with an endpoint it
  -- drains between frames, and `/Running/Tracker` is reached by calling that
  -- endpoint - so Tracker opening its own name called itself, and waited
  -- for an answer only it could give. The kernel cannot tell a call to
  -- yourself from any other; the process can. So the window says which name
  -- is its own and how it answers, and a request for anything under that
  -- name is handed to it here, as `/Kosmos/Kits` is answered here. `nil`
  -- takes the name back.
  --
  local own = {}

  function ns.answer_here(path, answer)
    own[fold(tostring(path))] = answer
  end

  -- The reply, when `prefix` is a name of this process's own; nothing
  -- otherwise, and the request goes out as it always did.
  local function answered_here(prefix, req)
    local answer = prefix and own[fold(prefix)]

    if not answer then return nil end

    local ok, reply = pcall(answer, req)

    if not ok then return { ok = false, error = tostring(reply) } end

    return reply or { ok = false, error = "no answer" }
  end

  -- `pass` is a capability travelling with the request, which the kernel
  -- translates into the server's own index for the same object. It is how
  -- a buffer is handed over for a large read: the pages, not the bytes.
  --------------------------------------------------------------------------
  -- Servers that speak a struct rather than a table.
  --
  -- **Every system server does, since `/Home` moved on 29 September.** A
  -- mount says which protocol the server on the other side speaks, and this
  -- kit packs accordingly. The only mounts without one are applications'
  -- own names in `/Running`, which take tables and always will: what a
  -- window answers is the application's to choose, which is exactly when a
  -- table is right.
  --
  -- It lives here because this is the client half of the boundary: the
  -- namespace is the kit that knows how to talk to servers, so knowing that
  -- one of them wants 24 bytes of struct is exactly its business.
  --
  -- The layouts mirror `user/include/devproto.h`, which is the second and
  -- last place they are written. The asserts below are what stands in for
  -- the single implementation `serialize.h` argues for - a size that has
  -- drifted fails here, at load, rather than in a device tree of plausible
  -- nonsense.
  --------------------------------------------------------------------------

  --------------------------------------------------------------------------
  -- /Drives: every volume on every drive (USB step 6b, `docs/drivewrite.md`).
  --
  -- `user/servers/drives.c` is the server and `drivesproto.h` the shapes.
  --
  -- **The sizes are the compiler's, not arithmetic done here.** Every field
  -- below was measured with `offsetof` against `drivesproto.h` before these
  -- formats were written: 280, 1056, 104 and 80 bytes. Lua packs without
  -- alignment and C pads, so the two agree only by luck unless somebody
  -- checks - and the asserts are what turn luck into a load-time failure.
  --------------------------------------------------------------------------

  local DRIVES_REQUEST = "<I4I4I8I4I4c256"    -- op, offset, at, length, _, path
  local DRIVES_REPLY   = "<I4I4I4I4I8I4I4c1024"
  -- ..., readable, id_kind, id, then first, sectors, table, part_type,
  -- type_guid, block_size, role, reserved, label, detail.
  local DRIVES_VOLUME  = "<c64I4I4I8I8I4I4I4I4c16I8I8I4I4c16I4I2I2c40c48"
  local DRIVES_VOLUME_BYTES = 256
  local DRIVES_ENTRY   = "<c64I8I4I4"

  assert(#string.pack(DRIVES_REQUEST, 0, 0, 0, 0, 0, "") == 280,
         "namespace: the /Drives request layout does not match drivesproto.h")
  assert(#string.pack(DRIVES_REPLY, 0, 0, 0, 0, 0, 0, 0, "") == 1056,
         "namespace: the /Drives reply layout does not match drivesproto.h")
  assert(#string.pack(DRIVES_VOLUME, "", 0, 0, 0, 0, 0, 0, 0, 0, "",
                     0, 0, 0, 0, "", 0, 0, 0, "", "")
         == DRIVES_VOLUME_BYTES,
         "namespace: the /Drives volume layout does not match drivesproto.h")
  assert(#string.pack(DRIVES_ENTRY, "", 0, 0, 0) == 80,
         "namespace: the /Drives entry layout does not match drivesproto.h")

  -- Cut to the field and zero-padded to it. `string.pack`'s `c` raises on a
  -- string longer than the field, and the namespace already has a `fixed`
  -- for this - but that one is declared six hundred lines further down, so
  -- at this point the name is a nil global rather than the function. Its
  -- own, beside the constants it pads to.
  local function drives_fixed(text, n)
    text = tostring(text or "")

    if #text >= n then return text:sub(1, n) end

    return text .. string.rep("\0", n - #text)
  end

  --
  -- **A drive's `.device`, as a table**, from the `struct disk_device` every
  -- drive's server answers it in (`deviceproto.h`; Disk Monitor's D1):
  -- `/Home`'s and a share's in the disk protocol, a stick's in the drive
  -- server's, `/Temporary`'s in its own - one shape, read in one place.
  --
  local DEVICE_COUNTS = "<" .. string.rep("I8", 12)

  local function device_counts(blob)
    local d = { string.unpack(DEVICE_COUNTS, blob) }

    return {
      reads = d[1], writes = d[2], read_bytes = d[3], write_bytes = d[4],
      read_counter_ticks = d[5], write_counter_ticks = d[6],
      cache_hits = d[7], cache_misses = d[8],
      -- A share's (`deviceproto.h`): what the network was asked.
      requests = d[9], listings = d[10], listing_requests = d[11],
      listing_counter_ticks = d[12],
    }
  end

  --
  -- **A drive's `.programs`, as a list**: every page a server answers, from
  -- row 0 until it says no more follow, each `struct disk_program`
  -- (`deviceproto.h`; Disk Monitor's D2) a table. `fetch(from)` asks one
  -- page of whichever server it is, and gives back its bytes, how many
  -- rows and whether more follow.
  --
  local DEVICE_PROGRAM = "<I4I4I8I8I8I8c64"
  local DEVICE_PROGRAM_BYTES = string.packsize(DEVICE_PROGRAM)

  local function device_programs(fetch)
    local out, from = {}, 0

    repeat
      local blob, count, more = fetch(from)

      if not blob then return nil, count end

      for i = 1, count do
        local process, _, reads, writes, read_bytes, write_bytes, last =
          string.unpack(DEVICE_PROGRAM, blob, (i - 1) * DEVICE_PROGRAM_BYTES + 1)

        out[#out + 1] = { process = process, reads = reads, writes = writes,
                          read_bytes = read_bytes, write_bytes = write_bytes,
                          last = (last:gsub("%z.*$", "")) }
      end

      from = from + count
    until not more or count == 0

    return out
  end

  local DRIVES_OPS = { volumes = 1, list = 2, read = 3, getattr = 4, device = 5,
                       programs = 6, write = 8, mkdir = 9, delete = 10,
                       rename = 11, eject = 12 }
  local DRIVES_REGION, DRIVES_CREATE, DRIVES_EMPTY = 1, 2, 4
  local DRIVES_PATH_MAX, DRIVES_DATA_MAX = 256, 1024
  local DRIVES_ENTRIES_MAX, DRIVES_VOLUMES_MAX = 12, 4

  -- What a partition is to Kosmos, `drivesproto.h`'s DRIVES_ROLE_*: nil
  -- for a person's, or anything the server has nothing more to say about.
  local DRIVES_ROLE_NAMES = { "firmware", "machine", "home", "sandboxes", "models",
                              "held", "kosmos" }
  local DRIVES_FS_NAMES = { [0] = "none", "FAT16", "FAT32", "kfs", "unknown", "exFAT",
                            "NTFS", "BitLocker", "HFS+", "APFS", "FAT12", "ext2",
                            "ext3", "ext4", "HFS", "XFS", "Btrfs", "ReFS", "F2FS",
                            "ISO 9660", "UDF", "LUKS", "swap", "JFS" }

  local DRIVES_ERRORS = {
    [1] = "no such path",
    [2] = "not a directory",
    [3] = "the drive server did not understand that",
    [4] = "the drive would not read",
    [5] = "a filesystem this cannot read",
    [6] = "the volume is damaged",
    [7] = "the drive server couldn't use that region",
    [8] = "you can't change this drive",
    [9] = "something by that name is already there",
    [10] = "the drive is full",
    [11] = "a name this drive cannot hold",
    [12] = "the drive cannot hold a file that big",
    [13] = "the folder is not empty",
    [14] = "that is a folder",
    [15] = "a write past the end of the file",
    [16] = "you can't move a folder into itself",
    [17] = "the drive would not write",
    [18] = "no memory",
    [19] = "a rename cannot cross a drive",
    [20] = "Kosmos is running from this drive",
  }

  --
  -- **The most a plain read of `/Drives` brings in one go**: the first
  -- kilobyte in the reply, as before, and the rest of a megabyte into a
  -- region made for it and let go again - so `fs.read` of a file on a stick
  -- is a round trip a megabyte rather than a kilobyte, and `fs.chunks`
  -- still never holds more than this at once.
  --
  local DRIVES_PIECE_MOST = 1024 * 1024


  --
  -- **A volume's identity, as text that says what it is.** Sixteen bytes
  -- and a kind arrive; what a shortcut stores has to read as itself without
  -- the reader knowing `drivesproto.h`, so the kind is written into it:
  -- `fat:1A2B-3C4D`, the serial as Windows' `vol` prints it, or
  -- `gpt:BA231D95-9576-4349-A359-1D3FD2B045D8`, the same form a stick's own
  -- command line already names its `/Home` partition by. A GUID's first
  -- three fields are little-endian on disk and its last two are not.
  --
  local function hex(bytes)
    return (bytes:gsub(".", function(c) return ("%02X"):format(c:byte()) end))
  end

  local function drives_id(kind, raw)
    if kind == 1 then
      local serial = string.unpack("<I4", raw)

      return ("fat:%04X-%04X"):format(serial >> 16, serial & 0xffff)
    elseif kind == 2 then
      local a, b, c = string.unpack("<I4I2I2", raw)

      return ("gpt:%08X-%04X-%04X-%s-%s"):format(a, b, c,
                                                 hex(raw:sub(9, 10)),
                                                 hex(raw:sub(11, 16)))
    elseif kind == 3 then
      -- NTFS's serial is 64 bits; Windows' `vol` prints its low half as
      -- XXXX-XXXX, and the whole is written here, high half first.
      return "ntfs:" .. hex(raw:sub(1, 8):reverse())
    elseif kind == 4 then
      -- A filesystem's UUID, written as its own tools print it.
      return ("uuid:%s-%s-%s-%s-%s"):format(hex(raw:sub(1, 4)), hex(raw:sub(5, 6)),
                                            hex(raw:sub(7, 8)), hex(raw:sub(9, 10)),
                                            hex(raw:sub(11, 16)))
    end

    return nil
  end

  --
  -- A request to the drive server, and its answer.
  --
  -- `drives_change` makes the changes, and this asks for everything else.
  --
  local function drives_send(capability, op, rest, at, length, flags, data, pass)
    if #(rest or "") > DRIVES_PATH_MAX - 1 then return nil, DRIVES_ERRORS[11] end

    local reply, why = sys.call_raw(capability,
      string.pack(DRIVES_REQUEST, DRIVES_OPS[op], 0, at, length, flags,
                  drives_fixed(rest, DRIVES_PATH_MAX))
      .. drives_fixed(data, DRIVES_DATA_MAX), pass)

    if not reply then return nil, tostring(why) end
    if #reply < 1056 then return nil, "a /Drives reply of the wrong size" end

    local err, _, _, done = string.unpack(DRIVES_REPLY, reply)

    if err ~= 0 then
      return nil, DRIVES_ERRORS[err] or ("the drive server refused it, error " .. err)
    end

    return { ok = true, bytes = done }
  end

  -- The changes: `write`, `write_at`, `size` to nothing, `mkdir`, `delete`,
  -- `rename` and `eject`. Nil for any other operation.
  local function drives_change(capability, op, rest, extra, pass)
    extra = extra or {}

    if op == "write_at" then
      local at = math.tointeger(tonumber(extra.offset))
      local bytes = math.tointeger(tonumber(extra.bytes))

      if not at or at < 0 or not bytes or bytes < 0 or bytes > 0xffffffff then
        return nil, "a place and a length are whole numbers of bytes"
      end

      return drives_send(capability, "write", rest, at, bytes,
                         DRIVES_REGION | (extra.create and DRIVES_CREATE or 0), nil, pass)
    end

    if op == "size" then
      if tonumber(extra.size) ~= 0 then
        return nil, "on a drive you can only empty a file"
      end

      return drives_send(capability, "write", rest, 0, 0,
                         DRIVES_EMPTY | (extra.create and DRIVES_CREATE or 0))
    end

    local whole = DRIVES_EMPTY | DRIVES_CREATE

    if op == "write" and extra.from then
      return drives_send(capability, op, rest, 0, tonumber(extra.bytes) or 0,
                         whole | DRIVES_REGION, nil, pass)
    end

    if op == "write" then
      local body, why = extra.value or "", nil

      if type(body) == "table" then
        if not tabletext then return nil, "cannot store a table: no table-as-text reader" end

        body, why = tabletext.encode(body)
        if not body then return nil, "cannot store that: " .. tostring(why) end
      end

      body = tostring(body)

      if #body < DRIVES_DATA_MAX then
        return drives_send(capability, op, rest, 0, #body, whole, body)
      end

      local region = sys.memory((#body + 4095) // 4096)

      if not region then return nil, "no memory for a write of " .. #body .. " bytes" end

      sys.region_write(region, 0, body)

      local r, e = drives_send(capability, op, rest, 0, #body, whole | DRIVES_REGION,
                               nil, region)

      sys.release(region)
      return r, e
    end

    if op == "rename" then
      if #tostring(extra.to or "") >= DRIVES_PATH_MAX then return nil, DRIVES_ERRORS[11] end

      return drives_send(capability, op, rest, 0, 0, 0, extra.to)
    end

    if op == "mkdir" or op == "delete" or op == "eject" then
      return drives_send(capability, op, rest, 0, 0, 0)
    end
  end

  local function drives_request(capability, op, rest, extra, pass)
    local changed, cannot = drives_change(capability, op, rest, extra, pass)

    if changed or cannot then return changed, cannot end

    -- `<volume>/.device`: what that volume has been read so far, asked as
    -- the drive server's own operation on the volume's path.
    if op == "read" and (rest or ""):lower():match("/%.device$") then
      op, rest = "device", rest:sub(1, -#"/.device" - 1)
    end

    -- `<volume>/.programs`: which programs read it, every page.
    if op == "read" and (rest or ""):lower():match("/%.programs$") then
      local volume = rest:sub(1, -#"/.programs" - 1)
      local rows, why = device_programs(function(from)
        local r, err = drives_request(capability, "programs", volume, { offset = from })

        if not r then return nil, err end

        return r.blob, r.count, r.more
      end)

      if not rows then return nil, why end

      return { ok = true, value = rows }
    end

    local code = DRIVES_OPS[op]

    if not code then
      return nil, "no such operation: " .. tostring(op)
    end

    extra = extra or {}

    -- A path longer than the field is no path the server holds, and is
    -- answered as one. `string.pack` would raise instead, ending whoever
    -- asked with a line about packing.
    if #(rest or "") > DRIVES_PATH_MAX - 1 then
      return nil, DRIVES_ERRORS[1]
    end

    local into = (op == "read" and extra.into) and true or false
    local want = into and math.min(tonumber(extra.bytes) or 0xffffffff, 0xffffffff)
                      or math.min(tonumber(extra.length) or DRIVES_DATA_MAX,
                                  DRIVES_DATA_MAX)

    local reply, why = sys.call_raw(capability,
                                    string.pack(DRIVES_REQUEST, code,
                                                -- A listing's page, and a
                                                -- read's byte. `ns.read`
                                                -- pages with `offset`, so a
                                                -- read takes its byte from
                                                -- there; reading `at` left
                                                -- every page after the first
                                                -- starting at zero, and a
                                                -- 3000-byte file came back
                                                -- as nothing at all.
                                                (code == DRIVES_OPS.list
                                                 or code == DRIVES_OPS.programs
                                                 or code == DRIVES_OPS.volumes)
                                                  and (tonumber(extra.offset) or 0)
                                                  or 0,
                                                (code == DRIVES_OPS.read)
                                                  and (tonumber(extra.offset)
                                                       or tonumber(extra.at) or 0)
                                                  or 0,
                                                want, into and DRIVES_REGION or 0,
                                                drives_fixed(rest or "",
                                                     DRIVES_PATH_MAX)),
                                    into and pass or nil)

    if not reply then return nil, tostring(why) end

    if #reply < 1056 then return nil, "a /Drives reply of the wrong size" end

    local err, more, count, length, size, directory, _, blob =
        string.unpack(DRIVES_REPLY, reply)

    if err ~= 0 then
      return nil, DRIVES_ERRORS[err]
                  or ("the drive server refused it, error " .. tostring(err))
    end

    -- In `attrs`, as every other protocol answers: `ns.getattr` reads that
    -- field, and this answered beside it - so every folder on a USB drive
    -- came back as nothing, and Tracker drew it as a file of 0 B it would
    -- not open (Diego, on the M700, 27 September).
    if op == "getattr" then
      return { ok = true, attrs = { size = size,
                                    kind = (directory ~= 0) and "directory" or "file" } }
    end

    -- Into the caller's region (`fs.read_into`): how many, and of what.
    if into then
      return { ok = true, bytes = length, size = size }
    end

    if op == "read" then
      local value = blob:sub(1, length)
      local from = (tonumber(extra.offset) or tonumber(extra.at) or 0) + length

      -- More than a reply holds: the rest of a piece through a region.
      if more ~= 0 and length > 0 and size > from then
        local left = math.min(size - from, DRIVES_PIECE_MOST - length)
        local region = sys.memory((left + 4095) // 4096)

        if region then
          local r, why = drives_request(capability, "read", rest,
                                        { into = true, offset = from, bytes = left },
                                        region)
          local got = r and sys.region_read(region, 0, r.bytes)

          sys.release(region)

          if not r then return nil, why end

          value = value .. (got or "")
          from = from + r.bytes
        end

        return { ok = true, value = value, more = from < size }
      end

      return { ok = true, value = value, more = more ~= 0 }
    end

    if op == "device" then
      return { ok = true, value = device_counts(blob) }
    end

    if op == "programs" then
      return { ok = true, blob = blob, count = count, more = more ~= 0 }
    end

    if op == "volumes" then
      local out = {}

      for i = 1, math.min(count, DRIVES_VOLUMES_MAX) do
        --
        -- **By the record's size, named and asserted, never a literal.** This
        -- was `(i - 1) * 104 + 1`, and a bare stride that disagrees with the
        -- record is what `testing.md` 18.87 is about.
        --
        local at = (i - 1) * DRIVES_VOLUME_BYTES + 1
        local name, fs, exact, bytes, free, unit, part, readable, id_kind, raw,
              first, sectors, tbl, ptype, tguid, block, role, _, label, detail =
            string.unpack(DRIVES_VOLUME, blob, at)

        out[i] = { name = trim(name), filesystem = DRIVES_FS_NAMES[fs] or "unknown",
                   bytes = bytes, free = free, free_exact = exact ~= 0,
                   unit = unit, partition = part, readable = readable ~= 0,
                   id = drives_id(id_kind, raw),
                   first = first, sectors = sectors,
                   table = ({ [0] = "none", "MBR", "GPT" })[tbl] or "none",
                   part_type = tbl == 1 and ptype or nil,
                   type_guid = tbl == 2 and drives_id(2, tguid):sub(5) or nil,
                   block_size = block ~= 0 and block or nil,
                   role = DRIVES_ROLE_NAMES[role],
                   label = trim(label), detail = trim(detail) }
      end

      return { ok = true, volumes = out, more = more ~= 0 }
    end

    -- `list`: names, with what each one is, so a column does not cost a
    -- second request per row.
    local names, entries = {}, {}

    for i = 1, math.min(count, DRIVES_ENTRIES_MAX) do
      local at = (i - 1) * 80 + 1
      local name, bytes, directory_flag = string.unpack(DRIVES_ENTRY, blob, at)

      name = trim(name)
      names[#names + 1] = name
      entries[#entries + 1] = { name = name, size = bytes,
                                kind = (directory_flag ~= 0) and "directory"
                                                             or "file" }
    end

    -- **`entries` is names, because that is what every other mount puts
    -- there** and `ns.list` hands it straight back to the caller. This
    -- returned the rich rows instead, and the first program to list a drive
    -- died in `table.concat` on a table of tables - which Tracker would have
    -- done too. The sizes and kinds keep their own key, for a column that
    -- wants them without a second request per row.
    --
    -- **And where the next page starts**, which `ns.list` asks with: the
    -- entries skipped so far. Without it every page after the first was
    -- asked for at offset 0, the first page came back with `more` still
    -- set, and a directory of more than twelve names on a stick never
    -- finished listing - which no FAT or exFAT stick in a suite had, and the
    -- forty names on the NTFS one did (`tools/run_ntfs.py`).
    return { ok = true, value = names, entries = names, rows = entries,
             more = more ~= 0,
             offset = (tonumber(extra.offset) or 0) + math.min(count, DRIVES_ENTRIES_MAX) }
  end


  --------------------------------------------------------------------------
  -- /bin, which is C and speaks `binproto.h`.
  --------------------------------------------------------------------------

  --
  -- **One constant, three uses.** It was written out three times - the
  -- request's format string, the assertion on its size, and the stride a
  -- listing is cut into - and raising `BIN_NAME_MAX` in `binproto.h` from
  -- 24 to 48 left all three saying 24.
  --
  -- What that looked like was not a truncated name. `string.pack` refused
  -- the field outright, so a read of a perfectly ordinary file failed with
  -- "bad argument #4 to 'pack'" from a line about packing, and the two
  -- files whose names still fitted kept working - which is the worst
  -- version of this, because it looks like a problem with those files.
  --
  local BIN_NAME_MAX = 64                 -- has to match binproto.h
  local BIN_REQUEST  = "<I4I4I4c" .. BIN_NAME_MAX   -- op, offset, bytes, name
  local BIN_NEEDS_MAX = 24                -- has to match binproto.h
  local BIN_HEAD     = "<I4I4I4I4I4I4c16c16" .. string.rep("c16", BIN_NEEDS_MAX) .. "c32c40c32c80c24c24"

  assert(#string.pack(BIN_REQUEST, 0, 0, 0, "") == 12 + BIN_NAME_MAX,
         "namespace: the /bin request layout does not match binproto.h")

  -- Past the header, the icon, what it opens, its name, its line and what
  -- it copies and pastes, 1-based.
  local BIN_DATA = 24 + 32 + 16 * BIN_NEEDS_MAX + 32 + 40 + 32 + 80 + 24 + 24 + 1
  local BIN_OPS = { list = 1, read = 2, getattr = 3, into = 4 }
  local BIN_PIECE = 1024 * 1024           -- has to match binproto.h
  local BIN_ERRORS = {
    [1] = "no such program",
    [3] = "the /bin server did not understand that",
  }

  local bin_request

  -- The rest of a read whose first bytes are `value`, to the end or to a
  -- piece, through a region let go of after. Returns it all, and whether
  -- more follows.
  local function bin_rest(capability, rest, value, from, size)
    local left = math.min(size - from, BIN_PIECE)
    local region = sys.memory((left + 4095) // 4096)

    if not region then return value, true end

    local r = bin_request(capability, "read", rest, { into = true, offset = from, bytes = left },
                                region)
    local got = r and sys.region_read(region, 0, math.min(r.bytes, left)) or ""

    sys.release(region)
    return value .. got, from + #got < size
  end

  function bin_request(capability, op, rest, extra, pass)
    local into = op == "read" and extra and extra.into and pass
    local code = BIN_OPS[into and "into" or op]

    if not code then
      return nil, "no such operation: " .. tostring(op)
    end

    -- Longer than the field is no program in the image, for `dev_request`'s
    -- reason: an answer, not a raise from `pack` and not a cut that could
    -- name some other program.
    if #(rest or "") > BIN_NAME_MAX then return nil, BIN_ERRORS[1] end

    local reply, why = sys.call_raw(capability,
        string.pack(BIN_REQUEST, code, (extra and extra.offset) or 0,
                    into and extra.bytes or 0, rest or ""), into and pass or nil)

    if not reply then return nil, tostring(why) end
    if #reply < BIN_DATA then return nil, "a /bin reply of the wrong size" end

    local head = { string.unpack(BIN_HEAD, reply) }
    local err, count, size, length, more, windowed, kind, section =
      table.unpack(head, 1, 8)
    local icon, opens, title, about, copies, pastes =
      table.unpack(head, 9 + BIN_NEEDS_MAX, 14 + BIN_NEEDS_MAX)

    if err ~= 0 then
      return nil, BIN_ERRORS[err] or ("bin error " .. tostring(err))
    end

    if op == "list" then
      local names = {}
      local from = (extra and extra.offset) or 0

      for i = 1, count do
        local at = BIN_DATA + (i - 1) * BIN_NAME_MAX
        names[i] = trim(reply:sub(at, at + BIN_NAME_MAX - 1))
      end

      --
      -- `more` and where to continue, which `ns.list` has looped on since
      -- the disk grew directories too big for one message - and which this
      -- server answered for `read` and not for `list`. So `/bin` reported
      -- its first 74 programs of 82 and said nothing, and the Deskbar was
      -- four applications short with no error anywhere.
      --
      -- The offset is counted here rather than sent back, because the
      -- reply has no field for it and the caller knows where it started.
      --
      return { ok = true, entries = names,
               more = (more == 1) or nil, offset = from + count }
    end

    if op == "getattr" then
      local needs = nil

      for i = 9, 8 + BIN_NEEDS_MAX do
        local w = trim(head[i])

        if w ~= "" then
          needs = needs or {}
          needs[#needs + 1] = w
        end
      end

      --
      -- **A launcher in the shipped menu** (`/Kosmos/Deskbar`, `roadmap.md`
      -- 6zd) names the application it starts in its data, as the store
      -- knows it; its place here is `/Kosmos/Apps`, where `ns.program`
      -- finds an application. The whole path, as every launcher records
      -- what it starts.
      --
      local launcher = (trim(kind) == "launcher")
      local starts = launcher and reply:sub(BIN_DATA, BIN_DATA + length - 1)
      local page = nil

      -- A page's launcher (`user/pages`): the browser, then its address
      -- after a NUL.
      if starts and starts:find("\0", 1, true) then
        starts, page = starts:match("^([^\0]*)\0(.*)$")
      end

      -- A line each: the places inside it the launcher pad finds, and the
      -- folders it uses (`kosmos: folders`, `IMAGES.home`).
      local places = (not launcher and length > 0) and reply:sub(BIN_DATA, BIN_DATA + length - 1) or nil

      return { ok = true, attrs = {
        folders = places and ("\n" .. places):match("\nfolders ([^\n]*)") or nil,
        size = size,
        kind = trim(kind),
        -- Applications only; a program is not in the menu at all.
        section = (windowed ~= 0) and trim(section) or nil,
        needs = needs,
        -- What the Deskbar draws beside it, and nil rather than "" when the
        -- program declares nothing, so `or` picks the default.
        icon = (trim(icon) ~= "") and trim(icon) or nil,
        -- Its name for a person (`kosmos: name`), nil when it declares none.
        title = (trim(title) ~= "") and trim(title) or nil,
        -- What it is, in one line (`kosmos: about`), nil when none.
        about = (trim(about) ~= "") and trim(about) or nil,
        -- What it copies and pastes (`kosmos: copies`, `pastes`), the
        -- line's words, nil when none (`docs/clipboard.md` C2).
        copies = (trim(copies) ~= "") and trim(copies) or nil,
        pastes = (trim(pastes) ~= "") and trim(pastes) or nil,
        places = places,
        type = launcher and "launcher" or nil,
        program = launcher and ("/Kosmos/Apps/" .. starts) or nil,
        args = launcher and (page or "") or nil,
        -- The types it opens (`kosmos: opens`), each word lowercased, or
        -- nil when it declares none.
        opens = (function()
          local out = nil

          for word in trim(opens):lower():gmatch("[%w_]+") do
            out = out or {}
            out[#out + 1] = word
          end

          return out
        end)(),
      } }
    end

    if into then return { ok = true, bytes = length, size = size } end

    local value, again = reply:sub(BIN_DATA, BIN_DATA + length - 1), more ~= 0

    if again and length > 0 then
      value, again = bin_rest(capability, rest, value,
                              ((extra and extra.offset) or 0) + length, size)
    end

    return { ok = true, size = size, more = again, value = value }
  end

  --------------------------------------------------------------------------
  -- /Running, which is C and speaks `appproto.h`.
  --
  -- The registry is not mounted like the others - `mount_registry` looks a
  -- child up on demand and mounts what comes back - so this is spoken to
  -- from two places: `request`, for `list`, and `lookup_into` above, which
  -- needs the endpoint itself rather than any bytes.
  --------------------------------------------------------------------------

  local APP_REQUEST = "<I4c24I4"                 -- op, name[24], from
  local APP_HEAD    = "<I4I4I4c24"               -- error, count, more, name[24]
  local APP_NAMES   = 36 + 1                     -- past the header, 1-based

  assert(#string.pack(APP_REQUEST, 0, "", 0) == 32,
         "namespace: the /Running request layout does not match appproto.h")

  local APP_OPS = { register = 1, lookup = 2, list = 3, unregister = 4 }
  local APP_ERRORS = {
    [1] = "register: no endpoint came with that",
    [2] = "no such application",
    [3] = "too many applications registered",
    [4] = "the /Running registry did not understand that",
    [5] = "unregister: that name is another program's",
  }

  local function app_request(capability, op, name, pass)
    local code = APP_OPS[op]

    if not code then
      return nil, "no such operation: " .. tostring(op)
    end

    --
    -- Cut to what the field keeps, which is what the server keeps.
    --
    -- `name[24]` holds 23 bytes and a terminator: `appfs.c` ends whatever
    -- arrives at 23. But `string.pack` does not cut a string longer than
    -- `c24`, it raises - so a window whose title was longer than that killed
    -- its own process while opening, before the server could do what it
    -- already does with a long name. A Super Nintendo ROM named the way
    -- No-Intro names them was the first title that long. The reply carries
    -- the name that was settled on, so the caller still learns what it got.
    --
    local field = tostring(name or ""):sub(1, 23)

    --
    -- A list comes a page at a time (`APP_PAGE` in `appproto.h`), asked
    -- again from where the last stopped until a reply says there are no
    -- more; everything else is one call.
    --
    local names, from = {}, 0

    while true do
      local reply, got = sys.call_raw(capability,
                                      string.pack(APP_REQUEST, code, field, from),
                                      pass)

      if not reply then return nil, tostring(got) end
      if #reply < APP_NAMES - 1 then return nil, "a /Running reply of the wrong size" end

      local err, count, more, settled = string.unpack(APP_HEAD, reply)

      if err ~= 0 then
        return nil, APP_ERRORS[err] or ("app error " .. tostring(err))
      end

      if op ~= "list" then
        return { ok = true, name = trim(settled) }
      end

      for i = 1, count do
        local at = APP_NAMES + (i - 1) * 24
        names[#names + 1] = trim(reply:sub(at, at + 23))
      end

      if more == 0 or count == 0 then
        return { ok = true, entries = names }
      end

      from = from + count
    end
  end

  --------------------------------------------------------------------------
  -- /Devices/console, which is C and speaks `conproto.h`.
  --
  -- Through the Console Kit rather than `string.pack`, and it is the only
  -- one of these four that does. The difference is that the console has two
  -- implementations: a terminal window mounts *itself* as its child's
  -- console, so an application answers this protocol as well as the server
  -- does. A format string here and a second copy in `terminal.lua` would be
  -- one layout described in two places, and only a size assertion between
  -- them. The kit compiles it once against the header.
  --------------------------------------------------------------------------

  local CON, CON_OPS

  local function console_kit()
    if CON == nil then
      CON = sys.kit("console") or false

      if CON then
        CON_OPS = { write = CON.WRITE, read = CON.READ, keys = CON.KEYS,
                    wait = CON.WAIT, pointer = CON.POINTER,
                    poll = CON.POLL, raw = CON.RAW, size = CON.SIZE,
                    grid = CON.GRID }
      end
    end

    return CON
  end

  --
  -- The network kit, loaded the same lazy way and for the same reason: a
  -- machine with no card still runs, and a program that never touches the
  -- network should not pay for the kit being there.
  --
  local NET = nil

  local function network_kit()
    if NET == nil then
      NET = sys.kit("network") or false
    end

    return NET
  end

  --
  -- `/Network`, through the kit, exactly as the console goes through its own.
  --
  -- **A program never sees the capability.** It says `fs.ping("/Network", ...)`
  -- and the namespace resolves the path, checks that what is mounted there
  -- really is a network stack, and hands the kit the capability. That is
  -- what keeps the rule the whole system runs on - what you were not handed,
  -- you cannot reach - and it is why there is no `fs.capability`.
  --
  local function net_at(path)
    local net = network_kit()
    local capability, _, _, proto = resolve(path)

    if not net then return nil, nil, "there is no network kit" end

    if not capability or proto ~= "net" then
      return nil, nil, "there is no network stack at " .. tostring(path)
    end

    return net, capability
  end

  function ns.net_info(path)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.info(capability)
  end

  function ns.net_configure(path, address, netmask, gateway, dns)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.configure(capability, address, netmask, gateway, dns)
  end

  -- An address from the network, by DHCP: asked for here and given later,
  -- which `net_info`'s `addressed_by` says.
  function ns.net_dhcp(path)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.dhcp(capability)
  end

  -- The cable turned off or on (`NET_OP_LINK`), and an interface's own
  -- settings - DHCP or by hand, its DNS servers and its router
  -- (`NET_OP_IFCONFIG`). Both answered at once; `net_info` says what came
  -- of them.
  function ns.net_link(path, iface, on)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.link(capability, iface, on)
  end

  -- Every adapter, the first used first, and that order set
  -- (`NET_OP_ADAPTERS`, `NET_OP_ORDER`).
  function ns.net_adapters(path)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.adapters(capability)
  end

  function ns.net_order(path, order)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.order(capability, order)
  end

  function ns.net_ifconfig(path, iface, settings, network)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.ifconfig(capability, iface, settings, network)
  end

  --
  -- A name, as four bytes.
  --
  -- Blocks, which is what a lookup is, and the stack does not: it parks
  -- this caller and goes on serving. `ticks` bounds the wait - every park
  -- in that server has a deadline, because UDP gives no indication that
  -- anything was lost and a caller waiting on a datagram that will never
  -- arrive is a process stopped for ever.
  --
  function ns.resolve(name, ticks)
    local net, capability, why = net_at("/Network")

    if not net then return nil, why end

    return net.resolve(capability, name, ticks)
  end

  --
  -- One echo, and the answer.
  --
  -- This blocks, which is what a ping is. The *stack* does not: it parks
  -- this caller and goes on serving, so one program waiting on a host that
  -- is not there does not stop another from reading a file.
  --
  function ns.ping(path, to, seq, payload)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.ping(capability, to, seq, payload)
  end

  --
  -- A connection, as an object with methods.
  --
  -- The handle that comes back is a userdata the kit owns, holding the
  -- region the bytes live in. A program can only have one by being given
  -- one, which is the same rule as everything else here - there is no
  -- number to guess and no table to index.
  --
  -- `at_once`: back while it is still opening, for a program opening
  -- several (`netproto.h`, `NET_CONNECT_AT_ONCE`). `ring_bytes`: a ring
  -- each way of at least that, for bringing much from far away - the
  -- window a round trip is the ring (`netproto.h`, `ring_bytes`).
  function ns.connect(path, to, port, at_once, ring_bytes)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.connect(capability, to, port, at_once, ring_bytes)
  end

  -- **A download into a region** (`download.c`, `docs/xavier.md`,
  -- *Models*): one GET whose body goes from the connection to the caller's
  -- region in C, never through Lua. `spec` is `net.download`'s.
  function ns.download(path, spec)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.download(capability, spec)
  end

  -- A port for datagrams, and a multicast group joined if one is named
  -- (`docs/sharing.md` N11a): the handle a connection is, with `send` and
  -- `receive` for whole datagrams.
  function ns.udp(path, port, group)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.udp(capability, port, group)
  end

  -- The tunnel, `tun0` (`docs/vpn.md` V3): IP packets each way in a ring,
  -- for `wgd` - and for `tun check`, which reflects them. `spec` is
  -- `net.tun`'s. **Through the stack's tunnel door alone** (V4), which a
  -- program holds only when the image serves it and it declares `kosmos:
  -- needs tunnel`: `/Network`, which every program has, cannot open one.
  local tunnel_cap = nil

  function ns.tunnel_door(cap) tunnel_cap = cap end
  function ns.has_tunnel() return tunnel_cap ~= nil end

  -- `path`, when given, asks that endpoint instead - `/Network` itself,
  -- which is how `tun check` proves the stack refuses a tunnel to anybody
  -- without the door. Nothing rests on this side's refusing: the stack's
  -- check is the one that holds (`net.c`, `serve`).
  function ns.tun(spec, path)
    if path then
      local net, capability, why = net_at(path)

      if not net then return nil, why end

      return net.tun(capability, spec)
    end

    local net = network_kit()

    if not net then return nil, "there is no network kit" end
    if not tunnel_cap then return nil, "this program has no access to the tunnel" end

    return net.tun(tunnel_cap, spec)
  end

  -- Answering on a port, and taking whoever arrives. The listener is a
  -- number because it holds nothing; what `accept` hands back is a
  -- connection, which is a region somebody was given.
  function ns.listen(path, port)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.listen(capability, port)
  end

  -- `ticks` is how long to wait for somebody; without one it waits for
  -- ever, which is right for a program that has nothing else to do and
  -- wrong for an event loop.
  function ns.accept(path, listener, ticks)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.accept(capability, listener, ticks)
  end

  --
  -- Wait on several connections at once, and on a listener.
  --
  -- The `select` this system has wanted six times, and the reason a server
  -- here can serve more than one request at a time: with it a program runs a
  -- coroutine per connection and resumes whichever is ready.
  --
  -- Two lists, because waiting to read and waiting to write are different
  -- questions with different answers - `netproto.h` records what the single
  -- list cost. A connection may be in both.
  --
  --
  -- What has gone in and out, and over what (`netproto.h`, `NET_OP_STATS`):
  -- the stack's running totals and every connection, each with the process
  -- that opened it. Network Monitor asks it once a pace.
  --
  function ns.net_stats(path)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.stats(capability)
  end

  function ns.poll(path, reading, writing, listener, ticks)
    local net, capability, why = net_at(path or "/Network")

    if not net then return nil, why end

    return net.poll(capability, reading, writing, listener, ticks)
  end

  -- One exchange, with the reply decoded and the error turned back into a
  -- sentence. Every operation below is this plus a shape.
  local function con_call(con, capability, code, text, ticks, colour)
    --
    -- **Bound to a local, and that is not a style preference.**
    --
    -- A call in final argument position expands to all its return values, so
    -- passing `con.encode_request{...}` straight in made its *second* return
    -- the third argument of `call_raw` - which is `pass`, the capability to
    -- send with the message. See the note in `con_kosmos.c`: it gave one of
    -- this program's capabilities away on every short write.
    --
    local bytes = con.encode_request{ op = code, text = text,
                                      ticks = ticks or 0,
                                      colour = colour or 0 }

    local raw, why = sys.call_raw(capability, bytes)

    if not raw then return nil, tostring(why) end

    local rep, bad = con.decode_reply(raw)

    if not rep then return nil, bad end

    if rep.error ~= con.OK then
      return nil, con.message(rep.error)
    end

    return rep
  end

  local function con_request(capability, op, extra)
    local con = console_kit()

    if not con then
      return nil, "this image has no console kit"
    end

    local code = CON_OPS[op]

    if not code then
      return nil, "no such operation: " .. tostring(op)
    end

    --
    -- A write is a stream and the field is 1024 bytes, so a long one goes as
    -- several messages rather than being truncated.
    --
    -- The Lua console had the same limit and never said so: the text was
    -- serialised into a 2048-byte message, and a listing that did not fit
    -- failed at the boundary with an error about the message rather than
    -- about the text. This splits instead, and the limit is a number the
    -- kit publishes.
    --
    if op == "write" then
      local text = tostring(extra and extra.value or "")
      local colour = extra and extra.colour or 0
      local at = 1

      repeat
        local piece = text:sub(at, at + con.TEXT_MAX - 1)
        local _, err = con_call(con, capability, code, piece, 0, colour)

        if err then return nil, err end

        at = at + #piece
      until at > #text

      return { ok = true }
    end

    local rep, err = con_call(con, capability, code, nil,
                              extra and tonumber(extra.ticks) or 0)

    if not rep then return nil, err end

    -- The shapes each caller already expects, unchanged from when a Lua
    -- table came back with them in it.
    if op == "read"    then return { ok = true, value = rep.line } end
    if op == "keys"    then return { ok = true, value = rep.keys } end
    if op == "poll"    then return { ok = true, value = rep.seen } end
    if op == "raw"     then
      return { ok = true, value = rep.keys, resized = rep.resized,
               rows = rep.rows, cols = rep.cols }
    end
    if op == "size" or op == "grid" then
      return { ok = true, rows = rep.rows, cols = rep.cols }
    end
    if op == "pointer" then return { ok = true, value = rep.pointer } end

    if op == "wait" then
      return { ok = true, value = { keys = rep.keys, events = rep.events,
                                    pointer = rep.pointer } }
    end

    return { ok = true }
  end

  --------------------------------------------------------------------------
  -- /Temporary, which is C and speaks `ramproto.h`.
  --
  -- `string.pack` rather than a kit, and the difference from the console is
  -- the whole reason that one needed a kit: ramfs has exactly one
  -- implementation, so the layout has one reader here and one in the server,
  -- and an assertion on the size is enough to catch a drift. The console has
  -- two, and a terminal is not a place to keep a copy of a struct.
  --------------------------------------------------------------------------

  -- The request and the reply are `ramproto.h`'s, packed and read in C by
  -- `sys.ram_call` (`docs/w3.md` W3d4) - one layout, in the header, where
  -- this file used to keep a second. What is read here is the payload:
  -- attributes, a page of names.
  local RAM_ATTR    = "I4c32c48"                     -- kind, name, value
  local RAM_REGION  = 1

  --
  -- **What goes through a region rather than a kilobyte a message**: a
  -- write longer than a message, and a read of what is left past the first
  -- kilobyte - up to this much a round trip, so `fs.chunks` never holds
  -- more than it at once.
  --
  local RAM_PIECE_MOST = 1024 * 1024

  local RAM_PATH_MAX, RAM_ATTRS_MAX = 256, 8
  local RAM_ENTRIES_MAX, RAM_DATA_MAX = 4, 1024


  local RAM_OPS = { list = 1, read = 2, write = 3, getattr = 4,
                    setattr = 5, query = 6, watch = 7,
                    delete = 9, rename = 10, mkdir = 11, device = 12,
                    programs = 13 }

  local RAM_ERRORS = {
    [1] = "no such path",
    [2] = "not a directory",
    [3] = "not readable",
    [4] = "/Temporary did not understand that",
    -- [5], full, names the path it was given: see `ram_call`.
    [6] = "too many attributes on one node",
    [7] = "the directory is not empty",
    [8] = "it is already there",
    [9] = "a read or write by region came without one that could hold it",
  }

  -- A string cut to exactly what a fixed field holds. `c256` pads a short
  -- one and refuses a long one, so the cut has to happen first.
  local function fixed(text, n)
    text = tostring(text or "")
    return (#text > n) and text:sub(1, n) or text
  end

  --
  -- A request's fields, for `ram_call` to hand to `sys.ram_call`, which
  -- packs them as `ramproto.h` lays them out: the attributes a table of
  -- name to value, at most eight, a number travelling as its text with the
  -- kind that says so - what `/Devices` settled.
  --
  -- How many of a table's attributes a request carries: at most eight.
  local function attr_count(attrs)
    local n = 0

    for _ in pairs(attrs or {}) do n = n + 1 end

    return math.min(n, RAM_ATTRS_MAX)
  end

  local function ram_pack(op, path, offset, length, count, attrs, blob, packed, flags)
    return { op, tostring(path or ""), offset or 0, length or 0, count or 0, attrs,
             blob and tostring(blob) or "", packed or 0, flags or 0 }
  end

  -- The payload of a reply, read as whichever of the three things it is.
  local function ram_entries(blob, count)
    local out = {}

    for i = 1, math.min(count, RAM_ENTRIES_MAX) do
      local at = (i - 1) * RAM_PATH_MAX + 1
      out[i] = trim(blob:sub(at, at + RAM_PATH_MAX - 1))
    end

    return out
  end

  local function ram_attrs(blob, count)
    local out = {}

    for i = 1, math.min(count, RAM_ATTRS_MAX) do
      local at = (i - 1) * 84 + 1
      local kind, name, value = string.unpack(RAM_ATTR, blob, at)

      name = trim(name)

      if name ~= "" then
        out[name] = (kind == 1) and (tonumber(trim(value)) or trim(value))
                                or trim(value)
      end
    end

    return out
  end

  --
  -- `shown` is the path as the caller gave it, for a refusal to name. **A
  -- full store says which file did not fit**: it said "/Temporary is full"
  -- for a file in `/Home`, which on a machine with no disk is this store
  -- too - true of the server and wrong for the person reading it.
  --
  local function ram_call(capability, shown, request, pass)
    local err, more, count, length, packed, size, blob =
      sys.ram_call(capability, pass, table.unpack(request, 1, 9))

    if not err then return nil, tostring(more) end

    if err == 5 then
      return nil, ("no room for %s in memory"):format(tostring(shown))
    end

    if err ~= 0 then
      return nil, RAM_ERRORS[err] or ("/Temporary error " .. tostring(err))
    end

    return { more = more ~= 0, count = count, length = length,
             packed = packed ~= 0, size = size, blob = blob }
  end

  --
  -- A file's bytes from `at`, up to `most`, through a region made to fit
  -- and let go of: what is left of a read after its first kilobyte.
  --
  local function ram_read_region(capability, shown, rest, at, most)
    local region, why = sys.memory((most + 4095) // 4096)

    if not region then return nil, why end

    local r, err = ram_call(capability, shown,
                            ram_pack(RAM_OPS.read, rest, at, most, 0, nil, nil, 0, RAM_REGION),
                            region)
    local got = r and r.length > 0 and sys.region_read(region, 0, r.length) or ""

    sys.release(region)

    if not r then return nil, err end

    return got, r.more
  end

  -- The rest of a read whose first kilobyte is `r`, at `at`: every byte
  -- to the end when `whole`, or the rest of one piece.
  local function ram_rest(capability, shown, rest, r, at, whole)
    local parts, more = { r.blob:sub(1, r.length) }, r.more

    at = at + r.length

    while more and r.size > at do
      local most = r.size - at

      if not whole then most = math.min(most, RAM_PIECE_MOST - r.length) end

      local got, again = ram_read_region(capability, shown, rest, at, math.min(most, 0xffffffff))

      if not got then return nil, again end

      parts[#parts + 1] = got
      at = at + #got
      more = again

      if not whole or #got == 0 then break end
    end

    return table.concat(parts), more
  end

  local function ram_request(capability, op, rest, extra, pass, shown)
    -- `.device` at the top of /Temporary: what it has read and written so
    -- far (`deviceproto.h`), one store for the whole of it.
    if op == "read" and (rest or ""):lower():match("^/?%.device$") then
      local r, err = ram_call(capability, ".device", ram_pack(RAM_OPS.device, "/"))

      if not r then return nil, err end

      return { ok = true, value = device_counts(r.blob) }
    end

    -- And `.programs`: which programs read and wrote it, every page.
    if op == "read" and (rest or ""):lower():match("^/?%.programs$") then
      local rows, why = device_programs(function(from)
        local r, err = ram_call(capability, ".programs",
                                ram_pack(RAM_OPS.programs, "/", from))

        if not r then return nil, err end

        return r.blob, r.count, r.more
      end)

      if not rows then return nil, why end

      return { ok = true, value = rows }
    end

    local code = RAM_OPS[op]

    shown = shown or rest

    if not code then
      return nil, "no such operation: " .. tostring(op)
    end

    extra = extra or {}

    --
    -- The three that only move names around: nothing to pack but a path, and
    -- nothing to read back but whether it worked.
    --
    -- `rename` carries its destination in the union rather than in a field
    -- of its own, and it arrives here already translated into the server's
    -- own path space - `ns.send` does that, because it is the only place
    -- that knows what this process mounted where.
    --
    if op == "delete" or op == "mkdir" or op == "rename" then
      local to = (op == "rename") and tostring(extra.to or "") or ""
      local _, err = ram_call(capability, shown,
                              ram_pack(code, rest, 0, #to, 0, nil, to))

      if err then return nil, err end

      return { ok = true }
    end

    if op == "write" then
      --
      -- /Temporary holds Lua values, and this is where that survives the move to
      -- C. A string goes as itself; anything else - a table, a float, a
      -- boolean - goes as `sys.pack` and comes back through `sys.unpack`, so
      -- `help("fs")`'s promise still holds: you get back the table you wrote.
      --
      -- A write is also a stream, and `offset` is what makes it one. The Lua
      -- ramfs replaced the whole value every time, so a file larger than one
      -- message could not be written at all: the namespace split long text
      -- and each piece overwrote the last. Writing at 0 truncates, which is
      -- what `fs.write` has always meant; the rest appends.
      --
      local value = extra.value
      local text, packed

      --
      -- **Bytes in the caller's pages** (`write_from`), which this server
      -- never took: it wrote `nil` - packed - as the file and answered with
      -- no count, and `diagnose` on a `/Home` in memory said
      -- "/Home/diagnose.txt: nil" (Diego, 2 October; `testing.md` 18.350).
      -- They are read out of the region here and written as the string they
      -- are; `/Temporary` holds values a message at a time either way.
      --
      if extra.from then
        local why

        value, why = sys.region_read(pass, 0, tonumber(extra.bytes) or 0)

        if not value then return nil, why end
      end

      if type(value) == "string" then
        text, packed = value, 0
      elseif type(value) == "table" and rest:sub(1, 6) == "/Home/" then
        --
        -- **A table under `/Home` is text**, when `/Home` is in memory as
        -- when it is on a disk (`tabletext`, and `DISK`'s write below): a
        -- setting is a file a person can read, wherever it is kept.
        -- `/Temporary` keeps its values packed - what programs hand each
        -- other there is not a setting, and its packing is the C one.
        --
        local why

        if not tabletext then return nil, "cannot store a table: no table-as-text reader" end

        text, why = tabletext.encode(value)

        if not text then return nil, "cannot store that: " .. tostring(why) end

        packed = 0
      else
        -- Refused is an answer, and the caller's to have: this crashed on
        -- the nil instead, and took the Clock with it.
        local why

        text, why = sys.pack(value)

        if not text then return nil, why end

        packed = 1
      end

      -- A kilobyte or less in the message; more through a region, whole.
      if #text <= RAM_DATA_MAX then
        local _, err = ram_call(capability, shown,
                                ram_pack(code, rest, 0, #text, 0, nil, text, packed))

        if err then return nil, err end

        return { ok = true, bytes = #text }
      end

      local region, why = sys.memory((#text + 4095) // 4096)

      if not region then return nil, why end

      local put, cannot = sys.region_write(region, 0, text)
      local _, err

      if put then
        _, err = ram_call(capability, shown,
                          ram_pack(code, rest, 0, #text, 0, nil, nil, packed, RAM_REGION),
                          region)
      end

      sys.release(region)

      if not put then return nil, cannot end
      if err then return nil, err end

      return { ok = true, bytes = #text }
    end

    if op == "setattr" then
      local n = attr_count(extra.attrs)
      local _, err = ram_call(capability, shown,
                              ram_pack(code, rest, 0, 0, n, extra.attrs))

      if err then return nil, err end

      return { ok = true }
    end

    if op == "watch" then
      --
      -- `known` goes in the union where a write's bytes go, as eight fixed
      -- slots, and the number of query terms rides in `offset` because a
      -- watch never pages and `count` is spoken for.
      --
      local known = {}

      for i = 1, RAM_ENTRIES_MAX do
        local p = fixed((extra.known or {})[i] or "", RAM_PATH_MAX)

        -- Each slot padded to its full width by hand, because these are
        -- concatenated into one field and `c` pads only the whole of it.
        known[i] = p .. string.rep("\0", RAM_PATH_MAX - #p)
      end

      local nwhere = attr_count(extra.where)
      local r, err = ram_call(capability, shown,
                              ram_pack(code, rest, nwhere, 0,
                                       math.min(#(extra.known or {}),
                                                RAM_ENTRIES_MAX),
                                       extra.where, table.concat(known)))

      if not r then return nil, err end

      return { ok = true, paths = ram_entries(r.blob, r.count) }
    end

    --
    -- **A read into the caller's region** (`fs.read_into`), which ramfs
    -- cannot do: it has no pages to lend, and answers a read with the bytes.
    -- So the pieces come as they always do and are written into the region
    -- here, at its start as the disk's server writes them. Without this a
    -- read into a region on `/Temporary` - or on `/Home`, on a machine with
    -- no disk - was answered as an ordinary read, with the bytes as a value
    -- that `read_into` does not look at, and said nil with no reason: a PDF
    -- there had "no %PDF header" (Quick Look's suite, 11 October 2026).
    -- The bytes pass through this process on the way, which costs nothing a
    -- read from memory did not already cost.
    --
    if op == "read" and extra.into then
      local want = math.min(tonumber(extra.bytes) or 0xffffffff, 0xffffffff)
      local r, err = ram_call(capability, shown,
                              ram_pack(code, rest, tonumber(extra.offset) or 0,
                                       want, 0, nil, nil, 0, RAM_REGION),
                              pass)

      if not r then return nil, err end
      if r.packed then return nil, shown .. " holds a value, not bytes" end

      return { ok = true, bytes = r.length, size = r.size }
    end

    local offset = tonumber(extra.offset) or 0
    local nterms = 0

    if op == "query" then
      nterms = attr_count(extra.where)
    end

    local r, err = ram_call(capability, shown,
                            ram_pack(code, rest, offset, 0, nterms,
                                     (op == "query") and extra.where or nil))

    if not r then return nil, err end

    if op == "list" then
      return { ok = true, entries = ram_entries(r.blob, r.count),
               more = r.more, offset = offset + r.count }
    end

    if op == "read" then
      local bytes = r.blob:sub(1, r.length)

      --
      -- A table stored as text (`tabletext`): every piece, then read as
      -- values - here rather than by `ns.read`, for the reason the packed
      -- one is, below.
      --
      if not r.packed and offset == 0 and tabletext and tabletext.is(bytes) then
        local all, why = ram_rest(capability, shown, rest, r, offset, true)

        if not all then return nil, why end

        local value
        value, why = tabletext.decode(all)

        if value == nil then return nil, rest .. " is not a table Kosmos can read: " .. why end

        return { ok = true, value = value }
      end

      if not r.packed then
        -- Text pages the way every other server's does, and `ns.read` above
        -- is what puts the pieces together - a megabyte at a time, the rest
        -- of each through a region.
        local piece, more = ram_rest(capability, shown, rest, r, offset, false)

        if not piece then return nil, more end

        return { ok = true, value = piece, more = more }
      end

      --
      -- A serialised value is reassembled *here*, not by `ns.read`.
      --
      -- The pieces are only a Lua value once all of them are present, so the
      -- generic paging loop - which concatenates strings and hands back
      -- whatever it has - cannot be the thing that finishes this. The server
      -- stores bytes and remembers what they were; the encoding is between
      -- this function and `sys.pack`.
      --
      -- The replicant is what needs it: a clock publishes a table holding
      -- its own source, which is well over one message.
      --
      local all, why = ram_rest(capability, shown, rest, r, offset, true)

      if not all then return nil, why end

      return { ok = true, value = sys.unpack(all) }
    end

    if op == "getattr" then
      return { ok = true, attrs = ram_attrs(r.blob, r.count) }
    end

    if op == "query" then
      return { ok = true, paths = ram_entries(r.blob, r.count),
               more = r.more }
    end

    return { ok = true }
  end

  --------------------------------------------------------------------------
  -- /Home, which is C and speaks `diskproto.h` (`docs/diskfs.md` step 3).
  --
  -- `/Temporary`'s way: `string.pack` here, one reader in the server, and
  -- the sizes asserted. What the disk server in Lua did for a caller and the
  -- C one does not is done here instead, so nothing above this changes:
  --
  --   - **a value is packed here** - `fs.write(path, table)` stores it with
  --     a mark in front, and a read that finds the mark gives the table back;
  --   - **`.super`, `.device` and `.format`** are its three operations of
  --     their own, and the tables they answer are made here from structs;
  --   - **a read, a listing and a query are gathered** from as many pages as
  --     they took, a large write goes through a region of its own, and a
  --     query's answer is sorted.
  --------------------------------------------------------------------------

  -- The request and the reply are `diskproto.h`'s, packed and read in C
  -- by `sys.disk_call` through `diskask` (`docs/w3.md` W3d4); this file
  -- reads only payloads, such as the superblock.
  local DISK_SUPER   = "<I8I8I4I4I4I4I8" .. string.rep("I4", 10) .. "I8I4I4"
                       .. string.rep("I4", 11) .. "I4I8I8c128c128c96c96"

  local DISK_DATA_MAX, DISK_PATH_MAX, DISK_REGION = 1024, 512, 1

  assert(string.packsize(DISK_SUPER) == 608,
         "namespace: the /Home superblock layout does not match diskproto.h")

  local DISK_OPS = { list = 1, read = 2, write = 3, delete = 4, rename = 5,
                     mkdir = 6, getattr = 7, setattr = 8, query = 9 }
  local DISK_OP_SUPER, DISK_OP_DEVICE, DISK_OP_FORMAT, DISK_OP_PROGRAMS = 10, 11, 12, 13
  local DISK_OP_ROWS = 19

  local DISK_ERRORS = {
    [1]  = "/Home did not understand that",
    [2]  = "there is no filesystem here",
    [3]  = "Kosmos reserves that name",
    [4]  = "that is the directory itself",
    [6]  = "attributes are a table of names and values",
    [7]  = "that is not a region the disk server can use",
    [8]  = "a format must say `yes, erase it`",
    [10] = "more attributes than fit in a block",
    [11] = "more folders than one search holds",
    [12] = "more answers than one query keeps",
    [13] = "it is open read only",
    [14] = "the server is not answering",
    [15] = "the server refused it",
    [16] = "something changed the server's answer on the way, so Kosmos refused it",
    [18] = "this program has too many connections to the disk",
  }

  -- The filesystem's own refusals, 32 on: `kfs_why` (`user/servers/kfs.c`).
  local KFS_WHY = {
    "the disk refused", "not a kosmos filesystem",
    "a version of the format this does not understand",
    "blocks of a size this does not understand",
    "the superblock's layout does not make sense",
    "the disk is too small to hold a filesystem", "no such file",
    "not a directory", "that is a directory", "something already has that name",
    "the directory is not empty", "the disk is full", "no inodes left",
    "the file is too fragmented for 12 extents",
    "a transaction is already open", "no transaction is open",
    "more blocks changed than the journal can hold",
    "a path may not contain . or ..", "the root has no parent",
    "a name longer than 255 bytes", "a name cannot be empty",
    "you can't move a directory into itself", "no such inode",
    "an inode claims more extents than fit in one",
    "a directory entry is damaged", "more attributes than fit in a block",
    "this is not an attribute block", "a directory larger than this can edit",
    "a block write longer than a block",
    "a write in place past the file's end",
  }

  -- How finding a stick's `/Home` stopped, a look at a time (`stick` in
  -- `diskfs.c`, which counts them in this order).
  local STICK_STEPS = {
    "no memory for its buffer", "the USB driver refusing its buffer",
    "no stick named yet", "a unit named but not ready",
    "a stick whose blocks are not 512 bytes",
    "a stick whose block 1 would not read", "a stick with no GPT",
    "a GPT whose partitions would not read",
    "a stick with no Kosmos partition",
    "a Kosmos partition, not the one asked for",
    "a Kosmos partition past the stick's end",
  }

  -- What marked a file as holding a value rather than bytes, before a table
  -- was stored as text (`tabletext`): a NUL first, so anything reading it as
  -- text stopped at once. Still read, never written.
  local DISK_VALUE_MARK = "\0KTV"

  local function disk_error(err, blob, length)
    if err == 5 then
      return ("you can't set `%s`, since Kosmos works it out itself; nothing "
              .. "changed"):format(blob:sub(1, length))
    end

    --
    -- **A server that says why is quoted** (`docs/sharing.md`, *A share is
    -- a disk*): `/Home` answers with numbers and this puts them into
    -- words, and a share's server - which knows it is `diego-mac` and that
    -- its `Projects` is open read only - says the sentence itself.
    --
    if length and length > 0 then return blob:sub(1, length) end

    if err >= 32 then
      return KFS_WHY[err - 32] or ("the filesystem refused it, error " .. (err - 32))
    end

    return DISK_ERRORS[err] or ("/Home error " .. tostring(err))
  end

  local function disk_call(capability, op, path, offset, bytes, flags, data, pass)
    path, data = tostring(path or "/"), data or ""

    if #path >= DISK_PATH_MAX then
      return nil, "a path longer than the disk takes"
    end

    if #data > DISK_DATA_MAX then
      return nil, "more than one request to the disk carries"
    end

    local err, more, count, length, next_at, moved, size, kind, extents, nsize,
          mtime, modified, dated, created, blob, heard, heard_ms =
      sys.disk_call(capability, op, path, offset or 0, bytes or 0, flags or 0, data, pass)

    if not err then return nil, tostring(more) end

    if err ~= 0 then return nil, disk_error(err, blob, length) end

    return { more = more ~= 0, count = count, length = length,
             offset = next_at, bytes = moved, size = size, blob = blob,
             heard_ms = (heard ~= 0) and heard_ms or nil,
             node = { kind = kind, extents = extents, size = nsize,
                      mtime = mtime, modified = modified, dated = dated ~= 0,
                      created = created ~= 0 and created or nil } }
  end

  --------------------------------------------------------------------------
  -- Shares over the network: `shareproto.h`, to smbfs (`docs/sharing.md`,
  -- step N2).
  --
  -- The same request and reply as a disk's, with what each operation
  -- carries packed into `u.data`; smbfs is reached through the mount of
  -- `/Network`, whose second capability it is. **Every operation is
  -- answered at once**: `share_connect` says the asking has begun, and
  -- `share_status` - asked on the caller's own clock - says how it went.
  --------------------------------------------------------------------------

  local SHARE_OP = { probe = 64, connect = 65, status = 66, shares = 67,
                     disconnect = 68, retry = 69, remembered = 70, key = 71 }
  -- The address, share, account and password, and for SFTP the server key
  -- expected (all zeros: none, take what it proves - `transfer.md` T3).
  local SHARE_ASK = "<c48c40c32c256c32"
  local SHARE_KEY = "<c16c32c56c512"
  local SHARE_SERVER = "<c48c40c40c32c152I4I2BBBBI2I4I8"
  local SHARE_SERVER_BYTES = 336
  local SHARE_STATES = { "asking", "answered", "connected", "refused", "away" }
  local SHARE_DIALECTS = { [0x0202] = "2.0.2", [0x0210] = "2.1", [0x0300] = "3.0",
                           [0x0302] = "3.0.2", [0x0311] = "3.1.1" }

  local function share_at(path)
    path = path or "/Network"

    for _, m in ipairs(mounts) do
      if within(path, m.key) then
        if m.proto == "net" and m.also then return m.also end
        break
      end
    end

    return nil, "there is no SMB client at " .. tostring(path)
  end

  -- A field cut to fit, with room for the zero that ends it.
  local function share_field(text, room)
    return tostring(text or ""):sub(1, room - 1)
  end

  --
  -- **The keyring's `manage` door** (`docs/keyring.md`, K4): what Passwords
  -- and the `keyring` program are handed, and only those - a launcher hands
  -- it to a program in the image that says `kosmos: needs keyring`, and to
  -- nothing else (`keyring_grant`). `keyproto.h`'s shapes, as `string.pack`
  -- writes them; the sentence for an error is the caller's.
  --
  local KEY_ENTRY = "I4I2I2I8I8I8I4I4c16c128c64c64c256c128"
  local KEY_REQUEST = "<I4I4" .. KEY_ENTRY .. "c128"
  local KEY_REPLY = "<I4I4I4I4" .. KEY_ENTRY .. "c128"
  -- The long shape (`keyproto.h`, *A long secret*): GET, PUT and REVEAL of a
  -- secret up to 1536 bytes - a refresh token - told from the short one by
  -- its length.
  local KEY_LONG_REQUEST = "<I4I4I4I2I2c128c64c64c1536"
  local KEY_LONG_REPLY = "<I4I4I4I4c1536"
  local KEY_LONG_MOST = 1536
  local KEY_OP = { list = 1, get = 2, put = 3, forget = 4, edit = 5,
                   state = 6, reveal = 7 }
  local KEY_ERRORS = { "not an operation it has", "this program may not ask for that",
                       "the keyring has nothing for that", "the keyring is full",
                       "couldn't write it to the disk",
                       "the keyring did not open", "a secret that long",
                       "the keyring is locked until you type the password" }
  local KEY_FILES = { [0] = "new", "opened", "set aside", "no disk" }
  local KEY_KINDS = { "smb", "wifi", "web", "mail", "sharing", "vpn", "bluetooth",
                      "ssh", "sshid", "irc", "model" }
  local keyring_cap = nil
  local mail_keys_cap = nil         -- the keyring's `mail` door (`docs/mail.md` M0)
  local irc_keys_cap = nil          -- the keyring's `irc` door, Chat's (`docs/irc.md` C2)

  function ns.keyring_door(cap) keyring_cap = cap end
  function ns.has_keyring() return keyring_cap ~= nil end
  function ns.mail_keys_door(cap) mail_keys_cap = cap end
  function ns.has_mail_keys() return mail_keys_cap ~= nil end
  function ns.irc_keys_door(cap) irc_keys_cap = cap end
  -- The keyring's `wifi` door, the Network window's and the Deskbar's
  -- (`docs/wifi.md` W9a), in a table of its own: this function is near
  -- Lua's limit of 200 locals.
  local wifi_keys = { cap = nil }
  function ns.wifi_keys_door(cap) wifi_keys.cap = cap end
  -- And its `models` door, Xavier's (`docs/xavierclient.md` L3).
  function ns.model_keys_door(cap) wifi_keys.models = cap end

  --
  -- **smbd's door** (`docs/sharing.md` N12c, `smbdproto.h`): lent to the
  -- image's Servers window and `sharing` program alone, as the keyring's
  -- doors are (`keyring_grant`), and to the desktop that starts them. Whoever
  -- holds it decides what this machine offers the network. `smbdproto.h`'s
  -- shapes, as `string.pack` writes them; a field too long for its room is
  -- refused here rather than cut, since a cut name is another name.
  --
  local sharing_cap = nil

  function ns.sharing_door(cap) sharing_cap = cap end
  function ns.has_sharing() return sharing_cap ~= nil end

  --
  -- **What a person allowed each program on the disk** (`permitd`,
  -- `docs/security.md` D7). A program that starts others holds the door that
  -- answers; the desktop, Packages and the IDE hold the one that changes it.
  --
  local permits_cap = nil
  local PERMIT_OP = { check = 1, answer = 2, keep = 3, install = 4, forget = 5, list = 6, events = 7, clear = 8 }
  local PERMIT_ERRORS = {
    "this program may not ask that", "that is not an application",
    "its files changed since", "couldn't read its files", "no memory for it",
    "couldn't save it on the disk", "there is no record of it",
  }

  function ns.permits_door(cap) permits_cap = cap end

  -- Whether `program` has the files it had when a person last said yes to it.
  -- One that is not on the disk always has.
  function ns.permit_same(program)
    if not tostring(program):match("^/Home/") then return true end

    local said = ns.permit("check", program)

    return said ~= nil and said.state == "same"
  end

  -- Notes the files `program` has now. Had they changed, what it was allowed
  -- before is taken back.
  function ns.permit_remember(program)
    if not tostring(program):match("^/Home/") or ns.permit_same(program) then return end

    ns.permit("forget", program)

    local ok, why = ns.permit("answer", program, "desktop", true)

    if not ok then sys.write("permits: couldn't note " .. program .. ": " .. tostring(why) .. "\n") end
  end

  -- What the program at `path` asks for (`IMAGES.wants`).
  function ns.permit_wants(path) return IMAGES.wants(ns, path, ns.getattr(path)) end

  -- Returns `{ state, packaged, data, next }`, or nil, why and the error's
  -- number. `words` is a list for `check`, one string for `answer`.
  function ns.permit(op, path, words, yes, from)
    if not permits_cap then return nil, "this program has no access to permitd", 0 end

    local data = type(words) == "table" and table.concat(words, "\0") or words or ""

    if data ~= "" then data = data .. "\0" end
    if #path >= 512 or #data > 1280 then return nil, "too long to ask", 0 end

    local raw, why = sys.call_raw(permits_cap, string.pack("<I4I4I4I4c512c1280", PERMIT_OP[op],
                                                           yes and 1 or 0, from or 0, #data, path, data))

    if not raw or #raw ~= 1304 then return nil, tostring(why or "a reply of the wrong size"), 0 end

    local err, state, packaged, next_one, bytes = string.unpack("<I4I4I4I4I4", raw)

    if err ~= 0 then return nil, PERMIT_ERRORS[err] or ("error " .. err), err end

    return { state = ({ [0] = "unknown", "same", "changed" })[state], packaged = packaged ~= 0,
             data = raw:sub(25, 24 + bytes), next = next_one > 0 and next_one or nil }
  end

  local SMBD_OP = { state = 1, start = 2, stop = 3, clear = 4, share = 5,
                    account = 6, connection = 7, disconnect = 8 }
  local SMBD_STATES = { [0] = "stopped", "serving", "waiting" }
  local SMBD_ERRORS = {
    "smbd does not know that request",
    "a share needs a name nobody else has, without \\ / : * ? \" < > |, and a folder in /Home",
    "that is not a folder on this machine's disk",
    "there is no account with that name - give it a password first",
    "the keyring couldn't save it",
    "there are no shared folders",
    "a password is 1 to 128 bytes",
    "already sharing - stop first",
    "no connection after that one",
    "encryption comes in a later step",
  }

  local function fits(text, room, what)
    text = tostring(text or "")
    if #text >= room then return nil, what .. " is longer than " .. (room - 1) .. " bytes" end
    return text
  end

  local function zero_ended(text) return (text:gsub("%z.*$", "")) end

  local function smbd_call(op, body)
    if not sharing_cap then return nil, "this program has no access to smbd" end

    body = body or ""
    local raw, err = sys.call_raw(sharing_cap, string.pack("<I4I4", SMBD_OP[op], 0)
                                  .. body .. string.rep("\0", 584 - #body))
    body = nil

    if not raw then return nil, tostring(err) end
    if #raw < 248 then return nil, "a reply from smbd of the wrong size" end

    local f = { string.unpack("<I4I4I2I2I4I4i4c64c16I4c4I8c64c64", raw) }

    if f[1] ~= 0 then return nil, SMBD_ERRORS[f[1]] or ("error " .. f[1]), f[1] end

    local a = f[11]
    return {
      state = SMBD_STATES[f[2]] or tostring(f[2]), port = f[3],
      flags = f[4], shares = f[5], connections = f[6], listen_error = f[7],
      account = zero_ended(f[8]), hostname = zero_ended(f[9]),
      connection = f[10] ~= 0 and {
        id = f[10], address = ("%d.%d.%d.%d"):format(a:byte(1, 4)),
        for_ms = f[12], account = zero_ended(f[13]), share = zero_ended(f[14]),
      } or nil,
    }
  end

  function ns.sharing_state() return smbd_call("state") end
  function ns.sharing_stop() return smbd_call("stop") end

  function ns.sharing_start(o)
    o = o or {}
    local account, why = fits(o.account, 64, "the account's name")
    if not account then return nil, why end
    local host
    host, why = fits(o.hostname or "", 16, "the name on the network")
    if not host then return nil, why end

    return smbd_call("start", string.pack("<I2I2I4c64c16", o.port or 445,
                                          (o.encrypt and 1 or 0)
                                          | (o.patient and 4 or 0),
                                          0, account, host))
  end

  -- The shares, all of them, in place of what smbd had: a list of
  -- { name = "Music", path = "/Home/Music" }. Which one was refused is said.
  function ns.sharing_shares(list)
    local r, why = smbd_call("clear")
    if not r then return nil, why end

    for _, sh in ipairs(list or {}) do
      local name, path
      name, why = fits(sh.name, 64, "a share's name")
      if not name then return nil, why end
      path, why = fits(sh.path, 512, "a share's folder")
      if not path then return nil, why end

      r, why = smbd_call("share", string.pack("<c64c512I4I4", name, path,
                                              sh.write and 1 or 0, 0))
      if not r then return nil, sh.name .. ": " .. why end
    end

    return r
  end

  -- Who is connected now (N12c-3): a list of { id, address, for_ms,
  -- account, share }, walked one at a time as the keyring's entries are.
  function ns.sharing_connections()
    local out, after = {}, 0

    while true do
      local r, why, code = smbd_call("connection", string.pack("<I4", after))

      if not r then
        if code == 9 then return out end
        return nil, why
      end

      out[#out + 1] = r.connection
      after = r.connection.id
    end
  end

  function ns.sharing_disconnect(id)
    return smbd_call("disconnect", string.pack("<I4", tonumber(id) or 0))
  end

  -- Whether a password is kept for `name`: true, or nil and why.
  function ns.sharing_kept(name)
    local why
    name, why = fits(name, 64, "the account's name")
    if not name then return nil, why end
    local r
    r, why = smbd_call("account", string.pack("<c64I4I4c128", name, 0, 0, ""))
    if not r then return nil, why end
    return true
  end

  -- The account's password, once: smbd keeps its NT hash and nothing else.
  function ns.sharing_account(name, password)
    local why
    name, why = fits(name, 64, "the account's name")
    if not name then return nil, why end
    password = tostring(password or "")
    if #password == 0 or #password > 128 then return nil, SMBD_ERRORS[7] end

    local body = string.pack("<c64I4I4c128", name, #password, 0, password)
    password = nil
    return smbd_call("account", body)
  end

  local function ended(text)
    return (text:gsub("%z.*$", ""))
  end

  local function keyring_call(op, e, secret, door)
    door = door or keyring_cap

    if not door then return nil, "this program has no access to the keyring" end

    e = e or {}
    secret = secret or ""
    local raw, err = sys.call_raw(door, string.pack(KEY_REQUEST,
      KEY_OP[op], #secret, e.id or 0, e.kind or 0, e.flags or 0, 0, 0, 0, 0, 0,
      "", share_field(e.service, 128), share_field(e.account, 64),
      share_field(e.title, 64), share_field(e.notes, 256),
      share_field(e.shares, 128), secret))
    secret = nil

    if not raw then return nil, tostring(err) end
    if #raw < 840 then return nil, "a reply from the keyring of the wrong size" end

    local f = { string.unpack(KEY_REPLY, raw) }
    raw = nil

    if f[1] ~= 0 then
      return nil, KEY_ERRORS[f[1]] or ("error " .. f[1]), f[1]
    end

    local r = {
      count = f[3], file = KEY_FILES[f[4]] or tostring(f[4]),
      entry = {
        id = f[5], kind = KEY_KINDS[f[6]] or tostring(f[6]),
        at_start = f[7] & 1 == 1,
        created = f[8], modified = f[9], used = f[10], uses = f[11],
        used_by = f[12], used_by_name = ended(f[13]),
        service = ended(f[14]), account = ended(f[15]), title = ended(f[16]),
        notes = ended(f[17]), shares = ended(f[18]),
      },
    }

    if f[2] > 0 then r.secret = f[19]:sub(1, f[2]) end
    return r
  end

  -- The same through the long shape: the reply's id, and its secret.
  local function keyring_long_call(op, e, secret, door)
    door = door or keyring_cap

    if not door then return nil, "this program has no access to the keyring" end

    e = e or {}
    secret = secret or ""
    if #secret > KEY_LONG_MOST then return nil, KEY_ERRORS[7], 7 end

    local raw, err = sys.call_raw(door, string.pack(KEY_LONG_REQUEST,
      KEY_OP[op], #secret, e.id or 0, e.flags or 0, 0,
      share_field(e.service, 128), share_field(e.account, 64),
      share_field(e.title, 64), secret))
    secret = nil

    if not raw then return nil, tostring(err) end
    if #raw < 1552 then return nil, "a reply from the keyring of the wrong size" end

    local f = { string.unpack(KEY_LONG_REPLY, raw) }
    raw = nil

    if f[1] ~= 0 then
      return nil, KEY_ERRORS[f[1]] or ("error " .. f[1]), f[1]
    end

    local r = { id = f[3], file = KEY_FILES[f[4]] or tostring(f[4]) }

    if f[2] > 0 then r.secret = f[5]:sub(1, f[2]) end
    return r
  end

  -- Every entry the door sees, without a secret: walked one at a time.
  function ns.keyring_list()
    local out, after = {}, 0

    while true do
      local r, why, code = keyring_call("list", { id = after })

      if not r then
        if code == 3 then return out end
        return nil, why
      end

      out[#out + 1] = r.entry
      after = r.entry.id
    end
  end

  function ns.keyring_state()
    local r, why = keyring_call("state")

    if not r then return nil, why end
    return { count = r.count, file = r.file }
  end

  function ns.keyring_forget(id)
    local r, why = keyring_call("forget", { id = id })

    if not r then return nil, why end
    return true
  end

  -- The Show button's: one entry's secret, as text - asked again in the
  -- long shape when it is kept long (a refresh token).
  function ns.keyring_reveal(id)
    local r, why, code = keyring_call("reveal", { id = id })

    if not r and code == 7 then
      local l, lwhy = keyring_long_call("reveal", { id = id })

      if not l then return nil, lwhy end
      return l.secret or "", { id = l.id }
    end

    if not r then return nil, why end
    return r.secret or "", r.entry
  end

  function ns.keyring_edit(id, title, notes, at_start)
    local r, why = keyring_call("edit", { id = id, title = title, notes = notes,
                                          flags = at_start and 1 or 0 })

    if not r then return nil, why end
    return r.entry
  end

  -- What `smb` alone may ask, kept here so the refusal can be held to it:
  -- a `manage` door asking is told it is not its to ask.
  function ns.keyring_get(service, account)
    local r, why = keyring_call("get", { kind = 1, service = service,
                                         account = account })

    if not r then return nil, why end
    return r.secret
  end

  --
  -- **Mail's passwords, through the keyring's `mail` door** (`docs/mail.md`
  -- M0; Diego, 8 October: "as recommended" - the door lent only to the
  -- system's Mail). An account's password kept and read by (service,
  -- account), and nothing of any other kind seen: the door is `smb`'s twin
  -- for mail's kind, and `manage` - Passwords - lists them beside the shares'.
  --
  local function mail_call(op, e, secret)
    if not mail_keys_cap then return nil, "this program has no access to mail's passwords" end

    return keyring_call(op, e, secret, mail_keys_cap)
  end

  function ns.mail_password(service, account)
    local r, why = mail_call("get", { kind = 4, service = service, account = account })

    if not r then return nil, why end
    return r.secret
  end

  function ns.mail_password_keep(service, account, secret, title)
    local r, why = mail_call("put", { kind = 4, service = service, account = account,
                                      title = title }, secret)

    if not r then return nil, why end
    return r.entry
  end

  --
  -- **A token, kept long** (`docs/mailrework.md` R6): a refresh token
  -- through the same `mail` door, in the long shape, so Microsoft's - longer
  -- than a password's 128 bytes - is kept whole. Read back the same way
  -- whatever its length; `oauth.keep` and `oauth.kept` use these.
  --
  function ns.mail_token(service, account)
    if not mail_keys_cap then return nil, "this program has no access to mail's passwords" end

    local r, why = keyring_long_call("get", { service = service, account = account },
                                     nil, mail_keys_cap)

    if not r then return nil, why end
    return r.secret
  end

  function ns.mail_token_keep(service, account, secret, title)
    if not mail_keys_cap then return nil, "this program has no access to mail's passwords" end

    local r, why = keyring_long_call("put", { service = service, account = account,
                                              title = title }, secret, mail_keys_cap)

    if not r then return nil, why end
    return { id = r.id }
  end

  function ns.mail_passwords()
    local out, after = {}, 0

    while true do
      local r, why, code = mail_call("list", { id = after })

      if not r then
        if code == 3 then return out end
        return nil, why
      end

      out[#out + 1] = r.entry
      after = r.entry.id
    end
  end

  function ns.mail_password_forget(id)
    local r, why = mail_call("forget", { id = id })

    if not r then return nil, why end
    return true
  end

  --
  -- **Chat's passwords, through the keyring's `irc` door** (`docs/irc.md`
  -- C2): an IRC account's password for SASL, kept and read by (service,
  -- account) - service `irc://host:port` - and nothing of any other kind
  -- seen, as `mail` is for Mail. The functions exist only where the door
  -- was handed, so `chatd` asks `fs.irc_password` whether it may.
  --
  local function irc_call(op, e, secret)
    return keyring_call(op, e, secret, irc_keys_cap)
  end

  function ns.irc_password(service, account)
    if not irc_keys_cap then return nil, "this program has no access to Chat's passwords" end

    local r, why = irc_call("get", { kind = 10, service = service, account = account })

    if not r then return nil, why end
    return r.secret
  end

  function ns.irc_password_keep(service, account, secret, title)
    if not irc_keys_cap then return nil, "this program has no access to Chat's passwords" end

    local r, why = irc_call("put", { kind = 10, service = service, account = account,
                                     title = title }, secret)

    if not r then return nil, why end
    return r.entry
  end

  --
  -- **The networks Wi-Fi remembers, through the keyring's `wifi` door**
  -- (`docs/wifi.md` W9a, question 2): service the network's name, account
  -- its security ("WPA2", or "open" with no secret), the entry's at-start
  -- flag its "Join when Kosmos starts" - which W9b's `wifid` reads at start.
  -- `wifi.lua` is the one caller. The functions exist only where the door
  -- was handed, so a window asks `fs.wifi_password_keep` whether it may.
  --
  local function wifi_call(op, e, secret)
    if not wifi_keys.cap then return nil, "this program has no access to Wi-Fi's passwords" end

    return keyring_call(op, e, secret, wifi_keys.cap)
  end

  function ns.wifi_password(service, account)
    local r, why = wifi_call("get", { kind = 2, service = service, account = account })

    if not r then return nil, why end
    return r.secret or ""
  end

  function ns.wifi_password_keep(service, account, secret, title, at_start)
    local r, why = wifi_call("put", { kind = 2, service = service, account = account,
                                      title = title, flags = at_start and 1 or 0 }, secret)

    if not r then return nil, why end
    return r.entry
  end

  function ns.wifi_passwords()
    local out, after = {}, 0

    while true do
      local r, why, code = wifi_call("list", { id = after })

      if not r then
        if code == 3 then return out end
        return nil, why
      end

      out[#out + 1] = r.entry
      after = r.entry.id
    end
  end

  function ns.wifi_password_forget(id)
    local r, why = wifi_call("forget", { id = id })

    if not r then return nil, why end
    return true
  end

  --
  -- **Model services' API keys, through the keyring's `models` door**
  -- (`docs/xavierclient.md` L3), kept long since a key may pass 128 bytes.
  -- `service` is a file's name in `askmodel/`.
  --
  function ns.has_model_keys() return wifi_keys.models ~= nil end

  local function model_call(op, service, secret, title)
    if not wifi_keys.models then return nil, "this program has no access to the services' keys" end

    return keyring_long_call(op, { service = "model://" .. service, account = "API key",
                                    title = title }, secret, wifi_keys.models)
  end

  function ns.model_key(service)
    local r, why = model_call("get", service)

    if not r then return nil, why end
    return r.secret
  end

  function ns.model_key_keep(service, key, title)
    local r, why = model_call("put", service, key, title)

    if not r then return nil, why end
    return true
  end

  function ns.model_key_forget(service)
    local kept, why = model_call("get", service)

    if not kept then return nil, why end

    local r, wrong = keyring_call("forget", { id = kept.id }, nil, wifi_keys.models)

    if not r then return nil, wrong end
    return true
  end

  -- Forgotten by (service, account): the entry's number looked up through
  -- the door, which lists its own kind alone.
  function ns.irc_password_forget(service, account)
    if not irc_keys_cap then return nil, "this program has no access to Chat's passwords" end

    local after = 0

    while true do
      local r, why, code = irc_call("list", { id = after })

      if not r then
        if code == 3 then return nil, "the keyring has nothing for that" end
        return nil, why
      end

      if r.entry.service == service and r.entry.account == account then
        local f, fwhy = irc_call("forget", { id = r.entry.id })

        if not f then return nil, fwhy end
        return true
      end

      after = r.entry.id
    end
  end

  local function share_call(op, ask, offset, flags)
    local capability, why = share_at("/Network")

    if not capability then return nil, why end

    local data = ""

    if ask then
      local key = tostring(ask.key or "")

      if #key ~= 32 then key = string.rep("\0", 32) end

      data = string.pack(SHARE_ASK, share_field(ask.address, 48),
                         share_field(ask.share, 40), share_field(ask.account, 32),
                         share_field(ask.password, 256), key)
    end

    local e, more, count, length, next_at, moved, size, _, _, _, _, _, _, _, blob =
      sys.disk_call(capability, SHARE_OP[op], "", offset or 0, 0, flags or 0, data)
    data = nil

    if not e then return nil, tostring(more) end

    if e ~= 0 then
      if e >= 64 then return nil, blob:sub(1, length) end
      return nil, "smbfs did not understand that"
    end

    return { more = more ~= 0, count = count, offset = next_at, blob = blob,
             bytes = moved, size = size, length = length }
  end

  -- Does a server answer? Asked, and answered at once; `share_status`
  -- says how it went.
  function ns.share_probe(address)
    local r, why = share_call("probe", { address = address })

    if not r then return nil, why end
    return true
  end

  -- Sign in and connect to a share: begun, and answered at once.
  -- `remember`: once the server takes the password, the keyring keeps it
  -- (`keyring.md`, K5). No password: the one the keyring keeps; no account
  -- either: the account it keeps for that address.
  -- `key`: for SFTP, the 32 bytes of the server key this machine expects
  -- (from `share_key` the first time); a server proving another is refused.
  function ns.share_connect(address, share, account, password, remember, key)
    local r, why = share_call("connect", { address = address, share = share,
                                           account = account,
                                           password = password, key = key }, 0,
                              remember and 1 or 0)

    if not r then return nil, why end
    return true
  end

  -- What an SFTP server proved, after a probe and before any password,
  -- and once signed in the folder it starts this account in: a table of
  -- `algorithm`, `key` (32 bytes), `fingerprint` as OpenSSH prints it and
  -- `home` ("" until signed in). Nil and why until it has proved one.
  function ns.share_key(address)
    local r, why = share_call("key", { address = address })

    if not r then return nil, why end

    local algorithm, key, fingerprint, home = string.unpack(SHARE_KEY, r.blob)
    local function text(field) return (field:gsub("%z.*$", "")) end

    return { algorithm = text(algorithm), key = key,
             fingerprint = text(fingerprint), home = text(home) }
  end

  -- The account the keyring keeps for an address, or nil.
  function ns.share_remembered(address)
    local r = share_call("remembered", { address = address })

    if not r then return nil end
    local account = r.blob:sub(1, r.length or 0)
    return account ~= "" and account or nil
  end

  function ns.share_disconnect(address)
    local r, why = share_call("disconnect", { address = address })

    if not r then return nil, why end
    return true
  end

  -- Try now (step N5): a server that is away, signed into again at once
  -- from what smbfs kept. Begun, and answered at once.
  function ns.share_retry(address)
    local r, why = share_call("retry", { address = address })

    if not r then return nil, why end
    return true
  end

  --
  -- **A server's shares** (step N6): what it offers, each with what was
  -- asked of it - "offered", "asking", "connected", "refused" - and
  -- `known` once the server's own list has been heard; until then only the
  -- shares asked for, and the caller asks again on its own clock. Answered
  -- at once, as everything of smbfs's is.
  --
  local SHARE_OFFERED = "<c40I4I4"
  local SHARE_OFFERED_BYTES = 48
  local SHARE_TREES = { [0] = "offered", "asking", "connected", "refused" }

  function ns.share_shares(address)
    local list, offset = { known = false }, 0

    repeat
      local r, why = share_call("shares", { address = address }, offset)

      if not r then return nil, why end

      list.known = r.bytes == 1

      for i = 1, r.count do
        local name, state, kind = string.unpack(SHARE_OFFERED, r.blob,
                                                (i - 1) * SHARE_OFFERED_BYTES + 1)

        list[#list + 1] = { name = trim(name), state = SHARE_TREES[state] or "unknown",
                            kind = kind }
      end

      offset = r.offset
    until not r.more or r.count == 0

    return list
  end

  -- What each server asked for is doing: a list, each a table.
  function ns.share_status()
    local list, offset = {}, 0

    repeat
      local r, why = share_call("status", nil, offset)

      if not r then return nil, why end

      -- How many times smbfs has answered this, counting this one (N6).
      list.served = list.served or r.size

      for i = 1, r.count do
        local at = (i - 1) * SHARE_SERVER_BYTES + 1
        local address, name, share, account, why_, state, dialect, signing,
              sealing, probe, trying, sign_ins, next_try_ms, ms =
          string.unpack(SHARE_SERVER, r.blob, at)

        list[#list + 1] = {
          address = trim(address), name = trim(name), share = trim(share),
          account = trim(account), why = trim(why_),
          state = SHARE_STATES[state] or "unknown",
          dialect = SHARE_DIALECTS[dialect], signing = signing ~= 0,
          sealing = sealing ~= 0, probe = probe ~= 0, in_state_ms = ms,
          trying = trying ~= 0, sign_ins = sign_ins, next_try_ms = next_try_ms,
        }
      end

      offset = r.offset
    until not r.more or r.count == 0

    return list
  end

  -- A page's names or paths: `count` of them, each ending in a zero byte.
  local function disk_names(r, into)
    local at = 1

    for _ = 1, r.count do
      local stop = r.blob:find("\0", at, true) or (r.length + 1)

      into[#into + 1] = r.blob:sub(at, stop - 1)
      at = stop + 1
    end

    return into
  end

  -- `.super`, as the table the disk server in Lua made of it.
  local function disk_super(blob)
    local v = { string.unpack(DISK_SUPER, blob) }
    local s = {}
    local sectors, bytes, sector_size, present, formatted, free_known,
          free_blocks = table.unpack(v, 1, 7)
    local sb_fields = { "magic", "version", "block_size", "blocks", "bitmap_at",
                        "bitmap_blocks", "inodes_at", "inode_count",
                        "journal_at", "data_at" }
    local searched, looks = v[19], v[20]
    local first, found = v[33], v[34]
    local why, where, flush_why, free_why = trim(v[35]), trim(v[36]),
                                            trim(v[37]), trim(v[38])

    if present == 0 then
      return { sectors = 0, sector_size = 0, bytes = 0, formatted = false,
               present = false, why = why }
    end

    s.sectors, s.sector_size, s.bytes = sectors, sector_size, bytes
    s.present = true
    s.formatted = formatted ~= 0
    s.where = (where ~= "") and where or nil
    s.flush_why = (flush_why ~= "") and flush_why or nil

    if searched ~= 0 then
      local stops = {}

      for i, name in ipairs(STICK_STEPS) do
        if v[20 + i] > 0 then stops[name] = v[20 + i] end
      end

      s.search = { looks = looks, stops = stops,
                   first = (first ~= 0) and first or nil,
                   found = (found ~= 0) and found or nil }
    end

    if not s.formatted then
      s.why = "not a kosmos filesystem"
      return s
    end

    for i, name in ipairs(sb_fields) do s[name] = v[7 + i] end

    s.created = v[18]

    if free_known ~= 0 then
      s.free_blocks = free_blocks
    else
      s.free_why = free_why
    end

    return s
  end

  local function disk_request(capability, op, rest, extra, pass)
    extra = extra or {}

    local name = (tostring(rest or "")):match("([^/]+)$")
    local special = name and name:lower()

    -- `.programs`: which programs read and wrote this disk or share, every
    -- page (Disk Monitor's D2).
    if op == "read" and special == ".programs" then
      local rows, why = device_programs(function(from)
        local r, err = disk_call(capability, DISK_OP_PROGRAMS, rest, from)

        if not r then return nil, err end

        return r.blob, r.count, r.more
      end)

      if not rows then return nil, why end

      return { ok = true, value = rows }
    end

    if op == "read" and (special == ".super" or special == ".device") then
      local r, e = disk_call(capability, (special == ".super") and DISK_OP_SUPER
                                         or DISK_OP_DEVICE, rest)

      if not r then return nil, e end

      if special == ".super" then return { ok = true, value = disk_super(r.blob) } end

      return { ok = true, value = device_counts(r.blob) }
    end

    if op == "write" and special == ".format" then
      local r, e = disk_call(capability, DISK_OP_FORMAT, rest, 0, 0, 0,
                             tostring(extra.value or ""))

      if not r then return nil, e end

      return { ok = true, value = disk_super(r.blob) }
    end

    --
    -- **A file's size set** (`docs/linux.md` L1b): `size`, the bytes it
    -- ends at - grown with zeroes or cut - and made when `create` says so;
    -- WRITE_AT with nothing written and DISK_CUT. How a sandbox's disk of
    -- gigabytes is made, a piece at a time.
    --
    --
    -- **A range of a file written from a region** (`docs/diskfs.md`,
    -- *Writing at an offset*): the region's first `bytes` at `offset`, the
    -- file grown when they end past it, and made first when `create` says
    -- so - each piece one transaction. What lets a copy of any size go a
    -- piece at a time (`files.copy`), where `write` replaces a file whole.
    --
    if op == "write_at" then
      local at = math.tointeger(tonumber(extra.offset))
      local bytes = math.tointeger(tonumber(extra.bytes))

      if not at or at < 0 then return nil, "an offset is a whole number of bytes" end
      if not bytes or bytes < 0 then return nil, "a length is a whole number of bytes" end

      local r, e = disk_call(capability, 16, rest, at, bytes,
                             DISK_REGION | (extra.create and 2 or 0), nil, pass)

      if not r then return nil, e end

      return { ok = true, bytes = r.bytes }
    end

    if op == "size" then
      local size = math.tointeger(tonumber(extra.size))

      if not size or size < 0 then return nil, "a size is a whole number of bytes" end

      local r, e = disk_call(capability, 16, rest, size, 0, 4 | (extra.create and 2 or 0))

      if not r then return nil, e end

      return { ok = true }
    end

    if op == "rows" then
      local r, e = disk_call(capability, DISK_OP_ROWS, rest, tonumber(extra.offset) or 0,
                             0, DISK_REGION, nil, pass)

      if not r then return nil, e end

      return { ok = true, count = r.count, more = r.more, next = r.offset }
    end

    local code = DISK_OPS[op]

    if not code then
      return nil, "no such operation: " .. tostring(op)
    end

    if op == "list" then
      local entries, at, heard_ms = {}, tonumber(extra.offset) or 0, nil

      repeat
        local r, e = disk_call(capability, code, rest, at, 0, 0, entries[#entries])

        if not r then return nil, e end

        disk_names(r, entries)
        heard_ms = heard_ms or r.heard_ms
        at = r.offset
      until not r.more

      --
      -- **As last heard** (`docs/sharing.md`, step N3): a share's server
      -- that did not answer within its bound is answered for from memory,
      -- and the listing says so on itself - `entries.last_heard_ms`, how
      -- long ago the server last answered - beside the names, so every
      -- caller that only wants the names reads them as before.
      --
      entries.last_heard_ms = heard_ms
      return { ok = true, entries = entries }
    end

    if op == "read" then
      local offset = tonumber(extra.offset) or 0

      if extra.into then
        local r, e = disk_call(capability, code, rest, offset,
                               tonumber(extra.bytes) or math.maxinteger,
                               DISK_REGION, nil, pass)

        if not r then return nil, e end

        return { ok = true, bytes = r.bytes, size = r.size }
      end

      local r, e = disk_call(capability, code, rest, offset)

      if not r then return nil, e end

      local bytes = r.blob:sub(1, r.length)

      --
      -- A table stored as text comes back as one, whole, read as values -
      -- and a file broken by hand is refused with its line.
      --
      if offset == 0 and tabletext and tabletext.is(bytes) then
        local parts, more, at = { bytes }, r.more, r.offset

        while more do
          local n, ne = disk_call(capability, code, rest, at)

          if not n then return nil, ne end

          parts[#parts + 1] = n.blob:sub(1, n.length)
          more, at = n.more, n.offset
        end

        local value, why = tabletext.decode(table.concat(parts))

        if value == nil then return nil, rest .. " is not a table Kosmos can read: " .. why end

        return { ok = true, value = value }
      end

      -- A value stored as one by an older build comes back as one, whole.
      if offset == 0 and bytes:sub(1, #DISK_VALUE_MARK) == DISK_VALUE_MARK then
        local parts, more, at = { bytes }, r.more, r.offset

        while more do
          local n, ne = disk_call(capability, code, rest, at)

          if not n then return nil, ne end

          parts[#parts + 1] = n.blob:sub(1, n.length)
          more, at = n.more, n.offset
        end

        local value, perr = sys.unpack(table.concat(parts):sub(#DISK_VALUE_MARK + 1))

        if value == nil then
          return nil, "stored value is damaged: " .. tostring(perr)
        end

        return { ok = true, value = value }
      end

      return { ok = true, value = bytes, more = r.more }
    end

    if op == "write" then
      if extra.from then
        local r, e = disk_call(capability, code, rest, 0,
                               tonumber(extra.bytes) or 0, DISK_REGION, nil, pass)

        if not r then return nil, e end

        return { ok = true, bytes = r.bytes }
      end

      local body = extra.value or ""

      --
      -- **A table is written as text** (`tabletext`; Diego, 4 October: "I
      -- don't like binary files for settings for anything in the system"):
      -- Lua's table syntax under a first line that says so, read back as
      -- values only. It was `DISK_VALUE_MARK` and the serialiser's bytes,
      -- which is still read, below, and becomes text the next time it is
      -- written.
      --
      if type(body) == "table" then
        if not tabletext then return nil, "cannot store a table: no table-as-text reader" end

        local text, terr = tabletext.encode(body)

        if not text then return nil, "cannot store that: " .. tostring(terr) end

        body = text
      elseif type(body) ~= "string" then
        body = tostring(body)
      end

      if #body <= DISK_DATA_MAX then
        local r, e = disk_call(capability, code, rest, 0, #body, 0, body)

        if not r then return nil, e end

        return { ok = true }
      end

      -- Larger than a request: through a region sized to it, given back after.
      local region = sys.memory((#body + 4095) // 4096)

      if not region then return nil, "no memory for a write of " .. #body .. " bytes" end

      sys.region_write(region, 0, body)

      local r, e = disk_call(capability, code, rest, 0, #body, DISK_REGION, nil, region)

      sys.release(region)

      if not r then return nil, e end

      return { ok = true }
    end

    if op == "getattr" then
      local r, e = disk_call(capability, code, rest)

      if not r then return nil, e end

      if r.node.kind == 3 then return { ok = true, attrs = { kind = "device" } } end

      local parts, more, at = { r.blob:sub(1, r.length) }, r.more, r.offset

      while more do
        local n, ne = disk_call(capability, code, rest, at)

        if not n then return nil, ne end

        parts[#parts + 1] = n.blob:sub(1, n.length)
        more, at = n.more, n.offset
      end

      local stored, attrs = table.concat(parts), {}

      if #stored > 0 then
        attrs = sys.unpack(stored)

        if type(attrs) ~= "table" then
          return nil, "the attributes did not unpack"
        end
      end

      -- What was said about it, then what it is, which overwrites.
      local node = r.node

      attrs.kind = (node.kind == 2) and "directory" or attrs.kind or "file"
      attrs.size = node.size
      attrs.mtime = node.mtime
      attrs.modified = node.dated and node.modified or nil
      attrs.created = node.created        -- kfs 2: when it was made, if known
      attrs.extents = node.extents
      attrs.last_heard_ms = r.heard_ms

      return { ok = true, attrs = attrs }
    end

    if op == "setattr" or op == "query" then
      local given = (op == "setattr") and extra.attrs or extra.where

      if type(given) ~= "table" then
        return nil, (op == "setattr") and "setattr wants a table of attributes"
                    or "a query wants a table of attributes"
      end

      local packed, perr = sys.pack(given)

      if not packed then return nil, tostring(perr) end

      if op == "setattr" then
        local r, e = disk_call(capability, code, rest, 0, 0, 0, packed)

        if not r then return nil, e end

        return { ok = true }
      end

      local paths, at = {}, 0

      repeat
        local r, e = disk_call(capability, code, rest, at, 0, 0, packed)

        if not r then return nil, e end

        disk_names(r, paths)
        at = r.offset
      until not r.more

      table.sort(paths)
      return { ok = true, paths = paths }
    end

    -- `delete`, `mkdir`, and `rename`, whose destination arrives here
    -- already in the server's own path space (`ns.send`).
    local r, e = disk_call(capability, code, rest, 0, 0, 0,
                           (op == "rename") and tostring(extra.to or "") or nil)

    if not r then return nil, e end

    return { ok = true }
  end

  --
  -- **`/Kosmos/Kits`, answered here.** A kit is C in this process's own
  -- image, so no server holds it and nothing needs asking: the folder lists
  -- the kits this image has, each one a thing to `use` and never a file to
  -- read (`roadmap.md` 6s c).
  --
  local function kits_request(op, rest)
    local name = (rest or ""):match("^/?([^/]+)$")
    local names = sys.kit_names and sys.kit_names() or {}

    if op == "list" then
      if name then return nil, "not a directory" end

      return { ok = true, entries = names }
    end

    if op == "getattr" then
      if not name then return { ok = true, attrs = { kind = "directory" } } end

      for _, k in ipairs(names) do
        if k:lower() == name:lower() then
          return { ok = true, attrs = { kind = "kit" } }
        end
      end

      return nil, "no such path: " .. tostring(rest)
    end

    return nil, ('a kit is C, and is used rather than read: use("/Kosmos/Kits/%s")')
                :format(tostring(name))
  end

  --
  -- **What a share's server is asked under `/Network`** (`docs/sharing.md`,
  -- *`/Network` is already somebody's*): every file operation, through the
  -- mount's second capability, in `diskproto.h` as `/Home` is. What the
  -- stack is asked - connect, ping, resolve - never comes this way; it goes
  -- through the network kit's `net_at`, as it always has.
  --
  --
  -- **What a read-only mount refuses** - a system application's folder,
  -- `/Kosmos/Apps/JetSki`, or `/Kosmos/WebKit`, which are on the disk
  -- (`ns.mount_system_apps`):
  -- anything that would change it, refused here with a sentence, before
  -- any server is asked.
  --
  local CHANGES = { write = true, delete = true, rename = true, mkdir = true,
                    setattr = true, write_at = true, size = true }

  -- `readonly` is "given" for a folder a program was given to read.
  local function part_of_kosmos(path, readonly)
    return tostring(path) .. (readonly == "given" and ": this program can read it but not change it"
                              or " is part of Kosmos, and read only")
  end

  local SHARE_FILE_OPS = { list = true, getattr = true, read = true, write = true,
                           write_at = true, size = true,
                           delete = true, rename = true, mkdir = true,
                           setattr = true, query = true }

  local function request(op, path, extra, pass, again)
    local capability, rest, prefix, proto, _, also, readonly = resolve(path)

    -- How full the disk is, for a program held to some of its folders.
    if not capability and op == "read" and ns.handed and ns.handed[1] and fold(path) == "/home/.super" then
      return disk_request(ns.handed[1].cap, op, path, extra)
    end

    if not capability then
      -- The sentence design.md 2 asks for. Nothing was denied; there is
      -- simply no such path in this process's world.
      return nil, "no such path: " .. path
    end

    if readonly and CHANGES[op] then return nil, part_of_kosmos(path, readonly) end

    if proto == "net" and also and SHARE_FILE_OPS[op] then
      return disk_request(also, op, rest, extra, pass)
    end

    if proto == "kits" then
      return kits_request(op, rest)
    end

    if proto == "console" then
      return con_request(capability, op, extra)
    end

    if proto == "ram" then
      return ram_request(capability, op, rest, extra, pass, path)
    end

    if proto == "disk" then
      return disk_request(capability, op, rest, extra, pass)
    end

    if proto == "dev" then
      return dev_request(capability, op, rest)
    end

    if proto == "drives" then
      return drives_request(capability, op, rest, extra, pass)
    end

    if proto == "bin" then
      return bin_request(capability, op, rest, extra, pass)
    end

    if proto == "app" then
      -- The name is whatever is left of the path after the mount prefix,
      -- with the slash `resolve` leaves on the front taken off.
      return app_request(capability, op,
                         (rest or ""):match("([^/]+)$") or "",
                         extra and extra.pass)
    end

    --
    -- **Every other protocol is a declared shape, and a table is not one.**
    --
    -- A mount with no protocol is an application's own name in `/Running`,
    -- which takes tables, and nothing else does: every system server speaks a
    -- declared shape. A mount that names one is a C server with a
    -- struct of its own, reached through its kit (`fs.raw`, the network
    -- kit), and a table sent to it is answered as though it were that
    -- struct. That is what happened on 19 September: `find` asks every
    -- mount, `/Devices/backlight` answered its table with BACKLIGHT_ERR_BAD_OP,
    -- and the reply's first byte, 2, unpacked as the Lua value `true` - so
    -- init indexed a boolean. `/Devices/audio` and `/Devices/blocks` had been sent
    -- the same tables for months and survived only because their BAD_OP
    -- numbers unpack as `false` and as a string, which read as a failure. Refused here, with a sentence,
    -- which is what `ns.send` already does for the same reason.
    --
    if proto then
      return nil, path .. " speaks a fixed protocol; there is no `"
                  .. tostring(op) .. "` on it"
    end


    local req = { type = op, path = rest }
    if extra then for k, v in pairs(extra) do req[k] = v end end

    local mine = answered_here(prefix, req)

    if mine then
      if not mine.ok then return nil, mine.error end
      return mine
    end

    local reply, err = sys.call(capability, req, pass)

    if not reply and not again and forget_if_gone(path, err) then
      return request(op, path, extra, pass, true)
    end

    if not reply then return nil, err end
    if not reply.ok then return nil, reply.error end
    return reply
  end

  --
  -- The names that exist under `path` because something is *mounted* there.
  --
  -- This is the one question no server can answer. A server knows what it
  -- holds; only the namespace knows what has been attached to it and where,
  -- and the mount table lives in this process and nowhere else. Without it
  -- `/` is not a directory at all - there is no server for it, so listing it
  -- returns "no such path" while `/Temporary` and `/Devices` both plainly exist.
  --
  -- Only the immediate child: with `/Devices/console` mounted, `/` contains
  -- `dev` and not `dev/console`, which is what a directory means.
  local function mounted_under(path)
    local prefix = (path == "/") and "/" or (path .. "/")
    local key, inside = fold(path), fold(prefix)
    local seen, names = {}, {}

    for _, m in ipairs(mounts) do
      -- Not a name a registry was asked for (`lookup_into`): the registry's
      -- own list already says each live one, and a name looked up once and
      -- since gone stayed in `/Running`'s listing until a request through it
      -- failed - after Cancel closed the Open panel, for as long as nobody
      -- asked it anything (`testing.md` 18.1123).
      if m.key ~= key and m.key:sub(1, #inside) == inside
         and not looked_up[m.key] then
        local child = m.prefix:sub(#prefix + 1):match("^([^/]+)")

        if child and not seen[fold(child)] then
          seen[fold(child)] = true
          names[#names + 1] = child
        end
      end
    end

    return names
  end

  -- Everything mounted, as a list of prefixes.
  --
  -- The honest answer to "what can this process reach", and a process
  -- asking that is asking about itself: the table is in here and nowhere
  -- else, so nothing outside can answer it.
  --
  -- Every volume on every drive, with what a sidebar needs to draw one.
  --
  -- **Its own verb, because nothing else could reach the operation.**
  -- `/Drives` speaks a declared shape, so `ns.send` refuses it - a struct
  -- server must not be handed an arbitrary table - and `ns.raw` would make
  -- the caller pack `drivesproto.h` itself, which is exactly the knowledge a
  -- namespace exists to hold. `fs.list("/Drives")` gives the names; this
  -- gives the filesystem, the size, how much is free, whether that number
  -- was counted or is FAT32's hint, and the unit and partition - which are
  -- the stable handle, since a *name* can renumber when a drive is replugged.
  --
  function ns.volumes(path)
    -- Every page: a page holds four volumes since each says what its
    -- partition and superblock are (6 December 2026), and a machine with a
    -- stick and two disks has more than four.
    local all, from = {}, 0

    repeat
      local r, e = request("volumes", path or "/Drives", { offset = from })

      if not r then
        if from == 0 then return nil, e end
        break
      end

      for _, v in ipairs(r.volumes or {}) do all[#all + 1] = v end

      from = #all
    until not r.more or #(r.volumes or {}) == 0

    return all
  end

  --
  -- What the Storage Kit may reach (`docs/w3.md` W3d): the mounts whose
  -- servers speak a file protocol the kit knows, with what `resolve` would
  -- send them. Handed over once, by the runner, with `sys.storage_start`.
  -- `/Network` goes with them when this program was given one: what a
  -- ported library's `socket` reaches (W3e), and nothing else; and
  -- `/Devices/audio`, which a film's sound plays through from C (M4). What
  -- `mount_given` mounts went to the kit there.
  --
  function ns.storage_mounts()
    local out = {}
    for _, m in ipairs(mounts) do
      if math.type(m.cap) == "integer"
         and (m.proto == "disk" and not (ns.confined and m.root == m.prefix) or m.proto == "ram" or m.proto == "bin"
              or (m.proto == "net" and m.prefix == "/Network")
              or (m.proto == "audio" and m.prefix == "/Devices/audio")) then
        out[#out + 1] = { prefix = m.prefix, cap = m.cap, root = m.root, proto = m.proto }
      end
    end
    return out
  end

  function ns.mounts()
    local out = {}
    for _, m in ipairs(mounts) do out[#out + 1] = m.prefix end
    table.sort(out)
    return out
  end

  --
  -- **What a worker's namespace is made from** (`docs/nowait.md` N2): every
  -- mount and every door, as values that cross to another Lua state on a
  -- thread of this process (`user/kits/thread/`). The capabilities are the
  -- process's, valid on any of its threads, so the copy reaches the same
  -- servers. What is not copied is what belongs to the window: a name it
  -- answers itself (`answer_here`), and what a registry was asked once,
  -- which the worker asks again.
  --
  function ns.for_worker()
    local out = { mounts = {}, autos = {}, confined = ns.confined, doors = {
      keyring = keyring_cap, mail_keys = mail_keys_cap, irc_keys = irc_keys_cap,
      wifi_keys = wifi_keys.cap, model_keys = wifi_keys.models,
      sharing = sharing_cap, tunnel = tunnel_cap, permits = permits_cap } }

    for _, m in ipairs(mounts) do
      if math.type(m.cap) == "integer" or m.cap == true then
        out.mounts[#out.mounts + 1] = { prefix = m.prefix, cap = m.cap, root = m.root,
                                        proto = m.proto, also = m.also,
                                        readonly = m.readonly }
      end
    end

    for _, a in ipairs(autos) do
      if math.type(a.cap) == "integer" then
        out.autos[#out.autos + 1] = { prefix = a.prefix, cap = a.cap }
      end
    end

    return out
  end

  --
  -- **A capability to part of the disk** (`docs/confine.md` C3), to hand to
  -- another program. `paths` are folders or files this one reaches, each its
  -- path after "r", to read, or "w", to change as well. Those in /Home may
  -- have come to this program one by one: the disk knows which are its own.
  -- Returns the capability and the list for `ns.mount_narrowed` there, or nil
  -- and why.
  -- With `starting`, for a program about to run: what this one does not hold
  -- is left out, what it may only read is given to read, and the system's
  -- applications on the disk are reached.
  --
  function ns.narrow(paths, starting)
    local held, held_home, list, given = nil, false, {}, {}

    for _, p in ipairs(paths) do
      local how, path = p:match("^([rw])(/.+)$")
      local cap, rest, _, proto, _, _, readonly = resolve(path or "")

      local home = path and fold(path):match("^/home/") ~= nil

      if cap and proto == "disk" and (held == nil or cap == held or held_home and home) then
        if readonly and starting then how = "r" end

        held, held_home = held or cap, held == nil and home or held_home
        list[#list + 1] = how .. rest .. "\0"
        given[#given + 1] = how .. path
      elseif not starting then
        return nil, tostring(path) .. " is not on the disk this program holds"
      end
    end

    if not held then return nil, "no paths" end

    if starting then
      for _, folder in ipairs({ "Apps", "WebKit", "Media" }) do
        list[#list + 1] = "r/Home/System/" .. folder .. "\0"
      end
    end

    list = table.concat(list)

    if #list > DISK_DATA_MAX then return nil, "more paths than one capability takes" end

    local raw, cap = sys.call_raw(held, string.pack("<I4I4I8I8I4I4c512c1024", 21, 0, 0, 0,
                                                    #list, 0, "", list))

    if not raw then return nil, tostring(cap) end

    local err = string.unpack("<I4", raw)

    if err ~= 0 then return nil, disk_error(err, "", 0) end

    return cap, table.concat(given, "\0")
  end

  -- Whether `path` is on the disk, rather than in memory.
  function ns.on_disk(path)
    local cap, _, _, proto = resolve(path)

    return cap ~= nil and proto == "disk"
  end

  -- The folders process `id` was given, as `ns.narrow` takes them; false when
  -- it is not held to any; or nil and why. For a program that reaches all of
  -- `/Home`.
  function ns.held(id)
    local cap, _, _, proto = resolve("/Home")

    if not cap or proto ~= "disk" then return false end

    local list, from = {}, 0

    repeat
      local r, why = disk_call(cap, 23, "/Home", id, 0, from)

      if not r then return nil, why end
      if r.length == 0 and from == 0 then return false end

      for how, path in r.blob:sub(1, r.length):gmatch("([rw])([^%z]+)") do
        list[#list + 1] = how .. "/" .. path
      end

      from = r.more and r.offset or nil
    until not from

    return list
  end

  -- The same for a program's file: the folders its own line gives it, or
  -- false when it has none.
  function ns.folders_of(program)
    local attrs = ns.getattr(program)
    local line = IMAGES.declared(ns, program, attrs)

    return line and IMAGES.folders(ns, program, line, IMAGES.permitted(ns, program, attrs, nil, function() end)) or false
  end

  -- The folder `file` is in, to read, when `program` steps through folders.
  function ns.beside(program, file)
    return IMAGES.beside(IMAGES.declared(ns, program, ns.getattr(program)), file)
  end

  -- What `ns.narrow` made, mounted path by path. A folder above one of them
  -- is made up by this table, and lists only what is mounted below it.
  function ns.mount_narrowed(cap, given)
    ns.confined = {}
    ns.mount_given(cap, given)
  end

  -- The same for more of the disk, given to a program that runs: a file a
  -- person chose for it (`panel.lua`).
  function ns.mount_given(cap, given)
    ns.confined = ns.confined or {}
    ns.handed = ns.handed or {}
    ns.handed[#ns.handed + 1] = { cap = cap, given = given }

    for how, path in given:gmatch("([rw])([^%z]+)") do
      ns.confined[#ns.confined + 1] = how .. path
      ns.mount(path, cap, path, "disk", nil, how == "r" and "given" or nil)
      sys.storage_give(path, cap)
    end
  end

  -- Whether `list`, as `ns.held` returns it, reaches `path`: "w", "r" or nil.
  function ns.reaches(list, path) return IMAGES.reaches(list, path) end

  -- `path` taken from process `id` at once, with everything in it. Returns how
  -- many of the folders and files it was given went.
  function ns.take(id, path)
    local cap, rest, _, proto = resolve(path)

    if not cap or proto ~= "disk" then return 0 end

    local r = disk_call(cap, 24, rest, id)

    return r and r.count or 0
  end

  -- `cap`, which `ns.narrow` made, is process `id`'s from now on and ends
  -- with it.
  function ns.narrow_for(cap, id)
    return disk_call(cap, 22, "", id) ~= nil
  end

  function ns.list(path)
    local r, e = request("list", path)
    local entries = r and r.entries

    -- A server with more to say than fits in a message says so, exactly
    -- as `read` does. One that has never heard of `more` answers once and
    -- this loop does not run, which is what every server here did before
    -- the disk grew directories big enough to need it.
    while r and r.more and entries do
      local next_r = request("list", path, { offset = r.offset })

      if not next_r or not next_r.entries then break end

      for _, name in ipairs(next_r.entries) do
        entries[#entries + 1] = name
      end

      r = next_r
    end

    local attached = mounted_under(path)

    -- Whatever the server said, plus whatever is mounted below it. Both are
    -- true: `/Devices` holds cpu and memory because the device server says so,
    -- and it holds `console` because something else was attached there.
    if entries then
      local seen = {}
      for _, n in ipairs(entries) do seen[fold(n)] = true end
      for _, n in ipairs(attached) do
        if not seen[fold(n)] then entries[#entries + 1] = n end
      end
      table.sort(entries)
      return entries
    end

    -- No server for this path. If something is mounted below it, it is a
    -- directory made entirely of mount points - which is exactly what `/`
    -- is - and if nothing is, the error the server gave stands.
    if #attached > 0 then
      table.sort(attached)
      return attached
    end

    return nil, e
  end

  --
  -- A value larger than a message, in pieces.
  --
  -- MSG_BYTES is 2048 and a program is several kilobytes of Lua, so a read
  -- has to be able to span messages. Raising the message size was the other
  -- option and is the wrong one: `struct thread` embeds one, so every thread
  -- would pay for it, and `sys_call` keeps one on a 16 KB exception stack.
  --
  -- A server holding something large answers with `more = true` and honours
  -- `offset`. One that does not ignores the field and returns everything,
  -- which is what every server here did before this existed and still does.
  function ns.read(path)
    local r, e = request("read", path)
    if not r then return nil, e end
    if not r.more then return r.value end

    local parts = { r.value }
    local offset = #r.value

    while true do
      local n, err = request("read", path, { offset = offset })
      if not n then return nil, err end

      parts[#parts + 1] = n.value
      offset = offset + #n.value

      if not n.more then break end
    end

    return table.concat(parts)
  end

  --
  -- The same read, without ever holding the whole thing.
  --
  --   for piece in fs.chunks("/Home/song.mp3") do decode(piece) end
  --
  -- `ns.read` streams correctly and then undoes the benefit on its last
  -- line: it concatenates the pieces, so a four-megabyte file is fetched
  -- two kilobytes at a time and then fails on a two-megabyte heap. The
  -- protocol was never the limit. Accumulating was.
  --
  -- This is what anything long enough to matter should use - audio being
  -- the case that asked for it. A round trip is about 1.8 ms and carries
  -- roughly two kilobytes, so a stream runs at about a megabyte a second,
  -- which is seventy times what playing an MP3 needs. There is no reason
  -- to reach for shared pages until something needs to jump around inside
  -- a large file rather than read it through.
  --
  -- Returns an iterator, so the caller writes a `for` loop and the pieces
  -- are collected by the garbage collector as it goes.
  --
  --
  -- `read(fd, buf, n)`. The file may be any size; the buffer is yours.
  --
  --   local buf = sys.memory(16)                    -- 64 KB of pages
  --   local n = fs.read_into("/Home/big.img", buf, 0, 65536)
  --
  -- Returns how many bytes arrived, and the file's total size, so a caller
  -- can walk a large file a window at a time without asking twice.
  --
  function ns.read_into(path, region, offset, bytes)
    local r, e = request("read", path,
                         { into = true, offset = offset or 0,
                           bytes = bytes }, region)

    if not r then return nil, e end

    return r.bytes, r.size
  end

  --
  -- A folder's rows written into `region`, laid out as `rowsproto.h` says,
  -- for the Folder Kit to sort and filter. Returns how many rows, whether
  -- more follow, and the offset to ask from next; or nil and why.
  --
  -- A disk writes them itself. Anything else is listed and asked about
  -- here, one name at a time, and the same records are packed.
  --
  local ROWS_HEAD, ROWS_ROW = "<I4I4I4I4I8", "<I8I8I8I8I4I4I4I4I2I2I4I4I4"
  local ROWS_MAGIC, ROWS_HEAD_BYTES, ROWS_ROW_BYTES = 0x53574F52, 24, 64

  local function rows_by_hand(path, region, offset, bytes)
    local names, why = ns.list(path)

    if not names then return nil, why end

    table.sort(names)

    local base = path:sub(-1) == "/" and path or path .. "/"
    local rows, texts, low, count, more, next_at = {}, {}, bytes, 0, 0, 0

    for i = offset + 1, #names do
      local name = names[i]
      local a = ns.getattr(base .. name) or {}
      local kind = type(a.kind) == "string" and a.kind or nil
      local tname = type(a.type) == "string" and a.type
                    or (kind ~= "directory" and kind ~= "file" and kind) or nil
      local need = #name + (tname and #tname or 0)

      if ROWS_HEAD_BYTES + (count + 1) * ROWS_ROW_BYTES + need > low then
        more, next_at = 1, i - 1
        break
      end

      low = low - #name
      texts[#texts + 1] = { low, name }

      local name_at, type_at, type_len = low, low, 0

      if tname then
        low = low - #tname
        texts[#texts + 1] = { low, tname }
        type_at, type_len = low, #tname
      end

      local modified = math.tointeger(a.modified)
      count = count + 1
      rows[count] = string.pack(ROWS_ROW, count, math.tointeger(a.size) or 0,
                                modified or 0, math.tointeger(a.created) or 0,
                                kind == "directory" and 2 or 1, modified and 1 or 0,
                                name_at, type_at, #name, type_len, 0, 0, 0)
    end

    local put, oops = sys.region_write(region, 0,
      string.pack(ROWS_HEAD, ROWS_MAGIC, count, more, 0, next_at) .. table.concat(rows))

    if not put then return nil, oops end

    for _, t in ipairs(texts) do
      put, oops = sys.region_write(region, t[1], t[2])
      if not put then return nil, oops end
    end

    return count, more == 1, next_at
  end

  function ns.rows(path, region, offset, bytes)
    offset = offset or 0

    if select(4, resolve(path)) == "disk" then
      local r, e = request("rows", path, { offset = offset }, region)

      if not r then return nil, e end

      return r.count, r.more, r.next
    end

    return rows_by_hand(path, region, offset, bytes)
  end

  --
  -- `write(fd, buf, n)`, the mirror of `read_into`.
  --
  function ns.write_from(path, region, bytes)
    local r, e = request("write", path, { from = true, bytes = bytes },
                         region)

    if not r then return nil, e end

    -- An answer with no count is not a write this can vouch for: said, not
    -- passed on as a `nil` with no reason beside it.
    if r.bytes == nil then
      return nil, "the server answered without saying what it wrote"
    end

    return r.bytes
  end

  --
  -- **A region into a file at an offset**: `write_from`'s mirror of
  -- `read_into`'s offset. A disk's files only; anything else says it cannot.
  --
  function ns.write_from_at(path, region, offset, bytes, create)
    local r, e = request("write_at", path, { offset = offset, bytes = bytes,
                                             create = create and true or nil }, region)

    if not r then return nil, e end

    if r.bytes == nil then
      return nil, "the server answered without saying what it wrote"
    end

    return r.bytes
  end

  --
  -- **A file's size set** (`docs/linux.md` L1b): grown with zeroes or cut
  -- to `bytes`, and made first when `create` - a sandbox's disk, made a
  -- piece at a time. A disk's files only: anything else says it cannot.
  --
  function ns.size(path, bytes, create)
    local r, e = request("size", path, { size = bytes, create = create and true or nil })

    if not r then return nil, e end

    return true
  end

  function ns.chunks(path)
    local offset = 0
    local done = false

    return function()
      if done then return nil end

      local r, e = request("read", path, { offset = offset })

      if not r then
        done = true
        return nil, e
      end

      local piece = r.value or ""

      offset = offset + #piece

      -- A server that has never heard of `more` answers everything at
      -- once, and this stops after that one piece rather than asking
      -- again for ever.
      if not r.more then done = true end

      if #piece == 0 then return nil end

      return piece
    end
  end

  --
  -- `colour` is for a console and is ignored by everything else. It is put
  -- in the request only when there is one, so a file server never receives
  -- a field it has no opinion about - the same reason `getattr` does not
  -- carry one either.
  --
  function ns.write(path, value, colour)
    local extra = { value = value }

    if colour ~= nil then extra.colour = colour_of(colour) end

    local r, e = request("write", path, extra)
    return r ~= nil, e
  end

  --
  -- **A name in a registry is the registry's to describe** (`roadmap.md`
  -- 6zb). `/Running/wm` is the window manager's own endpoint, which is what
  -- lets `fs.send("/Running/wm", ...)` reach it - so asking what the name
  -- *is* went to the program too, and a program is not a server: it answers
  -- when its loop comes round, or never if it is the asker. Tracker opening
  -- `/Running` asked every name there, its own among them, and hung. The
  -- name is in the registry's list or it is not, and that is the whole
  -- answer; it is a folder, because what is under it - a window's
  -- properties, a server's operations - is the program's. `nil` for a path
  -- that is not directly under a registry.
  --
  local function registered(path)
    local key = fold(path)

    for _, a in ipairs(autos) do
      local pre = fold(a.prefix)

      if key:sub(1, #pre + 1) == pre .. "/" then
        local name = key:sub(#pre + 2)

        if name ~= "" and not name:find("/", 1, true) then
          local r = app_request(a.cap, "list")

          for _, n in ipairs(r and r.entries or {}) do
            if fold(n) == name then return { kind = "directory" } end
          end

          return false
        end
      end
    end

    return nil
  end

  -- The protocols that hold names a listing can show. A mount speaking any
  -- other is a service: programs ask it, and it holds no files.
  local LISTED = { kits = true, ram = true, disk = true, dev = true,
                   drives = true, bin = true, app = true, net = true }

  function ns.getattr(path)
    local listed = registered(path)

    if listed then return listed end
    if listed == false then return nil, "no such path: " .. path end

    -- A mount point is a directory, and only this table knows it.
    --
    -- `/bin` is a name in this process's mount table; the server behind it
    -- knows what it holds and nothing about where it was attached, so
    -- asking it about the empty path gets whatever that server thinks an
    -- empty path is - which is why `ls /` marked `data` a directory and not
    -- `bin`, `dev`, `lib` or `home`. Same reasoning as `ns.list` combining
    -- what the server said with what is mounted below: the shape of the
    -- tree is the namespace's answer to give.
    local m = mount_at[fold(path)]

    if m then
      if m.proto and not LISTED[m.proto] and #mounted_under(path) == 0 then
        return { kind = "service" }
      end

      local r, e = request("getattr", path)
      local attrs = r and r.attrs or {}

      -- One of `ns.mount_narrowed`'s: it may be a file, or not made yet.
      if m.proto == "disk" and m.root == m.prefix and path:find("/", 2, true) then
        return r and r.attrs, e
      end

      attrs.kind = "directory"
      return attrs
    end

    local r, e = request("getattr", path)

    -- A place made only of mounts - `/Kosmos`, whose parts are each mounted
    -- - is a folder, which only this table knows; no server holds it, so
    -- asking one answered nothing and a listing drew it as a file.
    if not r and #mounted_under(path) > 0 then return { kind = "directory" } end

    return r and r.attrs, e
  end

  -- Was the interrupt key pressed? Only the console answers this, and only
  -- because it is the one process allowed to read the keyboard.
  --
  --
  -- Everything under `path` whose attributes match, now.
  --
  --
  -- Answers come back in the server's own names and go out in this
  -- process's. A server has no idea where it is mounted - it cannot, that
  -- is the point of a namespace - so putting the prefix back on is the
  -- namespace's job, here, and not something every caller repeats.
  --
  --
  -- **A mount may name a subtree, and then the prefix is not the whole of
  -- it.** `match` maps `/Home/doc.pdf` onto `/Home/doc.pdf` in the server -
  -- prefix `/Home`, root `/Home` - because the disk is mounted by its
  -- `/Home` folder rather than whole. Coming back, the root has to come off
  -- before the prefix goes on, or the answer is `/Home/home/doc.pdf`.
  --
  -- Which is exactly what `find /Home kind=book` returned, for as long as
  -- the disk has been able to answer a query. It went unnoticed because
  -- every test of queries used `/Temporary`, and `/Temporary` is mounted with no root
  -- - so the two paths through this function had never both been walked.
  --
  local function to_local(p, prefix, root)
    if root and fold(p:sub(1, #root)) == fold(root) then
      p = p:sub(#root + 1)

      if p == "" then p = "/" end
    end

    return (p == "/") and prefix or (prefix .. p)
  end

  local function to_server(p, prefix, root)
    if fold(p:sub(1, #prefix)) == fold(prefix) then
      p = p:sub(#prefix + 1)

      if p == "" then p = "/" end
    end

    if root then
      p = (p == "/") and root or (root .. p)
    end

    return p
  end

  local function localise(paths, prefix, root)
    local out = {}

    for i, p in ipairs(paths or {}) do
      out[i] = to_local(p, prefix, root)
    end

    return out
  end

  function ns.query(path, where)
    local _, _, prefix, _, root = resolve(path)
    local r, e = request("query", path, { where = where })
    if not r then return nil, e end
    return localise(r.paths, prefix, root)
  end

  --
  -- The same question, answered when the answer changes.
  --
  -- This blocks. That is the feature: the process asking is not running, not
  -- polling and not on a timer, and it wakes when something it cares about
  -- happened. Pass the answer you already have as `known`.
  --
  --
  -- **A folder that tells** (`docs/pulses.md` P4): from now on every change
  -- of a name in `path` pulses `pass` - a capability, handed to the folder's
  -- own server - with `code`. The window manager's endpoint, for a window
  -- (`window:watch_folder`); any endpoint for a program. Taken back with
  -- the same code. True, or nil and why; a place whose server cannot tell
  -- says so, and its folder is looked at as before.
  --
  local FOLDER_WATCH, FOLDER_UNWATCH = 14, 15

  local function folder_watch_call(path, op, code, pass)
    local capability, rest, _, proto = resolve(path)

    if not capability then return nil, "no such path: " .. tostring(path) end

    if proto == "disk" then
      local r, e = disk_call(capability, op, rest, code, 0, 0, "", pass)

      if not r then return nil, e end
      return true
    end

    if proto == "ram" then
      local r, e = ram_call(capability, path, ram_pack(op, rest, code), pass)

      if not r then return nil, e end
      return true
    end

    return nil, tostring(path) .. " cannot tell when it changes"
  end

  function ns.watch_folder(path, code, pass)
    return folder_watch_call(path, FOLDER_WATCH, math.floor(tonumber(code) or 0), pass)
  end

  function ns.unwatch_folder(path, code)
    return folder_watch_call(path, FOLDER_UNWATCH, math.floor(tonumber(code) or 0))
  end

  function ns.watch(path, where, known)
    local capability, _, prefix, _, root = resolve(path)

    if not capability then
      return nil, "no such path: " .. path
    end

    -- `known` goes back in the server's names, or it never matches what the
    -- server computed and every watch returns at once.
    local server_known = {}

    for i, p in ipairs(known or {}) do
      server_known[i] = to_server(p, prefix, root)
    end

    local r, e = request("watch", path, { where = where, known = server_known })
    if not r then return nil, e end
    return localise(r.paths, prefix, root)
  end

  --
  -- Attributes: what a node is, as opposed to what is in it.
  --
  function ns.setattr(path, attrs)
    local r, e = request("setattr", path, { attrs = attrs })
    if not r then return nil, e end
    return true
  end

  --
  -- A message to whatever is mounted at `path`, and its answer.
  --
  -- Every operation above is this with a fixed verb. This is the one for a
  -- server whose vocabulary the namespace has never heard of - the window
  -- manager, say, which speaks of windows and damage and not of files.
  --
  -- It is not a hole in anything. A namespace maps names onto endpoints,
  -- and sending to an endpoint is what an endpoint is for; the authority is
  -- still exactly the mount table, and a path that is not in it is still a
  -- path that does not exist.
  --
  -- `pass` is a capability of this process's to hand over with the message,
  -- which is what registering with a directory is: giving it a way to reach
  -- you. It goes as a third argument rather than inside the table, because
  -- an index means something different on each side and only the kernel can
  -- translate it.
  function ns.send(path, message, pass, again)
    local capability, rest, prefix, proto, _, also, readonly = resolve(path)

    if not capability then
      return nil, "no such path: " .. path
    end

    if readonly and CHANGES[tostring(message.type or "")] then
      return nil, part_of_kosmos(path, readonly)
    end

    --
    -- `mkdir`, `delete` and `rename` under `/Network`: a share's, asked of
    -- its server in `diskproto.h` - which, while the client reads only,
    -- refuses each with a sentence that says so (`docs/sharing.md`).
    --
    if proto == "net" and also then
      local op = tostring(message.type or "")

      if op == "mkdir" or op == "delete" or op == "rename" then
        local to = tostring(message.to or "")

        if op == "rename" and to:find("/", 1, true) then
          local _, elsewhere = match(to)

          to = elsewhere or to
        end

        return disk_request(also, op, rest, (op == "rename") and { to = to } or nil)
      end
    end

    --
    -- A server with a declared protocol does not take arbitrary tables.
    --
    -- `send` is the generic escape hatch - whatever is in the table reaches
    -- the server - and that is exactly what a struct server must not be
    -- handed. Where the protocol has an operation for what was asked, this
    -- routes to it; where it does not, it refuses with a sentence.
    --
    -- The alternative is what happened before the check existed: a `send`
    -- to a path under `/Devices` that named nothing was answered by the C
    -- devices server, its struct reply was unpacked as a Lua value, and the
    -- caller crashed indexing a number. "No such device" is the behaviour
    -- worth keeping.
    --
    if proto == "app" then
      return app_request(capability, tostring(message.type or ""),
                         tostring(message.name or ""), pass)
    end

    --
    -- `mkdir`, `delete` and `rename` on /Temporary.
    --
    -- The refusal below is right for everything else this protocol speaks -
    -- a struct server must not be handed an arbitrary table - and wrong for
    -- these three, which are the filesystem verbs every mount is supposed to
    -- have. Routed rather than passed through: what crosses is still a
    -- declared shape, and the table never reaches the server.
    --
    -- **A rename's destination is resolved here**, because `rest` is a path
    -- in the *server's* space and only this process knows what it mounted
    -- where. Both ends have to land on the same capability: a rename that
    -- crossed mounts would be a copy and a delete, which is a different
    -- operation with a different failure.
    --
    if proto == "ram" then
      local op = tostring(message.type or "")

      if op == "rename" then
        local other, elsewhere = match(tostring(message.to or ""))

        if other ~= capability then
          return nil, "a rename cannot cross a mount"
        end

        return ram_request(capability, op, rest, { to = elsewhere }, nil, path)
      end

      if op == "mkdir" or op == "delete" then
        return ram_request(capability, op, rest, nil, nil, path)
      end
    end

    -- The same three on the disk, and for the same reason.
    if proto == "disk" then
      local op = tostring(message.type or "")

      if op == "rename" then
        local to = tostring(message.to or "")

        -- A bare name renames within the folder; a path has to land on
        -- this same disk, in the server's own spelling of it.
        if to:find("/", 1, true) then
          local other, elsewhere = match(to)

          if other ~= capability then
            return nil, "a rename cannot cross a mount"
          end

          to = elsewhere
        end

        return disk_request(capability, op, rest, { to = to })
      end

      if op == "mkdir" or op == "delete" then
        return disk_request(capability, op, rest)
      end
    end

    -- And on a drive, with `eject` for the stick itself.
    if proto == "drives" then
      local op = tostring(message.type or "")
      local to = tostring(message.to or "")

      if op == "rename" and to:find("/", 1, true) then
        local other, elsewhere = match(to)

        if other ~= capability then return nil, "a rename cannot cross a mount" end

        to = elsewhere
      end

      if op == "rename" or op == "mkdir" or op == "delete" or op == "eject" then
        return drives_request(capability, op, rest, { to = to })
      end
    end

    if proto then
      return nil, ("/" .. tostring(proto) .. " speaks a fixed protocol; "
                   .. "there is no `send` to it")
    end

    local req = { path = rest }
    for k, v in pairs(message) do req[k] = v end

    local mine = answered_here(prefix, req)

    if mine then
      if not mine.ok then return nil, mine.error end
      return mine
    end

    local reply, err = sys.call(capability, req, pass)

    -- The name's process gone and another in its place: once more, looked
    -- up again (`forget_if_gone`).
    if not reply and not again and forget_if_gone(path, err) then
      return ns.send(path, message, pass, true)
    end

    if not reply then return nil, err end
    if not reply.ok then return nil, reply.error end

    -- A capability that came back with the answer, at its index in this
    -- process's table: the window manager handing a window a door
    -- (`watch_code`). It was dropped before, unread.
    if type(reply) == "table" and math.type(err) == "integer" and err >= 0 then
      reply.passed = err
    end

    return reply
  end

  --
  -- A call whose payload is bytes rather than a table.
  --
  -- The namespace still resolves the path - that is what a namespace is for
  -- and it is unchanged - but what travels afterwards is opaque to this
  -- server. A C server reads a struct; only the client library and that
  -- server know its shape, and they share a header that says so.
  --
  --
  -- **And the protocol the caller expects, when it names one.** A path is
  -- served by the longest mount that holds it, so a program that was not
  -- given `/Devices/midi` still resolves the path - to `/Devices`, the
  -- devices server - which read a MIDI request and answered it: `midi.lua`
  -- took the reply for seven MIDI devices (`roadmap.md` 6zg). A struct means
  -- something only to the server whose header it is, so a caller that says
  -- which it speaks is told the path is not there when it resolves to any
  -- other - which, for this process, is the truth.
  --
  --
  -- **The capability a path resolves to**, for C in this process that
  -- speaks to it itself - the Window Kit, whose frame path is `wmproto.h`'s
  -- structs sent straight from C, with nothing allocated in Lua a frame. An
  -- index into this process's own table, which it already holds: nothing a
  -- program could not reach by sending to the path.
  --
  function ns.capability(path)
    local capability = resolve(path)

    if not capability then return nil, "no such path: " .. tostring(path) end

    return capability
  end

  --
  -- **A sandbox's monitor, started** (`docs/sandboxes.md` S1): `vmm` handed
  -- `/Running`, where it registers itself as `sandbox-<name>`, the guest's
  -- RAM and its setup page - two regions the program made and filled
  -- itself (`vmmproto.h`). `/Running` goes from here, through the
  -- namespace, so the program never holds it raw. The monitor keeps its
  -- guest's console, and outlives whoever started it. Its id, or nil and why.
  --
  --
  -- **And `/Home`, when it has folders** (`docs/sandboxes.md` S3): the
  -- monitor serves them from it, refusing anything outside each and every
  -- change to one given read only - as `smbd` serves shares. Handed only to
  -- a monitor with folders to serve.
  --
  -- `folders` and `disk` are paths as `ns.narrow` takes them, or nil: the
  -- monitor reaches those and nothing else of a disk.
  function ns.vm_start(ram, setup, folders, network, disk, screen)
    local running = resolve("/Running")
    local caps, made = { running, ram, setup }, {}

    local function give(paths)
      local path = paths[1]:sub(2)
      local cap, why

      if ns.on_disk(path) then
        cap, why = ns.narrow(paths)
        made[#made + 1] = cap
      else
        cap, why = resolve(path), "no drive for " .. path
      end

      caps[#caps + 1] = cap
      return cap, why
    end

    local function done(id, why)
      for _, cap in ipairs(made) do
        if id then ns.narrow_for(cap, id) end
        sys.release(cap)
      end

      return id, why
    end

    if not running then return nil, "there is no /Running, so nothing could find its monitor" end

    if folders then
      local home, why = give(folders)

      if not home then return done(nil, "its folders: " .. tostring(why)) end
    end

    -- And `/Network`, when it is to have one (S4): its gateway's
    -- connections are Kosmos's.
    if network then
      local net = resolve("/Network")

      if not net then return done(nil, "no /Network for it to reach") end

      caps[#caps + 1] = net
    end

    -- And its disk, when it has one (`docs/linux.md` L1), in `/Sandboxes`
    -- or wherever its path is.
    if disk then
      local drive, why = give({ disk })

      if not drive then return done(nil, "its disk: " .. tostring(why)) end
    end

    -- And its screen's region, last (`docs/linux.md` L2): one the program
    -- made, as its RAM and setup are.
    if screen then caps[#caps + 1] = screen end

    local id, why = sys.spawn(ROLE_VMM, caps)

    if not id then return done(nil, "could not start its monitor: " .. tostring(why)) end

    return done(id)
  end

  function ns.raw(path, bytes, pass, proto)
    local capability = resolve(path)

    if proto and capability then
      local _, _, _, speaks = match(path)

      if speaks ~= proto then capability = nil end
    end

    if not capability then
      return nil, "no such path: " .. path
    end

    local reply, err = sys.call_raw(capability, bytes, pass)

    -- A name a registry gave, whose process has ended since: forgotten,
    -- and asked once more, as `request` does (`forget_if_gone`) - a
    -- sandbox stopped and started again is a new monitor under the old name.
    if not reply and forget_if_gone(path, err) then
      capability = resolve(path)

      if not capability then return nil, "no such path: " .. path end

      return sys.call_raw(capability, bytes, pass)
    end

    return reply, err
  end

  --
  -- Every key typed since the last call. Only the console can answer this,
  -- and only a program that has taken over the screen should be asking.
  --
  function ns.keys(path)
    local r, e = request("keys", path)
    if not r then return nil, e end
    return r.value or {}
  end

  --
  -- Where the pointer is, if the machine has one.
  --
  --
  -- Keys and the pointer in one exchange, sleeping if there is nothing.
  --
  --
  -- The one call on the frame path, and the only one that gets its own door.
  --
  -- The window manager makes this every pass, sixty times a second, whether
  -- or not anything happened - and going the ordinary way meant a 1036-byte
  -- Lua string for the request, a 1400-byte one for the reply, and five
  -- tables, all dropped immediately. `frames` measured it at 3.63 KB a pass,
  -- eighty-six per cent of everything the desktop allocated, against 0.02 KB
  -- for composing.
  --
  -- `con.wait` does the whole exchange in C and fills a table this keeps, so
  -- the steady state allocates nothing at all. The table is reused, which is
  -- the price: what reads it must be done before the next call. The window
  -- manager is - it uses the answer inside the pass that asked for it.
  --
  -- Nothing else needs this. It is here because a *measurement* said so, and
  -- if a second call ever shows up on a frame path the answer is another
  -- door rather than a general mechanism nobody needed yet.
  --
  local wait_out = {}

  function ns.wait_input(path, ticks)
    local con = console_kit()
    local capability, _, _, proto = resolve(path)

    if con and capability and proto == "console" then
      local got, why = con.wait(capability, tonumber(ticks) or 0, wait_out)

      if got then return got end

      return nil, why and con.message(why) or "the console did not answer"
    end

    -- Whatever is mounted there does not speak the console protocol - a
    -- terminal window, say. The ordinary path still works and still costs
    -- what it costs, which nothing on a frame path pays.
    local r, e = request("wait", path, { ticks = ticks })

    if not r then return nil, e end

    return r.value
  end

  --
  -- **And whose callers should end that wait**: `endpoint`, a capability in
  -- this process's table, which the console keeps a copy of. For the window
  -- manager, which sleeps in `wait_input` and serves its applications after -
  -- so without this an application's request waited for the sleep to end.
  -- Only the console speaks it; anything else mounted at `path` is told so.
  --
  function ns.watch_input(path, endpoint)
    local con = console_kit()
    local capability, _, _, proto = resolve(path)

    if not (con and capability and proto == "console") then
      return nil, "only the console can watch an endpoint"
    end

    return con.watch(capability, endpoint)
  end

  --
  -- **The keyboard's layout** (`docs/keys.md` K3): `text`, a `.keys` file,
  -- read by the Keymap Kit here, in the caller, and handed to the console
  -- in a region. The layout's name back, or nil and why - a line of the
  -- file, or a console that would not take it. Only the console types, so
  -- anything else mounted at `path` is told so.
  --
  function ns.keyboard_layout(path, text)
    local con = console_kit()
    local capability, _, _, proto = resolve(path)

    if not (con and capability and proto == "console") then
      return nil, "only the console has a keyboard layout"
    end

    return con.layout(capability, text)
  end

  -- How a held key repeats, in milliseconds (`docs/keys.md` K4). True, or
  -- nil and why.
  function ns.keyboard_repeat(path, delay_ms, interval_ms)
    local con = console_kit()
    local capability, _, _, proto = resolve(path)

    if not (con and capability and proto == "console") then
      return nil, "only the console repeats keys"
    end

    return con.set_repeat(capability, delay_ms, interval_ms)
  end

  -- What each key of a `.keys` file types, for a picture of the keyboard
  -- (`con.layout_keys`), or nil and why.
  function ns.keyboard_keys(text)
    local con = console_kit()

    if not con then return nil, "no console kit" end
    return con.layout_keys(text)
  end

  function ns.pointer(path)
    local r, e = request("pointer", path)
    if not r then return nil, e end
    return r.value
  end

  function ns.interrupted(path)
    local r, e = request("poll", path)
    if not r then return nil, e end
    return r.value and true or false
  end

  --
  -- **The keys as typed** (`CON_OP_RAW`, `docs/shell.md` S4): waits until
  -- at least one is there, and hands back every byte waiting, as a string -
  -- unechoed, Tab, Control and escape sequences and all - for a line editor
  -- of the caller's own (`/Kosmos/Libraries/shell/lineedit.lua`). A
  -- terminal window answers it with the keys typed into the window.
  --
  --
  -- `ticks`, when given, is the longest it waits, in scheduler ticks: then
  -- it may hand back nothing. Its second value is true when it came back
  -- because a terminal's window changed size, with the new rows and columns
  -- after it (`CON_OP_SIZE`, `docs/ssh.md` S7).
  --
  function ns.raw_keys(path, ticks)
    local r, e = request("raw", path, ticks and { ticks = ticks } or nil)
    if not r then return nil, e end

    local bytes = {}

    for i, b in ipairs(r.value or {}) do bytes[i] = string.char(b) end

    return table.concat(bytes), r.resized == true, r.rows, r.cols
  end

  --
  -- **A terminal's rows and columns** (`CON_OP_SIZE`), or nil and why - the
  -- machine's own console is lines, and says so. `ns.console_grid(path,
  -- true)` asks the Terminal to draw xterm's escape sequences as a grid
  -- until `false`, or until the program ends, and answers the same.
  --
  function ns.console_size(path)
    local r, e = request("size", path)
    if not r then return nil, e end
    return r.rows, r.cols
  end

  function ns.console_grid(path, on)
    local r, e = request("grid", path, { ticks = on and 1 or 0 })
    if not r then return nil, e end
    return r.rows, r.cols
  end


  return ns
end

--------------------------------------------------------------------------
-- The console server.
--
-- It owns the serial port, and it is the only process that does: writing
-- to it and reading the keyboard are refused to everything else. That is
-- what makes this a server rather than a convention - a client cannot
-- decide to print directly, because the machine will not let it.
--
-- It serves three operations at one path. `write` puts a string; `read`
-- waits for a line, echoing as it goes, which is where the line editing
-- lives. A client that wants a line asks for one and blocks until there is
-- one, and that blocking is free: synchronous IPC already parks the caller.
--
-- `poll` is the odd one, and it is here because this is the only process
-- that may read the keyboard. A program that runs for a while - a status
-- bar, a benchmark - has no other way to find out that Control-C was
-- pressed, because the keyboard is not its to read. So it asks.
--
-- Anything `poll` takes off the keyboard that is not the interrupt is kept,
-- not dropped: typing while a program runs and losing the characters when
-- it ends would be worse than not polling at all.
--------------------------------------------------------------------------

--
-- No handlers here: the console is `user/servers/console.c`, and `main.c`
-- dispatches role 4 to it before the interpreter is opened.
--
-- It is the fifth server to move and the first whose protocol something
-- other than a server implements. A terminal window mounts itself as its
-- child's `/Devices/console`, so `terminal.lua` answers `conproto.h` too -
-- through `use("/Kosmos/Kits/console")`, which is the same header compiled once
-- rather than a format string copied into an application.
--
-- What the move bought, beyond a server with no collector on the path every
-- `print` in the system takes: `read` no longer blocks inside a handler
-- pumping its own mailbox. It records who asked and answers from the loop,
-- so nothing re-enters and a half-typed line costs a receive with a
-- deadline instead of a `sys.yield` spin.
--

--------------------------------------------------------------------------
-- The shell.
--
-- A process like any other. It holds two capabilities and can name nothing
-- else: the console, and a filesystem. It cannot print except by asking the
-- console server, and it cannot read a file except by asking the ramfs.
--
-- design.md 9.1's Lisp Machine property in its first form: the system is
-- modified from the same language it is written in, from a prompt, while it
-- is running.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- The devices server: /Devices.
--
-- Every device the machine was found to have, reachable the way everything
-- else is - by name, through a namespace, over the same list/read protocol
-- the filesystem uses. `fs.list("/Devices")` is not a special command; it is the
-- same request the ramfs answers, sent somewhere else.
--
-- It is the only thing that calls `sys.info()`, exactly as the console
-- server is the only thing that calls `sys.write`. The difference is that
-- nothing is lost if another process calls it: an inventory is not
-- authority.
--
-- Read fresh on every request rather than cached at startup, because half of
-- it is live: threads and processes and free pages change, and a /Devices that
-- answered with the numbers from boot would be worse than useless.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- /bin: the programs this image carries.
--
-- Read-only, and that is not a limitation being apologised for. The
-- programs are compiled into the image, so a write that appeared to work
-- would vanish at the next boot - which is worse than being told no.
--
-- **It said "because there is no disk until M8", and that stopped being
-- the reason.** There has been a disk for a long time and `/bin` is still
-- in the image, because carrying the whole system in one file turns out to
-- be the better arrangement rather than the temporary one: the loader
-- reads a single file and jumps, there is no root filesystem to mount, and
-- starting a program never touches storage at all. `design.md` 8.3a is
-- where `/Home` picks up the other half of that - the one place that is
-- writable, on a disk when there is one and in memory when there is not.
--
-- It is an ordinary server answering the ordinary protocol. `ls /bin` and
-- `cat /Kosmos/Programs/htop.lua` are the same requests the filesystem answers, sent
-- somewhere else, and nothing in the shell knows /bin is special.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- /Running: the registry of what is running and what it exposes.
--
-- `beos.md` 17.2 and roadmap M7's scripting architecture. Every application
-- publishes its own properties as nodes in its own namespace, and this is
-- the directory that says which name belongs to which endpoint. So from the
-- shell:
--
--   apps                              what is running
--   cat /Running/gallery/title        read a property
--   write /Running/gallery/title hi   change one
--
-- and the application in question contains no scripting code at all. It
-- called `ui.window`, and `ui.window` publishes the window's properties the
-- way it publishes anything else. That is the whole point: in BeOS an
-- application was scriptable because its author used the framework, not
-- because they wrote support for it.
--
-- **This registry hands out capabilities; it does not forward.** `lookup`
-- returns the application's endpoint and the caller mounts it, so talking to
-- a slow application is between the caller and that application. A registry
-- that forwarded would be one process that any application could stop, and
-- it would be holding every other application's door.
--------------------------------------------------------------------------

local RUNNER_ROLE = ROLE_RUNNER

--
-- **Whether a launcher hands the keyring's `manage` door to `path`**
-- (`docs/keyring.md`, *How Passwords is handed `manage`*): only to a file
-- the image serves - `/Kosmos/Apps` and `/Kosmos/Programs`, which nothing at
-- run time writes - that says `kosmos: needs keyring`. The same word in a
-- file in `/Home` is a request nobody grants. A path with `.` or `..` in it,
-- or an empty component, is not taken at its word.
--
--
-- **Whether the window server's manager door goes to `path`**
-- (`docs/astra-display.md` D3b-2): only to the system's window manager, the
-- file the image serves at `/Kosmos/Programs/wm.lua` - a program that holds
-- this door decides what the screen shows, so no other is given it, whatever
-- it declares.
--
local function windowserver_grant(path)
  return path == "/Kosmos/Programs/wm.lua"
end

-- The pads' page goes to the desktop alone (`padring.h`), and its
-- writable twin to `padtest` alone, and only when the boot line put the
-- machine in the pads' test mode.
local function padtest_grant(path)
  return path == "/Kosmos/Programs/padtest.lua" and sys.boot("opt/kosmos/pad") == "test"
end

-- Whether the boot line asks for the doors' suite (`tools/run_protocols.py`),
-- whose programs are in `/Home`: they are given every door they declare, and
-- see the ones that have no path under `/Doors`. With the word `all`, which
-- suites that read a disk's blocks use, a program on the disk has every door
-- of `spawn_grants`' `doors` unasked.
function IMAGES.doors_tested() return sys.boot("opt/kosmos/doortest") == "1" end

IMAGES.TESTED_DOORS = { "keyring", "mailkeys", "irckeys", "wifikeys", "modelkeys", "sharing",
                        "tunnel", "lock", "logintest", "sshkeys", "sshclient" }

-- The keyring's `lock` and `login` doors (`docs/login.md`, L2), to
-- `locktest` alone, and only when the boot line asks for the suite's mode:
-- on a machine in use nobody at the prompt is handed either. The lock
-- screen has its own grant, `lock` to `wm.lua` (`windowserver_grant`, L3),
-- and `login` its own below (L5).
local function locktest_grant(path)
  return path == "/Kosmos/Programs/locktest.lua" and sys.boot("opt/kosmos/locktest") == "1"
end

-- The keyring's `login` door (`docs/login.md` L5): to `telnetd`, which asks
-- a connection for the machine's password and has the keyring CHECK it, and
-- to the window manager only to pass on, since the Servers window starts
-- `telnetd` through it. `vncd` joins with L6, and `sshd`, which checks a
-- password the same way (`docs/ssh.md` S4). A yes on this door unseals
-- nothing; the window manager already holds `lock`, which does.
local function login_grant(path)
  return path == "/Kosmos/Programs/telnetd.lua" or path == "/Kosmos/Programs/wm.lua"
      or path == "/Kosmos/Programs/sshd.lua"
end

-- The keyring's `ssh` door (`docs/ssh.md` S3): to `sshd`, which has the
-- host key sign and asks whether a key is let in; to `ssh-keys`, which
-- changes that list; and to the window manager, whose Lock page shows the
-- fingerprint and the keys, and whose Servers window starts `sshd`.
local function ssh_grant(path)
  return path == "/Kosmos/Programs/sshd.lua" or path == "/Kosmos/Programs/ssh-keys.lua"
      or path == "/Kosmos/Programs/wm.lua"
end

local function keyring_grant(path)
  if type(path) ~= "string" or path:find("//", 1, true)
     or path:find("/%.%.?/") or path:find("/%.%.?$") then
    return false
  end

  return path:find("^/Kosmos/Apps/[^/]") ~= nil
      or path:find("^/Kosmos/Programs/[^/]") ~= nil
end

--
-- **What a program is handed when it starts**: the flags it may have and
-- the capabilities it declared, from what the starter holds. The shell's
-- `run_program` and every program's runner start programs, and they did
-- this in two blocks written apart that had drifted - the window
-- server's door went from one and not the other, and their capabilities
-- went on the end in different orders (`cleanup.md` finding 191). `held`
-- names what the starter has, `caps` is the list so far, and what comes
-- back is the flags and, by name, the index each capability landed at,
-- which the request says to the child.
--
-- A declaration is a request, never a grant: the kernel refuses a flag the
-- starter does not hold, so a program that asks for authority nobody gave
-- it simply does not get it.
--
  -- The screen to everything, which is wrong and is staying for now.
  --
  -- Two things follow from it and neither was meant. Every program has
  -- the framebuffer mapped into its address space and could draw over
  -- the desktop without going near the window manager - ambient
  -- authority, in a system whose first principle is that what you were
  -- not handed you cannot reach. And `process_grant_screen` promotes to
  -- SCHED_PRIO_DISPLAY, so every program runs in the compositor's band,
  -- which means nothing once everything is in it. The comment there says
  -- "whoever was handed the screen is the one drawing it", and that was
  -- true when only the desktop was handed it.
  --
  -- Granting it only to programs that declare `kosmos: needs screen` was
  -- tried, and it is the right change - but it uncovers something worse
  -- underneath, so it is not this change. With programs at NORMAL rather
  -- than DISPLAY, one that spins on `sys.yield()` instead of blocking is
  -- starved outright while the desktop runs: `say 3 hello` never reaches
  -- its own deadline, and the display harness caught it. A thread that
  -- *blocks* is woken and runs; a thread that only yields is not.
  --
  -- So the scheduler has to answer for that first. The declarations are
  -- already in the three programs that draw (`wm`, `monitor`, `edit`), so the change is one line here once yielding at NORMAL is
  -- fair. See `docs/state.md`.
--
-- **But not to a program at a prompt while the desktop composes**
-- (15 October 2026). `monitor`, run at a prompt reached by telnet on the
-- M700, drew its bar into the screen's last rows beneath the desktop, which
-- never paints over them - so it stayed after it ended, and VNC, which
-- shows the desktop's picture, never saw it. While the window server is
-- running the screen is its own: a console program - what the store calls
-- a `program`, `monitor` and `edit` among them, which would draw on it - is
-- not handed it, and says so. Anything else still is: an application asks
-- it for its size, and a file of somebody's own in `/Home` or `/Temporary`
-- says nothing of what it is (an installed application's among them), so
-- it is not refused for what it might be - the first version refused all
-- but applications in the store, and a window from `/Temporary` kept a
-- picture after it closed (`testing.md` 18.648).
--
-- **The doors a program gets by asking** (`docs/confine.md` C7): the word it
-- declares, and what the starter holds it as. `/Discovery`, `/Sandboxes`,
-- `/Models`, the GPU and the Wi-Fi's state are among them.
--
-- The ones in `SPAWN_GRANTED` go only to a file the image serves
-- (`keyring_grant`, `windowserver_grant`). `blocks` is one: it reads every
-- disk and stick underneath their folders.
local SPAWN_DECLARED = { camera = "camera", midi = "midi", bluetooth = "bluetooth",
                         tiles = "tiles", discovery = "mdns", sandboxes = "sandboxes",
                         models = "models", gpu = "gpu", wifi = "wifi" }
local SPAWN_GRANTED = {
  keyring = { "keyring", keyring_grant },
  blocks = { "blocks", keyring_grant },                    -- the sticks, /Devices/blocks
  usb = { "usb", keyring_grant },                          -- what is plugged in
  ["keyring-mail"] = { "mailkeys", keyring_grant },        -- Mail's (`docs/mail.md` M0)
  ["keyring-irc"] = { "irckeys", keyring_grant },          -- Chat's (`docs/irc.md` C2)
  ["keyring-wifi"] = { "wifikeys", keyring_grant },        -- Network's, the Deskbar's (`wifi.md` W9a)
  ["keyring-models"] = { "modelkeys", keyring_grant },     -- Xavier's (`xavierclient.md` L3)
  sharing = { "sharing", keyring_grant },                  -- smbd's (`docs/sharing.md` N12c)
  tunnel = { "tunnel", keyring_grant },                    -- `tun0`'s (`docs/vpn.md` V4)
  vpn = { "vpn", keyring_grant },                          -- /Network/VPN, wgd's (V4)
  firewall = { "firewall", keyring_grant },                -- /Network/Firewall (`docs/firewall.md`)
  update = { "update", keyring_grant },                    -- /Devices/update (`selfupdate.md`)
  permissions = { "permissions", keyring_grant },          -- what was allowed, to change (`security.md` D7)
  answers = { "answers", keyring_grant },                  -- /Answers, who may use what and files opened
  services = { "services", keyring_grant },                -- /Services, init's (`restart.md`)
  windowserver = { "windowserver", windowserver_grant },
  -- The keyring's `lock` door, the lock screen's (`docs/login.md` L3): to
  -- the window manager alone, which draws the lock and owns every key.
  lock = { "lock", windowserver_grant },
  -- And `login`, Telnet's (L5): held as `logintest`, the name it had when
  -- `locktest` was its only user.
  login = { "logintest", login_grant },
  -- And `ssh`, the host key and the keys let in (`docs/ssh.md` S3).
  ssh = { "sshkeys", ssh_grant },
  -- And `sshclient`, passwords of kind SSH and this computer's key
  -- (`docs/sshclient.md` T4): Remote Terminal's and `ssh`'s.
  sshclient = { "sshclient", keyring_grant },
  pad = { "pad", windowserver_grant },                     -- the desktop's (F7)
  ["pad-test"] = { "padtest", padtest_grant },             -- the suite's (F7)
}

-- Whether a system package on the disk was built for other protocols, which
-- its image would speak: `systemapps` brings this build's, for the next start.
function IMAGES.stale(ns, folder)
  local said = ns.read(folder .. "/package.txt")
  local built = type(said) == "string" and ("\n" .. said):match("\nprotocols%s+(%x+)")

  return built and built ~= sys.protostamp
end

IMAGES.SHARED = { "appearance", "clock", "keyboard", "language", "filetypes", "Themes", "Authorities" }

-- A program's `kosmos: folders` line, whether it opens a window, and whether
-- it is one of Kosmos's that says `all`. One on the disk says them in its own
-- header, which is read here.
--
-- A window without a line gets `none`. No line is what comes back for a
-- console program without one, and for a program of the image that says
-- `all`: those get what their starter has. `all` on the disk is `none`.
function IMAGES.declared(ns, path, attrs)
  local folders, windowed = attrs and attrs.folders, attrs and attrs.section ~= nil

  if attrs and attrs.kind ~= "program" then
    local source = ns.read(path)

    for line in (type(source) == "string" and source .. "\n" or ""):gmatch("(.-)\n") do
      if line ~= "" and not line:match("^%-%-") then break end

      folders = folders or line:match("^%-%- kosmos: folders (.+)$")
      windowed = windowed or line:match("^%-%- kosmos: application") ~= nil
    end
  end

  local all = folders == "all" and keyring_grant(path)

  if all then
    folders = nil
  elseif folders == "all" or windowed and not folders then
    folders = "none"
  end

  return folders, windowed, all
end

-- The paths a line `kosmos: folders Chat, Maps read` names, each `r` or `w`
-- and the path.
function IMAGES.asks_for(line)
  local paths = {}

  for folder in (line or ""):gmatch("[^,]+") do
    folder = folder:match("^%s*(.-)%s*$")

    local read = folder:match("^(.-)%s+read$")

    if folder ~= "none" and folder ~= "neighbours" and folder ~= "" then
      paths[#paths + 1] = (read and "r" or "w") .. "/Home/" .. (read or folder)
    end
  end

  return paths
end

-- Whether a program a person put on the disk has the name of one of Kosmos's
-- or of an installed one, whose settings and library would be its own.
function IMAGES.borrowed(ns, path, name)
  if not path:match("^/Home/.") then return false end

  for _, taken in ipairs{ "/Kosmos/Apps/" .. name .. ".lua", "/Kosmos/Programs/" .. name .. ".lua",
                          ("/Home/Apps/%s/%s.lua"):format(name, name),
                          ("/Home/System/Apps/%s/%s.lua"):format(name, name) } do
    if taken:lower() ~= path:lower() and ns.getattr(taken) then
      local said = ns.permit("check", path)

      return not (said and said.packaged and said.state == "same")
    end
  end

  return false
end

--
-- **What a program on the disk may have of what it asks for** (`permitd`,
-- `docs/security.md` D7): a set of its words and paths, or nil for a program
-- of the image, which is asked nothing. The desktop asks the person once
-- about each: `ask` does inside the window manager, a message from anywhere
-- else. With no desktop, whoever typed the program's name has said yes.
--
IMAGES.ANSWER_S = 120                   -- how long a person has, off the desktop

-- Where no program on the disk may write, whatever it asks for, but for its
-- own folder in /Home/Apps: the programs and what the others keep.
IMAGES.NEVER = { apps = true, system = true, packages = true, preferences = true, library = true }

function IMAGES.refused(path, want)
  local top = want:match("^w/Home/([^/]+)")
  local own = path:match("^/Home/Apps/[^/]+/")

  return top ~= nil and IMAGES.NEVER[top:lower()] ~= nil and not path:match("^/Kosmos/")
         and not (own and (want:sub(2) .. "/"):lower():sub(1, #own) == own:lower())
end

function IMAGES.wants(ns, path, attrs)
  local wants = {}
  local line, windowed, all = IMAGES.declared(ns, path, attrs)

  for _, want in ipairs(IMAGES.asks_for(line)) do
    if not IMAGES.refused(path, want) then wants[#wants + 1] = want end
  end

  if all and windowed then wants[1] = "w/Home" end

  if attrs and attrs.needs then
    for _, word in ipairs(attrs.needs) do
      if SPAWN_DECLARED[word] then wants[#wants + 1] = word end
    end

    return wants
  end

  local source = ns.read(path)

  for line in (type(source) == "string" and source .. "\n" or ""):gmatch("(.-)\n") do
    if line ~= "" and not line:match("^%-%-") then break end

    for word in (line:match("^%-%-%s*kosmos:%s*needs%s+(.+)$") or ""):gmatch("%S+") do
      if SPAWN_DECLARED[word] then wants[#wants + 1] = word end
    end
  end

  return wants
end

function IMAGES.asked_on_screen(ns, path)
  local hz = (sys.info() or {}).counter_hz or 0
  local from = sys.ticks()

  while hz > 0 and sys.ticks() - from < IMAGES.ANSWER_S * hz do
    local r = ns.send("/Running/wm", { type = "permit_ask", path = path })

    if not r or not r.asking then return end

    sys.sleep(25)
  end
end

function IMAGES.permitted(ns, path, attrs, asker, ask)
  path = tostring(path)

  local wants, yes = IMAGES.wants(ns, path, attrs), {}
  local own = attrs and attrs.kind == "program" and keyring_grant(path)

  -- One of Kosmos's own has all it asks for, less what a person took from it.
  if own and #wants == 0 then return nil end

  if own then
    local said = ns.permit("check", path, wants)

    if not said or not said.data:find("n", 1, true) then return nil end

    for i, want in ipairs(wants) do yes[want] = said.data:sub(i, i) ~= "n" or nil end
    return yes
  end

  local function all(said)
    for i, want in ipairs(wants) do
      if said == nil or said:sub(i, i) == "y" then yes[want] = true end
    end

    return yes
  end

  if #wants == 0 then return yes end
  if sys.boot("opt/kosmos/consent") == "off" then return all() end

  local said, _, code = ns.permit("check", path, wants)

  -- Outside /Home there is nowhere to keep an answer: what a person starts
  -- there has what it asks for, and what a held program starts has nothing.
  if not said then return code == 2 and not (asker or ns.confined) and all() or yes end

  if said.state == "changed" or said.data:find("?", 1, true) then
    if ask then
      ask(path)
    elseif ns.getattr("/Running/wm") then
      IMAGES.asked_on_screen(ns, path)
    elseif not ns.confined then
      return all((said.data:gsub("?", "y")))
    end

    said = ns.permit("check", path, wants)
  end

  return said and all(said.data) or yes
end

-- The paths of `/Home` a line `kosmos: folders Chat, Maps read` gives the
-- program at `path`: those, the program itself to read, its own folder
-- `/Home/Library/<name>`, its settings, and the settings everything reads.
function IMAGES.folders(ns, path, line, allowed)
  local name = tostring(path):match("([^/]+)%.lua$") or "program"
  local paths = {}

  local function add(how, under) paths[#paths + 1] = how .. "/Home/" .. under end

  -- An installed one with the rest of its folder.
  if path:match("^/Home/.") then
    paths[1] = "r" .. (path:match("^/Home/Apps/[^/]+") or path)
  end

  if not IMAGES.borrowed(ns, path, name) then
    add("w", "Library/" .. name)
    add("w", "Preferences/" .. name)
  end

  for _, p in ipairs(IMAGES.asks_for(line)) do
    if not allowed or allowed[p] then paths[#paths + 1] = p end
  end

  for _, shared in ipairs(IMAGES.SHARED) do
    if IMAGES.reaches(paths, "/Home/Preferences/" .. shared) ~= "w" then add("r", "Preferences/" .. shared) end
  end

  return paths
end

-- The folder a file is in, to read, for a program whose line says
-- `neighbours`: it steps through the files beside the one it opens. Nil for a
-- file in `/Home` itself, whose folder is everything, or in the system's.
function IMAGES.beside(line, file)
  if not line or not (line .. ","):find("neighbours%s*,") then return nil end

  local folder = file:match("^(/Home/.+)/[^/]+$")
  local top = folder and folder:lower():match("^/home/([^/]+)")

  if top and top ~= "system" and top ~= "library" and top ~= "preferences" then return "r" .. folder end
end

-- Whether `list` reaches `path`: "w", "r" or nil.
function IMAGES.reaches(list, path)
  local best

  path = path:lower()

  for _, p in ipairs(list) do
    local under = p:sub(2):lower()

    if path == under or path:sub(1, #under + 1) == under .. "/" then
      if p:sub(1, 1) == "w" then return "w" end
      best = "r"
    end
  end

  return best
end

-- Whether the program at `path` only shows `folder` to a person, who drives
-- it: Tracker, for a folder with something in it that `list` reaches.
function IMAGES.shows(path, list, folder)
  if path ~= "/Kosmos/Apps/tracker.lua" then return false end

  for _, p in ipairs(list) do
    if p:sub(2):lower():match("^(.*)/") == folder:lower() then return true end
  end

  return false
end

-- The files of `/Home` an argument string names, the whole of it or a word
-- of it, quoted or not (`files.quote`): those that are there, or `any`.
function IMAGES.files_in(ns, args, cwd, any)
  local found = {}

  local function look(word)
    word = tostring(word)
    if word:sub(1, 1) ~= "/" then word = tostring(cwd or "/") .. "/" .. word end
    word = word:gsub("//+", "/")

    -- The disk tells no capitals apart.
    if word:lower():match("^/home/.") then word = "/Home" .. word:sub(6) else return end

    if any and not word:find("%s") or ns.getattr(word) then
      found[#found + 1] = word
      return true
    end
  end

  args = tostring(args or "")

  if args == "" or #args >= 512 or look(args) then return found end

  local from = args:find("%S")

  while from do
    local quoted = args:match('^"(.-[^\\])"', from)
    local last = quoted and from + #quoted + 1 or args:find("%s", from) or #args + 1

    look(quoted and quoted:gsub('\\([\\"])', "%1") or args:sub(from, last - 1))
    from = args:find("%S", last + 1)
  end

  return found
end

--
-- **What of `/Home` a program is started with** (`docs/confine.md` C4, C5b):
-- the folders its line gives it and the files it was started with. Returns a
-- capability to them and the list; nothing for a program with no line, which
-- is given what its starter has; or nil and why.
--
-- `asker` is the list of the held program this one is started for, when it is
-- not the caller. It may name only files it reaches. A console program with
-- no line gets its folders, and one of the image's windows that says `all` is
-- driven by a person and keeps `/Home` - but for a Terminal told what to run.
--
IMAGES.RUNS_ITS_WORDS = { ["/Kosmos/Apps/terminal.lua"] = true }

function IMAGES.home(ns, path, attrs, args, cwd, asker, allowed)
  path = tostring(path)

  if not ns.confined and not ns.on_disk("/Home") then return nil end

  local line, windowed, all = IMAGES.declared(ns, path, attrs)

  -- All of /Home, which a person took from it.
  if all and allowed and not allowed["w/Home"] then line = "none" end

  local files = IMAGES.files_in(ns, args, cwd, asker)
  local paths, at = {}, {}

  if asker then
    local _, said = tostring(args or ""):lower():gsub("/+home/", "")

    -- Each path said has to be one of `files`, so none is passed over.
    if said > #files then return nil, "the program that asked for it names a file unclearly" end

    for _, file in ipairs(files) do
      if (file .. "/"):find("/%.%.?/")
         or not (IMAGES.reaches(asker, file) or IMAGES.shows(path, asker, file)) then
        return nil, "the program that asked for it has no access to " .. file
      end
    end
  end

  if not line and not ns.confined
     and (not asker or windowed and not (IMAGES.RUNS_ITS_WORDS[path] and tostring(args or "") ~= "")) then
    return nil
  end

  -- A path once, to change where any of its lines says so.
  local function give(p)
    local whole = p:sub(2)

    if not at[whole] then at[whole] = #paths + 1 end
    if p:sub(1, 1) == "w" or not paths[at[whole]] then paths[at[whole]] = p end
  end

  if line then
    local own = "w/Home/Library/" .. (path:match("([^/]+)%.lua$") or "program")

    for _, p in ipairs(IMAGES.folders(ns, path, line, allowed)) do
      give(p)

      -- The folders above one it may make, and its library, made for it.
      local under = p:match("^w/Home/(.+)$")
      local make = under and (p == own and under or under:match("^(.*)/[^/]+$"))

      if make and not ns.getattr("/Home/" .. make) then
        local whole = "/Home"

        for part in make:gmatch("[^/]+") do
          whole = whole .. "/" .. part
          if not ns.getattr(whole) then ns.send(whole, { type = "mkdir" }) end
        end
      end
    end
  else
    for _, p in ipairs(asker or ns.confined) do give(p) end
    if path:match("^/Home/.") then give("r" .. path) end
  end

  for _, file in ipairs(files) do
    give((asker and IMAGES.reaches(asker, file) or "w") .. file)

    local folder = IMAGES.beside(line, file)

    if folder and (not asker or IMAGES.reaches(asker, folder:sub(2))) then give(folder) end
  end

  return ns.narrow(paths, true)
end

local function spawn_grants(ns, path, caps, held, allowed)
  local attrs = ns.getattr(path)
  local desktop = (attrs and attrs.kind == "program") and ns.getattr("/Running/wm") ~= nil
  local flags = (may_pass_screen() and not desktop) and SPAWN_SCREEN or 0
  local at = {}

  local function give(name)
    if held[name] and at[name] == nil then
      caps[#caps + 1] = held[name]
      at[name] = #caps - 1
    end
  end

  -- In the pads' test mode the writable page goes down every line, so
  -- `padtest` reaches it through whatever started it - a Telnet session, a
  -- Terminal - as `/Sandboxes` does; only `padtest` is handed it as
  -- `pad_write`. On a machine in use the mode is off and nothing carries it.
  if sys.boot("opt/kosmos/pad") == "test" then give("padtest") end

  -- The keyring's two doors, the same way, for `locktest` (`docs/login.md`).
  if sys.boot("opt/kosmos/locktest") == "1" then
    give("locktest")
    give("logintest")
  end

  -- **A program installed in `/Home` says what it needs in its own
  -- header**, which the disk does not read for it as the image's store
  -- does: read here as its `kosmos: image` is (`IMAGES.named`), and only
  -- for what is given to any program that declares it - the camera, MIDI,
  -- Bluetooth and the tiles. Nothing a declaration alone may not have:
  -- the processes, audio's band, the network and the keyring stay the
  -- image's to say. Flight, installed, asks the tiles this way.
  --
  -- **But a system application's `needs audio` is heard** (`docs/media.md`
  -- M6c): a program read through `/Kosmos/Apps/<name>`, the read-only
  -- mount of a folder in `ns.SYSTEM_APPS`, is Kosmos's own, installed by
  -- the build as the image is, and Video moved there from the image at M6
  -- with its sound thread in the band. Only the band, which its budget
  -- bounds (`kernel/sched.h`): a thread there that runs longer than a ring
  -- drops back. The processes, the network and the keyring stay the
  -- image's.
  local function system_app()
    for _, folder in ipairs(ns.SYSTEM_APPS or {}) do
      if tostring(path):sub(1, #folder + 14) == "/Kosmos/Apps/" .. folder .. "/" then
        return true
      end
    end

    return false
  end

  if attrs and attrs.needs == nil and attrs.kind ~= "program" then
    local source = ns.read(path)
    local own = system_app()

    for line in (type(source) == "string" and source .. "\n" or ""):gmatch("(.-)\n") do
      if line ~= "" and not line:match("^%-%-") then break end

      local words = line:match("^%-%-%s*kosmos:%s*needs%s+(.+)$")

      for want in (words or ""):gmatch("%S+") do
        if SPAWN_DECLARED[want] and (not allowed or allowed[want]) then give(SPAWN_DECLARED[want]) end
        if SPAWN_GRANTED[want] and IMAGES.doors_tested() then give(SPAWN_GRANTED[want][1]) end
        if want == "audio" and own then flags = flags | SPAWN_AUDIO_BAND end
      end
    end
  end

  if sys.boot("opt/kosmos/doortest") == "all" and not keyring_grant(path) then
    for _, name in pairs(SPAWN_DECLARED) do give(name) end
    for _, name in ipairs{ "usb", "blocks", "disks" } do give(name) end
  end

  -- `cp` and the other file commands reach the other disks as they do `/Home`:
  -- with what their starter has.
  if attrs and attrs.kind == "program" and not attrs.folders and keyring_grant(path) then
    give("sandboxes")
    give("models")
  end

  for _, want in ipairs(attrs and attrs.needs or {}) do
    if want == "processes" then flags = flags | SPAWN_PROCCTL end
    -- SPAWN_CLOCK, `timed`'s (`docs/timesync.md` T2), where it can be handed on.
    if want == "clock" and held.clock then flags = flags | 2048 end
    if want == "audio" then flags = flags | SPAWN_AUDIO_BAND end         -- its threads may take the band
    if want == "profile" then flags = flags | SPAWN_PROFILE end          -- where every processor is
    if want == "network" and may_pass_net() then flags = flags | SPAWN_NET end

    if SPAWN_DECLARED[want] and (not allowed or allowed[want]) then give(SPAWN_DECLARED[want]) end

    -- The disks go with the sticks. `doors` is for a program that starts
    -- others, which can hand on only what it holds.
    if want == "doors" and keyring_grant(path) then
      for _, name in pairs(SPAWN_DECLARED) do give(name) end
      give("usb")
      give("permits")
    end

    if (want == "blocks" or want == "doors") and keyring_grant(path) then
      give("blocks")
      give("disks")
    end

    local granted = SPAWN_GRANTED[want]

    if granted and held[granted[1]] and granted[2](path) then give(granted[1]) end
  end

  return flags, at
end

--
-- **The program store's folders** (`binfs.c`, `view_of`): one store in the
-- image, shown as a folder for each root a mount gives. Written once, for
-- the shell's namespace and every program's runner alike - it was written
-- twice, and `/Kosmos/Fonts` went into one and not the other.
--
local BIN_FOLDERS = {
  { "/Kosmos/Apps",      "/apps" },       -- what opens a window
  { "/Kosmos/Programs",  "/programs" },   -- and the rest
  { "/Kosmos/Themes",    "/themes" },     -- the looks that ship
  { "/Kosmos/Desktops",  "/desktops" },
  { "/Kosmos/Keyboards", "/keyboards" }, -- the layouts (`keys.md`)
  { "/Kosmos/Templates", "/templates" },
  -- Write's templates (`office.md` O4), over the IDE's: longest prefix wins,
  -- so the IDE's list of project templates does not grow a `write`.
  { "/Kosmos/Templates/write", "/doctemplates/write" },
  { "/Kosmos/Examples",  "/examples" },
  { "/Kosmos/Tutorial",  "/tutorial" },
  { "/Kosmos/Fonts",     "/fonts" },      -- the image's fonts, as files (WebKit's)
  { "/Kosmos/Filters",   "/filters" },    -- the blocking lists, converted (`adblock.md`)
  { "/Kosmos/Documentation", "/documentation" }, -- the cheat sheet, the tutorials (JetSki's)
  { "/Kosmos/Deskbar",   "/deskbar" },    -- the menu as it ships (`menu_path`)
}

local function mount_bin_folders(ns, cap)
  for _, f in ipairs(BIN_FOLDERS) do
    ns.mount(f[1], cap, f[2], "bin")
  end
end

local function shell_main(console_cap, ramfs_cap, devices_cap, bin_cap,
                          lib_cap, app_cap, disk_cap, audio_cap, net_cap,
                          blocks_cap, drives_cap, backlight_cap, camera_cap,
                          midi_cap, notify_cap, share_cap, keyring_cap, tiles_cap,
                          mail_keys_cap, window_cap, mdns_cap, sharing_cap,
                          usb_cap, gpu_cap, bluetooth_cap, models_cap, disks_cap,
                          pad_cap, padtest_cap, tunnel_cap, vpn_cap, services_cap,
                          locktest_cap, logintest_cap, sandboxes_cap, sshkeys_cap,
                          wifi_cap, sshclient_cap, irckeys_cap, wifikeys_cap,
                          firewall_cap, modelkeys_cap, update_cap, permits_cap, permissions_cap,
                          answers_cap)
  local ns = new_namespace()
  ns.mount("/Devices/console", console_cap, nil, "console")
  ns.mount("/Temporary", ramfs_cap, nil, "ram")

  -- Longest prefix wins, so /Devices/console keeps going to the console server
  -- while everything else under /Devices goes to the device server. Two servers
  -- under one directory, and neither knows about the other - which is what a
  -- per-process mount table buys.
  ns.mount("/Devices", devices_cap, nil, "dev")

  --
  -- Every volume on every drive (USB step 6b, `docs/drives.html`).
  --
  -- **One server owns the whole prefix** rather than a mount per volume:
  -- drives appear and disappear while programs run, and a mount is made when
  -- a process is built, so a volume plugged in later could never be given a
  -- mount of its own in a namespace that already exists.
  --
  if drives_cap then ns.mount("/Drives", drives_cap, nil, "drives") end

  --
  -- Over the top of `/Devices`, because longest prefix wins.
  --
  -- `/Devices/audio` is a different server from the one that answers the rest
  -- of `/Devices`, exactly as `/Devices/console` is - the devices server describes
  -- hardware and this one *is* a piece of it. Mounted for everybody rather
  -- than passed to children the way `/Running/wm` is, because any program may
  -- ask to make a noise and the answer is a stream with a volume on it
  -- rather than a refusal.
  --
  if audio_cap then ns.mount("/Devices/audio", audio_cap, nil, "audio") end

  --
  -- `/Devices/blocks`: the USB sticks' blocks, served by the USB driver (USB step
  -- 5d, `usb.md` §7). Read only - the driver refuses a write - and mounted
  -- for every program, as `/Devices/audio` is; writing will be given to one
  -- process, the disk server, and not mounted like this.
  --
  if blocks_cap then ns.mount("/Devices/blocks", blocks_cap, nil, "blocks") end
  -- And `/Devices/disks`, the SATA disks' blocks in the same protocol (A2).
  if disks_cap then ns.mount("/Devices/disks", disks_cap, nil, "blocks") end

  --
  -- `/Devices/backlight`: the screen's brightness, from the backlight driver.
  -- Mounted for everybody, as `/Devices/audio` is and for its reason - a level a
  -- program may change - and the driver keeps a floor no caller can go
  -- under (`backlightproto.h`).
  --
  if gpu_cap then
    ns.mount("/Devices/gpu", gpu_cap, nil, "gpu")
  end

  -- `/Devices/usb`: every device on every USB port, driven or not
  -- (`docs/machine.md` M1, `usbproto.h`) - mounted for everybody, as the
  -- GPU's is: a list, and nothing in it to change.
  -- `/Devices/wifi` only where init started the station (`wifi_radio`).
  --
  if wifi_radio() then
    ns.mount("/Devices/wifi", wifi_cap, nil, "wifi")
  else
    wifi_cap = nil
  end

  if usb_cap then
    ns.mount("/Devices/usb", usb_cap, nil, "usb")
  end

  if backlight_cap then
    ns.mount("/Devices/backlight", backlight_cap, nil, "backlight")
  end

  --
  -- `/Notifications`: what applications have said (`notifyproto.h`). Not
  -- under `/Devices`, for `/Network`'s reason - it is somebody you ask, not
  -- a piece of the machine.
  --
  if notify_cap then ns.mount("/Notifications", notify_cap, nil, "notify") end

  --
  -- `/Network`, not `/Devices/net`, and the distinction is the one the window
  -- manager settled: a *card* is a device and the stack is someone you ask.
  -- The card is behind `SPAWN_NET` and has no name in the namespace at all,
  -- because nothing but the stack may reach it.
  --
  -- Plan 9 put the whole of networking under `/Network` as files - `/Network/tcp/
  -- clone`, then a `ctl` and a `data` - and `roadmap.md` M12 keeps that as
  -- the target. What is here is the same name with a declared protocol
  -- behind it, because there are no connections yet to be directories of.
  --
  --
  -- **And smbfs's capability beside the stack's** (`docs/sharing.md`,
  -- *`/Network` is already somebody's*): the stack answers `netproto.h`
  -- about `/Network` itself, smbfs answers `shareproto.h` - and from step
  -- N3 a share's files - about what is under it, and the two never overlap.
  --
  if net_cap then ns.mount("/Network", net_cap, nil, "net", share_cap) end

  -- And what is on it, by name (`docs/sharing.md` N11c).
  if mdns_cap then ns.mount("/Discovery", mdns_cap, nil, "mdns") end
  -- `/Sandboxes` only where init started its server: on the word init
  -- read, so the two cannot disagree (`docs/linux.md` L1).
  if sys.boot and sys.boot("opt/kosmos/sandboxes") then
    ns.mount("/Sandboxes", sandboxes_cap, "/Sandboxes", "disk")
  else
    sandboxes_cap = nil
  end
  -- `/Models` the same way, on its own word (`docs/xavier.md`, *Where the
  -- models live*): its endpoint is always handed, its server started and
  -- its drive mounted only on a machine started with one.
  if sys.boot and sys.boot("opt/kosmos/models") then
    ns.mount("/Models", models_cap, "/Models", "disk")
  else
    models_cap = nil
  end
  -- smbd's door (`docs/sharing.md` N12c): the shell holds it to pass on,
  -- and to send what is to be shared when it starts with the machine.
  if sharing_cap then ns.sharing_door(sharing_cap) end
  ns.permits_door(permits_cap)
  -- The stack's tunnel door (`docs/vpn.md` V4), held to pass on.
  if tunnel_cap then ns.tunnel_door(tunnel_cap) end
  -- `/Network/VPN` (`docs/vpn.md` V4): who may switch the VPN on and off -
  -- a program that could switch it off could make what is meant to go
  -- through it leak - so the shell holds it to pass on, and mounts it for
  -- itself, the prompt's `vpn` being a program it runs.
  if vpn_cap then ns.mount("/Network/VPN", vpn_cap, nil, "vpn") end
  if firewall_cap then ns.mount("/Network/Firewall", firewall_cap, nil, "firewall") end
  if update_cap then ns.mount("/Devices/update", update_cap, nil, "update") end
  if services_cap then ns.mount("/Services", services_cap, nil, "services") end

  -- The programs this image carries, the looks, the fonts and the menu:
  -- one store, read only, shown as folders (`BIN_FOLDERS`).
  mount_bin_folders(ns, bin_cap)

  -- And what programs load rather than run. Separate from the programs so
  -- that `ls /Kosmos/Programs` lists things you can type and nothing else.
  ns.mount("/Kosmos/Libraries", lib_cap, nil, "bin")
  ns.mount("/Kosmos/Kits", true, nil, "kits")          -- answered in-process

  -- What is running, and what each one exposes. A registry rather than a
  -- mount: the names under it appear and disappear with the programs.
  ns.mount_registry("/Running", app_cap, "app")

  -- Files, on the disk, surviving the power going off. design.md 8.1 names
  -- this as where user data lives, and the two reserved names at its root -
  -- `.super` and `.format` - are how the disk underneath it is asked about
  -- and laid down.
  --
  -- **One name now, which is `layout.html`'s root.** The disk was mounted
  -- three times - `/system` for what the operating system ships, `/user`
  -- for what somebody installed, `/Home` for what somebody made - and the
  -- first two held almost nothing: what the system ships is in the image,
  -- `/Kosmos`, and what somebody installs goes in `/Home/Apps` (`roadmap.md`
  -- 6s c3). A disk made before keeps its two folders, and nothing mounts
  -- them. The mount names a part of the disk still: before subtree mounts
  -- it had to be the whole disk at one name, and a file written by
  -- `mkimage` at `/Home/notes` arrived as `/Home/home/notes`.
  ns.mount("/Home", disk_cap, "/Home", "disk")
  ns.mount_system_apps(disk_cap)

  --
  -- ...and `/Home` moves into memory when there is no disk under it.
  --
  -- **Three programs told you it already worked this way.** `neofetch`,
  -- `machine` and `df` all printed "/Home is in memory and will not
  -- survive" on a machine with no disk, and it was an intention written in
  -- the present tense: `/Home` was mounted on the disk server whatever
  -- happened, and that server answers every request with "there is no
  -- filesystem here". The sentence was true about what somebody meant and
  -- false about what the machine did.
  --
  -- What found it was the machine it matters on. `make x86-uefi` is a
  -- ThinkPad-shaped QEMU - firmware, a loader, an i8042, no virtio
  -- anything - and on that machine the desktop does not come up at all:
  -- Tracker makes `/Home/Desktop` if it is missing, the disk refuses, and
  -- there is no backdrop. A laptop with no NVMe driver is exactly that
  -- machine, so this was the first real boot arriving without a desktop.
  --
  -- The same server that serves `/Temporary`, at a different root - so a file
  -- written to `/Home/notes` is `/Temporary/home/notes` as well, which is
  -- honest rather than a coincidence: it *is* the same memory, and it goes
  -- away for the same reason.
  --
  local home_in_memory = false

  do
    local sb = ns.read("/Home/.super")

    if type(sb) ~= "table" or not sb.formatted then
      ns.mount("/Home", ramfs_cap, "/Home", "ram")
      home_in_memory = true

      --
      -- And the directory itself, which is the part that looked like the
      -- mount not working.
      --
      -- `/Temporary` is mounted with no root, so its prefix names the server's
      -- own root and that always exists. This one is a *subtree*: `/Home`
      -- resolves to the path `/Home` inside the same server, and a path
      -- inside `ramfs` exists only once something has made it. So the mount
      -- was there and correct, and `ls /Home` answered `no such path`
      -- because there was no such node - which reads exactly like a mount
      -- that did not happen.
      --
      ns.send("/Home", { type = "mkdir" })

      --
      -- **The disk server's own names stay its own** (SATA A3): `.super`,
      -- `.format` and `.device` are what it says about the disk under it,
      -- and a disk with no filesystem yet - a partition Windows made, which
      -- is formatted only when a person asks - is exactly the one `mkfs`
      -- has to reach. In memory, they were paths nobody had made.
      --
      if type(sb) == "table" then
        for _, name in ipairs({ ".super", ".format", ".device" }) do
          ns.mount("/Home/" .. name, disk_cap, "/Home/" .. name, "disk")
        end
      end
    end
  end

  --
  -- **A person's preferences, in `/Home/Preferences`** (`roadmap.md` 6s d,
  -- `layout.html`): the folder made when it is not there, and the files
  -- that used to be dotfiles at the top of `/Home` moved into it once - on
  -- a home that has one where the new place has none, so a person's look,
  -- keyboard and Tracker survive the move. Here because the shell is the
  -- first to know where `/Home` is, and everything else is started after.
  -- The filesystem's own dotfiles, the IDE's working copies and a
  -- benchmark's results are not preferences and stay where they are.
  --
  do
    local PREFS = "/Home/Preferences"

    if not ns.getattr(PREFS) then ns.send(PREFS, { type = "mkdir" }) end

    for _, name in ipairs({ "appearance", "clock", "keyboard", "power",
                            "startup", "terminal", "tracker", "logview",
                            "music", "network", "ide" }) do
      local old, new = "/Home/." .. name, PREFS .. "/" .. name

      if ns.getattr(old) and not ns.getattr(new) then
        local moved, why = ns.send(old, { type = "rename", to = new })

        if not moved then
          print(("shell: %s stayed where it was: %s"):format(old, tostring(why)))
        end
      end
    end
  end

  local function out(s) write_text(ns, "/Devices/console", s) end

  -- An installed program's image made at the prompt is said where it was
  -- typed: this process's own `print` reaches nothing (`IMAGES`).
  IMAGES.say = function(text) out(text .. "\n") end
  local function readline() return ns.read("/Devices/console") end

  --------------------------------------------------------------------------
  -- help
  --
  -- A table rather than a function, with __tostring and __call, so that both
  -- `help` and `help("gfx")` do something sensible. The shell prints the
  -- result of what you type through tostring, so a bare `help` renders the
  -- overview without the parentheses that every newcomer forgets.
  --------------------------------------------------------------------------
  local topics = {}

  topics.overview = [=[
Kosmos - a microkernel with a Lua userland.

You are typing at a *process*. The console server reads what you type
and sends it to the shell over IPC. The shell runs it in its own
lua_State, and the answer comes back the same way.

  2 + 2
  ("hello"):upper()

The shell can reach only what Kosmos gave it. Nothing is global.
Try `sys.write("direct")`: it returns -102, because the shell does
not own the console and has to ask.

The prompt takes commands as well as Lua. `/commands` lists them.

  devices              a command
  /devices             the same command, said explicitly
  fs.list("/Devices")  the same thing, as a program

**A leading slash means a command**, unless the word is a file ending in
`.lua`, which runs: `/Home/hello.lua`. Without a slash, a word is a
command only when it does not also name something in Lua. So `devices`
works, and if you alias `print` or `type` you have to type `/print`.

  ls /bin        the programs this image carries
  run <name>     run one, in a process of its own (a bare name works too)
  ./hello.lua    run a file from where you are - so does hello.lua

  help "shell"   every command worth typing, in one page
  help "fs"      files, through this process's namespace
  help "gfx"     surfaces, the screen, and text
  help "sys"     what a process can ask the kernel for
  help "dev"     the devices in this machine, and the status bar
  help "demos"   things worth typing

**You need the quotes.** `help "fs"` is a Lua call, and `/help fs` is the
command. A bare `help fs` does not work, because the shell reads it as Lua.
]=]

  topics.shell = [=[
The prompt, as a place to work.

THE LINE YOU ARE TYPING
  up / down            the lines typed before; they survive a reboot,
                       in /Home/Preferences/shell/history
  backspace            the editing there is by default
  with opt/kosmos/lineedit, the shell's own editor: left and right,
  Control-A/E, Control-K/U/W/Y, Control-R to search back, Tab to
  complete and Tab Tab to list
  Control-C            abandon the line and start a fresh one
  !! !$ !grep ^a^b     the last line, its last word, the last grep,
                       the last line with a changed to b
  history              the lines kept, numbered; !12 runs one again

QUOTING
  "/Home/My Pictures"  double quotes: one word; $x still expands
  'it costs $5'        single quotes: nothing inside is special
  My\ Pictures         a backslash: the next character as itself

PUTTING PROGRAMS TOGETHER
  ls | sort -r | head -n 3     each one's output the next one's input
  devices > dev.txt            into a file; >> adds to the end of it
  wc < dev.txt                 a file as the input
  ls x && echo ok || echo no   the second if the first worked, else the third
  a ; b                        one after the other, whatever happened
  say 90 later &               started and not waited for; `jobs`, `fg`
  echo $?                      how the last one ended: 0 is success
  echo $((7 / 2 + n++))        integer arithmetic, as C's
  echo {a,b}c {1..3}           ac bc 1 2 3
  echo $(ls | wc)              what a command printed, as words
  ls *.lua  ls **/*.png        names that match, here or at any depth

SCRIPTING
  x=1; echo $x                 a variable; a Lua global with a plain
                               value is one too
  for f in *.txt; do wc $f; done
  if [ -f a.txt ]; then echo yes; else echo no; fi
  while read line; do echo "$line"; done < a.txt
  case $f in *.txt) echo text;; *) echo other;; esac
  cat <<EOF                    the lines up to EOF as the input; $x
  ...                          expands in them unless it is <<'EOF',
  EOF                          and <<- takes their tabs off
  grep x <<< "$line"           a word as the input
  greet() { echo "hello $1"; }  then `greet you`
  ./tidy.sh a b                a file of these lines, $1 and $2 inside
  alias h='ls /Home'           a word that stands for a line
  /Home/Preferences/shell/rc   run when the prompt starts: aliases,
                               functions, PROMPT='%~> '

MOVING AROUND
  pwd                  where you are
  cd <path>            somewhere else; `cd` alone goes to /Home
  cd -                 back where you were
  pushd <path> / popd  somewhere, and back again later
  ls [path]            one level
  tree [path]          all of them, from here down

READING
  cat <path>           the whole thing - a value, so a table prints as one
  head [-n 5] <path>   the first lines, ten by default
  tail [-n 5] <path>   the last ones
  wc <path>            lines, words and bytes
  grep <pat> <path>    the lines that match, with their numbers
  du [path]            how much is under each directory in here

CHANGING
  touch <path>         an empty file
  mkdir <path>         one directory, no -p
  cp <from> <to>       a directory as the destination means "into it"
  mv <from> <to>       rename and move are the same operation
  rm [-r] <path>...    delete; -r deletes a folder and all in it
  save <path> <text>   write a line and read it back
  edit <path>          the editor, in a window

ABOUT A FILE
  stat <path>          kind, size, and where the bytes are
  which <name>         where a program is, if it is anywhere
  attr <path>          its attributes
  attr <path> k=v      set one
  find kind=note       everything that matches, anywhere that can answer

THE MACHINE
  ps                   what is running, with an id and a band each
  kill <id or name>    end one; if two have that name, use the id
  df                   what each mount holds, and what the disk has left
  neofetch             the short answer
  machine              the long one, including what Kosmos can't find out
  ps / mem / cpu       processes, memory, processors
  devices              every device, and whether a driver claimed it
  diskinfo             what is on the disk
  checkhome            look over /Home for damaged files; changes nothing

WHERE THINGS LIVE
  /bin                 the programs, in the image
  /Kosmos/Libraries    the libraries, in the image
  /Kosmos/Kits         the kits: C, in every program's own image
  /Home                what you have, on the disk; it survives a reboot
  /Temporary           memory; this does not
  /Devices             the hardware
  /Drives              other drives, by their names
  /Network             the network
  /Running             what is running now, by name

`/` is a list of mounts. A server answers for each one, often a
different server, and `ls /` shows the ones this process can reach.

ONE RULE THAT WILL CATCH YOU
  The shell runs a line of Lua as Lua: `print(1 + 1)`, `fs.list("/")`,
  `2 + 2`. Anything Lua cannot make sense of is a command line. When a
  word is both, `/grep` is the program.

  A pipe runs two programs one after the other. The shell keeps what
  the first one prints and gives it to the second.
  `docs/shell.md` has the whole account.

WHAT KOSMOS LEAVES OUT
  chmod, chown, sudo, useradd - there are no users and no permission
  bits. Your capabilities decide what you may reach, and no command
  can change them.
  man - it is `help`.
  Control-Z, bg, trap, signals, fork - nothing interrupts a program
  from outside, and a subshell is this shell restoring its state.
]=]

  topics.fs = [=[
fs - this process's namespace, not a global filesystem.

At the prompt:

  ls [path]      a program in /bin; pwd and cd are the shell's own
  cat <path>     a program in /bin: reads one thing and prints it
  /commands      every command the shell knows

Only the shell knows the working directory. Every server gets a whole
path, so `fs.read` works the same way for every program.

`fs` is the shell's table of mounts. A path that matches no mount does
not exist.

  fs.list("/Temporary")                 -> a table of names
  fs.read("/Temporary/sensor")          -> what a program wrote there
  fs.write("/Temporary/x", { n = 1 })   -> true
  fs.getattr("/Temporary/x")            -> { size = ... }
  fs.read("/nowhere")                   -> nil, "no such path: /nowhere"

Values are Lua values, not bytes. A read gives you back the table you
wrote, integers still integers and floats still floats.

]=]

  topics.gfx = [=[
gfx - surfaces, and the only code that computes a pixel offset.

  gfx.screen()             the framebuffer, as a surface
  gfx.surface{ w=, h= }    an offscreen one, from this process's heap
  gfx.font                 { w = 8, h = 16 }, the bitmap font's cell

On a surface:

  s:size()                        -> width, height
  s:fill(x, y, w, h, colour)
  s:span(x, y, len, colour)
  s:text(x, y, string, fg [, bg]) -> the x the next character starts at
  s:blit(src, sx, sy, w, h, dx, dy)
  s:blend(src, sx, sy, w, h, dx, dy [, alpha])
  s:stretch(src, sx, sy, sw, sh, dx, dy, dw, dh [, alpha])
  s:get(x, y) / s:set(x, y, colour)
  s:free()

Colours are 0xAARRGGBB. Everything clips rather than complaining, so
drawing off the edge is fine. Every pixel loop runs in C - Lua decides
what to draw and where, and never computes an address.

Surfaces come from the kernel, not from this process's 2 MB heap: a
full-screen one is 3.2 MB and the heap is small on purpose, so that
collections stay short. `ps` counts them under `mapped`.
]=]

  topics.sys = [=[
sys - the syscalls, all twelve of them.

  sys.ticks()              the monotonic counter; time things with it
  sys.write(s)             refused here: the shell does not own the console
  sys.pack(v)/unpack(s)    a Lua value as bytes, and back
  sys.spawn(role, caps)    another process from this same image
  sys.wait()               -> id, exit code
  sys.endpoint()           a new IPC endpoint
  sys.serve(cap)           in sys.spawn's list: the child answers on it
  sys.call(cap, table)     send and wait for the reply
  sys.receive/reply        the other side of it
  sys.yield(), sys.exit(n)

A capability is an index into this process's own table. There are no
global names: you can reach only what is in the table, and you cannot
guess a number to get more.

  sys.call(99, {})         -> nil, "no such capability"
]=]

  topics.dev = [=[
This machine and its devices.

  devices        every device, one line each
  cpu            the processor, decoded from its own ID registers
  mem            RAM, and how much of it the kernel has
  ps             threads, processes and endpoints, used of total

All four read /Devices, which is a *server*. You list and read it the same
way you do files:

  fs.list("/Devices")
  fs.read("/Devices/cpu").part
  fs.read("/Devices/memory").free_mb

The kernel decodes none of it. `sys.info()` returns raw ID registers and
pool counts, and tables in Lua turn 0x410fd083 into "Cortex-A72". A new
processor needs a new table, and the kernel stays the same.

The status bar:

  monitor        along the bottom of the screen, for ten minutes
  monitor 30     for thirty seconds; Control-C stops either sooner
  monitor &      the same, drawing on while you use the prompt

It draws in the rows the kernel console reserves for its boot progress
bar, so text never scrolls over it.

Aliases:

  alias                list every alias
  aliases              the same thing
  alias ll devices     make one
  alias m=monitor      either spelling works

**And a command can be a Lua program.** `alias` points one word at
another; `def` compiles a line of Lua and gives it a name, so anything
you can type here can become a command:

  def hot = local d = fs.read("/Temporary/sensor")
            return d.celsius > 40 and "hot" or "cold"
  /hot

The argument string arrives as `...`, so a program can take one:

  def count = local n = 0
              for _ in ipairs(fs.list(...)) do n = n + 1 end
              return n .. " under " .. ...
  /count /Devices

The shell compiles it when you define it, so you see a syntax error right
away. It can reach what you can reach at the prompt. The shell forgets
your definitions when it ends.
]=]

  topics.demos = [=[
Things worth typing.

Draw on the screen:

  local s = gfx.screen() s:fill(80, 300, 400, 200, 0xff1f6feb)
  local s = gfx.screen() s:text(80, 520, "hello", 0xff7ee787)

A gradient, 256 fills, each a C pixel loop:

  local s = gfx.screen() for i=0,255 do s:fill(80+i*3, 560, 3, 80, 0xff000000 + i*0x010101) end

Make the machine busy and watch it:

  monitor &          a status bar along the bottom of the screen
  benchmark 4        four processes spinning for ten seconds (or `spin 4`)

`benchmark` starts processes that never yield, so the scheduler has to
preempt them, as it does with a real workload.

Time something, in counter ticks:

  local a = sys.ticks() for i=1,200000 do end return sys.ticks() - a

The serialiser, which is how every message travels:

  #sys.pack({ hello = "world", n = 7 })
  sys.unpack(sys.pack({ deep = { "a", "b" } })).deep[2]
  sys.pack(print)            -> refused: a function cannot cross

Attributes, and a query that finds by them rather than by name:

  fs.write("/Temporary/a", "one")
  fs.setattr("/Temporary/a", { kind = "note" })
  fs.query("/Temporary", { kind = "note" })

The idea comes from BeOS: the filesystem is a database, and a folder is
a saved query. `find` and `watch` use these two calls.
]=]

  --
  -- Usage is the difference between two readings, never one.
  --
  -- The kernel counts ticks charged to the idle thread and ticks charged to
  -- everything else, both only rising. A single reading says what fraction
  -- of *all time since boot* was busy, which after a minute of sitting at a
  -- prompt is a number that never moves again. Two readings say what has
  -- happened since the last look, which is the question actually being
  -- asked.
  local last_idle, last_busy = nil, nil

  local function cpu_usage(k)
    local idle, busy = k.idle_ticks, k.busy_ticks
    local pct

    if last_idle then
      local di, db = idle - last_idle, busy - last_busy
      if di + db > 0 then pct = (db * 100) // (di + db) end
    end

    last_idle, last_busy = idle, busy
    return pct
  end

  local function bar(pct, width)
    -- A meter that is readable at a glance and needs no glyphs the font
    -- might not have.
    local filled = (pct * width) // 100
    return "[" .. string.rep("#", filled) .. string.rep(".", width - filled) .. "]"
  end

  --
  -- Collects the processes this shell spawned and has finished with.
  --
  -- A process that exits keeps its slot until somebody waits for it: that is
  -- what makes an exit code readable afterwards. init reaps its own
  -- children; nobody was reaping the shell's, so spawning from the prompt
  -- filled the pool with slots that `ps` did not even count.
  --
  -- Non-blocking, which is why SYS_WAIT grew a flag: a blocking drain at the
  -- prompt would sit there for as long as a detached program takes.
  local function reap()
    for _ = 1, 32 do
      local id = sys.wait(true)
      if not id then return end
    end
  end

  --------------------------------------------------------------------------
  -- Commands.
  --
  -- The prompt is a Lua REPL and stays one; this is a layer in front of it so
  -- that the common things are words rather than programs. A line is treated
  -- as a command when its first word names one **and the rest contains no
  -- Lua punctuation** - so `devices` and `devices all` are commands while
  -- `devices("x")` is an expression.
  --
  -- `help` is *not* one of them, and this comment used it as the example
  -- for months while being wrong about it: `help` also names a value in
  -- the environment, so `shadows_lua` sends it to Lua and `help gfx` is a
  -- syntax error. `help "gfx"` and `/help gfx` are the spellings.
  --
  -- Aliases are a table from word to word, which is all an alias needs to be.
  --------------------------------------------------------------------------
  local commands = {}
  local aliases = {}

  -- The words Lua will not let you use as a name, plus everything already
  -- in scope. A command whose name collides with either is reachable only
  -- as `/name`; see the dispatcher below for why.
  local KEYWORDS = {
    ["and"]=true, ["break"]=true, ["do"]=true, ["else"]=true, ["elseif"]=true,
    ["end"]=true, ["false"]=true, ["for"]=true, ["function"]=true,
    ["goto"]=true, ["if"]=true, ["in"]=true, ["local"]=true, ["nil"]=true,
    ["not"]=true, ["or"]=true, ["repeat"]=true, ["return"]=true,
    ["then"]=true, ["true"]=true, ["until"]=true, ["while"]=true,
  }

  local env

  local function shadows_lua(word)
    return KEYWORDS[word] or (env ~= nil and env[word] ~= nil)
  end

  local function fmt_bytes(pages, size)
    return string.format("%d MB", pages * size // (1024 * 1024))
  end

  --------------------------------------------------------------------------
  -- A working directory, and the commands that use one.
  --
  -- It lives in the shell, not in the kernel and not in a server, because it
  -- is the shell's idea: a convenience for a person typing. A server is told
  -- a whole path, always, and knows nothing about where anybody thinks they
  -- are. That is what keeps `fs.read` the same operation whoever calls it.
  --------------------------------------------------------------------------
  local cwd = "/"

  local function resolve(path)
    if path == nil or path == "" then return cwd end
    if path:sub(1, 1) == "/" then return path end
    if cwd == "/" then return "/" .. path end
    return cwd .. "/" .. path
  end

  -- A path with its `.` and `..` taken out, so `../hello.lua` names the file a
  -- person means rather than a directory called `..` that no server has.
  local function tidy(path)
    local parts = {}

    for part in path:gmatch("[^/]+") do
      if part == ".." then
        parts[#parts] = nil
      elseif part ~= "." then
        parts[#parts + 1] = part
      end
    end

    return "/" .. table.concat(parts, "/")
  end

  --
  -- **Words, as every program reads them**: `files.words`, the one door
  -- (`testing.md` 18.414) - so `cd "/Home/My Pictures"` and
  -- `run "/Home/my programs/hi.lua"` take the quoted path whole, and a path
  -- with no space is typed as it always was. Read from `/Kosmos/Libraries`
  -- once, the first time a line needs it, rather than written out again here.
  --
  local door

  local function files_door()
    if not door then
      local source = ns.read("/Kosmos/Libraries/files.lua")
      local chunk = type(source) == "string"
                    and load(source, "=/Kosmos/Libraries/files.lua", "t",
                             setmetatable({ fs = ns }, { __index = _G }))
      local ok, kit = pcall(chunk or error)

      if not ok or type(kit) ~= "table" then
        out("shell: couldn't read /Kosmos/Libraries/files.lua\n")
        return nil
      end

      door = kit
    end

    return door
  end

  local function words(text, most)
    local kit = files_door()

    if not kit then return {}, "" end

    return kit.words(text, most)
  end

  -- And the other way: a path as one word, quoted only when it has to be.
  local function quote(word)
    local kit = files_door()

    return kit and kit.quote(word) or tostring(word)
  end

  --------------------------------------------------------------------------
  -- Commands that are Lua programs.
  --
  -- `alias` points one word at another. `def` is the more useful half: it
  -- compiles a line of Lua into a command, so anything you can write at this
  -- prompt can be given a name and a place in `/commands`.
  --
  --   def ls2 = for _, n in ipairs(fs.list(...)) do print(n) end
  --   /ls2 /Temporary
  --
  -- The argument string arrives as `...`, so a program can take one. It is
  -- compiled once, when defined, so a syntax error is reported then rather
  -- than the first time somebody runs it - and it is compiled into the same
  -- environment the prompt uses, so it can reach exactly what you can.
  --------------------------------------------------------------------------
  commands.def = function(arg)
    local name, source = arg:match("^([%w_%-]+)%s*=%s*(.+)$")

    if not name then
      name, source = arg:match("^([%w_%-]+)%s+(.+)$")
    end

    if not name or not source then
      out("usage: def <name> <lua>   or   def <name> = <lua>\n")
      out("the argument string arrives as ...\n")
      return
    end

    -- No preamble. A chunk loaded by `load` is already a vararg function, so
    -- `...` inside the source is the argument string with nothing added -
    -- the first version wrote `local ... = ...` in front, which is not legal
    -- Lua at all and failed at definition time for every program.
    local chunk, err = load(source, "=" .. name, "t", env)

    if not chunk then
      out("def: " .. tostring(err) .. "\n")
      return
    end

    commands[name] = function(rest)
      local results = table.pack(pcall(chunk, rest))

      if not results[1] then
        out("error: " .. tostring(results[2]) .. "\n")
        return
      end

      for i = 2, results.n do
        out(tostring(results[i]) .. (i < results.n and "\t" or "\n"))
      end
    end

    out(name .. " defined; run it as /" .. name .. "\n")
  end

  --------------------------------------------------------------------------
  -- Running a program.
  --
  -- The shell reads nothing: it asks whether the program exists, spawns a
  -- process, and tells it the path. That process has /bin too, and fetching
  -- the source is its business - so the bytes cross the boundary once.
  --
  -- This is what exec looks like with no ambient authority. No path search,
  -- no inherited environment, no global tree: the program gets exactly the
  -- capabilities named here and can pass on no more than it holds.
  --------------------------------------------------------------------------
  --
  -- **A program's console served by the shell** (`docs/shell.md`, S2 and
  -- S7): for a pipe, a `>` or a `<`, each program is handed an endpoint of
  -- the shell's own as its `/Devices/console`, and this answers it as
  -- `terminal.lua` answers its child - a WRITE kept or passed to the next
  -- stage, a READ answered a line at a time from what the stage before
  -- wrote, `CON_ERR_END` when that stage has ended - until every stage has
  -- ended. **All of a pipeline's stages at once**: the bookkeeping is
  -- `/Kosmos/Libraries/shell/pipes.lua`, and this loop only carries its
  -- answers to the endpoints and the processes. Control-C still reaches
  -- them: POLL asks the real console. There is no descriptor to hand
  -- between processes (`design.md` §17), so the shell holds the bytes.
  --
  local con_kit
  local shell_pipes                 -- pipes.lua, once `shell_use` exists

  local function serve_stages(stages, input, capture)
    con_kit = con_kit or sys.kit("console")

    local con = con_kit
    local p = shell_pipes.new(#stages, {
      input = input, capture = capture,
      interrupted = function() return ns.interrupted("/Devices/console") == true end,
    })
    local stage_of = {}

    for k, st in ipairs(stages) do stage_of[st.id] = k end

    local ERRORS = con and { ["end"] = con.ERR_END or con.ERR_NO_READER,
                             busy = con.ERR_BUSY, bad_op = con.ERR_BAD_OP } or {}

    local function carry(acts)
      for _, act in ipairs(acts) do
        if act[1] == "reply" then
          local reply = act[3]

          if reply.error then reply = { error = ERRORS[reply.error] or ERRORS.bad_op } end
          pcall(sys.reply_raw, act[2], con.encode_reply(reply))
        elseif act[1] == "show" then
          write_text(ns, "/Devices/console", act[2], act[3])
        elseif act[1] == "kill" then
          pcall(sys.kill, stages[act[2]].id)
        end
      end
    end

    local function handle(k, bytes, who)
      local req = con.decode_request(bytes)

      if not req then
        pcall(sys.reply_raw, who, con.encode_reply({ error = con.ERR_BAD_OP }))
      elseif req.op == con.WRITE then
        carry(p:request(k, "write", who, req.text, (req.colour ~= 0) and req.colour or nil))
      elseif req.op == con.READ then
        carry(p:request(k, "read", who))
      elseif req.op == con.POLL then
        carry(p:request(k, "poll", who))
      elseif req.op == con.KEYS then
        carry(p:request(k, "keys", who))
      else
        carry(p:request(k, "other", who))
      end
    end

    while con and not p:finished() do
      local any = false

      -- Every stage's endpoint, without waiting: whoever has asked - a few
      -- requests each, then the next stage. A producer that never ends is
      -- always ready again the moment its write is answered, and drained
      -- to empty it held the loop until the pipe was full, so the stage
      -- after it - the one a person is watching - waited 64 KB for its
      -- first line.
      for k, st in ipairs(stages) do
        for _ = 1, 8 do
          local bytes, who = sys.receive_raw(st.cons, true)

          if not bytes then break end
          any = true
          handle(k, bytes, who)
        end
      end

      -- Whoever ended: a stage, told to the bookkeeping; anything else was
      -- a job started with `&`, collected as `reap` would have.
      local ended, code = sys.wait(true)

      while ended do
        if stage_of[ended] then carry(p:ended_with(stage_of[ended], code)) end
        ended, code = sys.wait(true)
      end

      -- Nothing asked: a tick's sleep, woken early by the last stage,
      -- which is the one whose output a person is watching.
      if not any and not p:finished() then
        local last = #stages
        local bytes, who = sys.receive_raw(stages[last].cons, false, 1)

        if bytes then handle(last, bytes, who) end
      end
    end

    return p:status(), p:output()
  end

  local function run_program(name, argument, detach, how)
    local path, page = ns.program(name)

    -- A retired window's name: System Monitor, on its page (`ns.program`).
    if page then
      argument = page .. ((argument and argument ~= "") and (" " .. argument) or "")
    end

    -- Asked about rather than read. The shell does not need the program;
    -- the process that will run it does.
    local attrs, err = ns.getattr(path)

    if not attrs then
      return false, path .. ": " .. tostring(err)
    end

    local ep = sys.endpoint()
    if not ep then return false, "no endpoint for the program" end

    -- Its console the shell's to serve, when what it prints is kept or
    -- what it reads is given (`serve_child`); started detached, since the
    -- runner answers an attached call only when the program has ended.
    local cons = how and (how.capture or how.input ~= nil) and sys.endpoint() or nil
    local served = cons ~= nil

    if served then detach = true end

    -- The folders it declared, or all of `/Home` (`IMAGES.home`).
    local allowed = IMAGES.permitted(ns, path, attrs)
    local home, folders = IMAGES.home(ns, path, attrs, argument, how and how.cwd or cwd, nil, allowed)

    if not home and folders then
      sys.destroy(ep)
      if cons then sys.destroy(cons) end
      return false, path .. ": " .. folders
    end

    -- What the program declared, and what this shell may hand on
    -- (`spawn_grants`). The camera, MIDI and the rest go on the end, so
    -- everything before them keeps its number; their places are said in
    -- the request.
    local caps = { sys.serve(ep), cons or console_cap, ramfs_cap, bin_cap, devices_cap,
                   lib_cap, app_cap, home or disk_cap, audio_cap, net_cap,
                   drives_cap, backlight_cap, notify_cap, share_cap }
    local flags, at = spawn_grants(ns, path, caps, {
      clock = true,   -- the shell holds SPAWN_CLOCK; a runner does not
      camera = camera_cap, midi = midi_cap, bluetooth = bluetooth_cap,
      keyring = keyring_cap, tiles = tiles_cap, mailkeys = mail_keys_cap,
      windowserver = window_cap, sharing = sharing_cap, mdns = mdns_cap,
      sandboxes = sandboxes_cap, models = models_cap, gpu = gpu_cap,
      usb = usb_cap, disks = disks_cap, blocks = blocks_cap, pad = pad_cap, padtest = padtest_cap,
      wifi = wifi_cap,
      locktest = locktest_cap, logintest = logintest_cap, lock = locktest_cap,
      tunnel = tunnel_cap, vpn = vpn_cap, services = services_cap,
      sshkeys = sshkeys_cap, sshclient = sshclient_cap, irckeys = irckeys_cap,
      wifikeys = wifikeys_cap, firewall = firewall_cap, modelkeys = modelkeys_cap,
      update = update_cap, permits = permits_cap, permissions = permissions_cap,
      answers = answers_cap,
    }, allowed)

    -- In the program's own image when it names one (`IMAGES.spawn`).
    local id, why = IMAGES.spawn(ns, path, RUNNER_ROLE, caps, flags)

    if home then
      if id then ns.narrow_for(home, id) end
      sys.release(home)
    end

    if not id then
      sys.destroy(ep)
      if cons then sys.destroy(cons) end
      return false, why or "could not start a process for it"
    end

    -- A command line too long for a message is refused, as `launch`
    -- refuses it (18.734): raised, it ended the shell that typed it.
    local sent, reply = pcall(sys.call, ep, {
      path = path, args = argument or "", cwd = how and how.cwd or cwd,
      piped = how and (how.input ~= nil or how.piped) or nil,
      detach = detach and true or false,
      console = 1, data = 2, bin = 3, devices = 4, lib = 5, app = 6,
      disk = 7, audio = 8, net = 9, blocks = at.blocks, drives = 10,
      backlight = 11, notify = 12, share = share_cap and 13 or nil,
      camera = at.camera, midi = at.midi, keyring = at.keyring, tiles = at.tiles,
      mailkeys = at.mailkeys, windowserver = at.windowserver, mdns = at.mdns,
      sharing = at.sharing, sandboxes = at.sandboxes, models = at.models,
      gpu = at.gpu, usb = at.usb, disks = at.disks, wifi = at.wifi,
      bluetooth = at.bluetooth, pad = at.pad, padtest = at.padtest,
      locktest = at.locktest, logintest = at.logintest, lock = at.lock,
      tunnel = at.tunnel, vpn = at.vpn, services = at.services,
      sshkeys = at.sshkeys, sshclient = at.sshclient, irckeys = at.irckeys,
      wifikeys = at.wifikeys, firewall = at.firewall, modelkeys = at.modelkeys,
      update = at.update, permits = at.permits, permissions = at.permissions,
      answers = at.answers,
      home_in_memory = home_in_memory or nil, home = folders,
      protostamp = sys.protostamp,
    })

    -- A private channel for one message. There are ninety-six of them, and
    -- leaving them behind is how a pool runs out for reasons nobody sees.
    sys.destroy(ep)

    if not sent then
      if cons then sys.destroy(cons) end
      sys.wait()
      return false, ("its command line, %d bytes, is too long to hand to it"):format(#(argument or ""))
    end

    -- A pipeline's stage: started, and served with the others.
    if served and how.spawn_only then return true, nil, nil, nil, id, cons end

    if served then
      local code, output = serve_stages({ { id = id, cons = cons } }, how.input, how.capture)

      sys.destroy(cons)
      return code == 0, nil, code, output, id
    end

    -- A detached program is still running; waiting for it would be exactly
    -- what detaching was for. The next command's reap collects it.
    if not detach then sys.wait() end

    if not reply then return false, "the program did not answer" end

    -- Its code as the runner heard it (`sys.exit`, or 1 for an error), so
    -- `$?` and `&&` mean what they say.
    local code = math.tointeger(reply.code) or (reply.ok and 0 or 1)

    if not reply.ok then return false, reply.error, code, nil, id end

    return true, nil, code, nil, id
  end

  commands.clear = function()
    -- Fifty newlines, because neither sink understands an escape sequence:
    -- the serial side is whatever terminal you are in, and the screen side
    -- is forty lines of glyph blitting with no notion of a cursor address.
    out(string.rep("\n", 50))
  end

  commands.devices = function()
    local names = ns.list("/Devices")
    if not names then return end

    out("Devices found on this machine. You read each one in /Devices the\n")
    out("same way as a file: fs.read(\"/Devices/cpu\").\n\n")

    -- Named here rather than listed by the device server, because it is not
    -- the device server that answers for it.
    --
    -- And it says what the node *is* rather than what the hardware is,
    -- which it used to: "PL011 UART, polled", printed on a PC that has a
    -- 16550 at port 0x3f8 and no PL011 anywhere. Nothing here knows which
    -- - the console server does, and it answers with lines of input rather
    -- than with descriptions - so the honest thing is not to claim.
    out("  /Devices/console    served by the console server, not by /Devices: a\n")
    out("                      read of it is a line of input, not a\n")
    out("                      description\n")

    for _, name in ipairs(names) do
      --
      -- Not the console: it is described above, and a read of it is a line
      -- of input, so reading it here waited for one - `devices` stopped
      -- after `/Devices/clock` until somebody typed.
      --
      if name == "console" then goto next end

      local d = ns.read("/Devices/" .. name) or {}
      local summary = ""

      if name == "cpu" then
        summary = string.format("%s %s %s, %d core%s",
          d.implementer, d.part, d.revision, d.cores, d.cores == 1 and "" or "s")
      elseif name == "memory" then
        summary = string.format("%d MB, %d MB free", d.total_mb, d.free_mb)
      elseif name == "kernel" then
        summary = string.format("%d threads, %d processes, %d spaces",
          d.threads, d.processes, d.spaces)
      elseif name == "screen" then
        summary = string.format("%dx%d, %d bytes a row", d.width, d.height, d.pitch)
      elseif name == "keyboard" then
        summary = "present"
      elseif name == "timer" then
        summary = string.format("%d Hz tick, %d MHz counter",
          d.hz, d.counter_hz // 1000000)
      end

      out(string.format("  /Devices/%-10s %s\n", name, summary))

      ::next::
    end
  end

  commands.cpu = function()
    local c = ns.read("/Devices/cpu")
    if not c then return end

    -- What every machine answers, then what only this one does. /Devices/cpu
    -- carries the architecture precisely so a reader can tell the
    -- difference rather than printing "nil" for a field that was never
    -- going to be there.
    if c.implementer then
      out(string.format("%s %s %s\n", c.implementer, c.part, c.revision))
    else
      out(string.format("%s\n", c.arch))
    end

    if c.midr then
      out(string.format("  MIDR_EL1      0x%08x\n", c.midr))
    end

    out(string.format("  architecture  %s\n", c.arch))
    out(string.format("  cores         %d  (SMP is not on yet)\n", c.cores))
    out(string.format("  running at    EL%d\n", c.el))

    if c.pa_bits then
      out(string.format("  addresses     %d-bit physical\n", c.pa_bits))
      out(string.format("  cache line    %d bytes\n", c.cache_line))
    end

    -- Not the core clock on either machine, and the reason differs, so the
    -- sentence does. AArch64 simply has no architectural way to read the
    -- core clock; x86 has one that is not architecturally the core's speed
    -- either, and whose rate the processor often declines to state at all -
    -- which is why the board measures it against the PIT at boot.
    if c.counter_hz and c.counter_hz > 0 then
      out(string.format("  counter       %d MHz  (not the core clock: %s)\n",
                        c.counter_hz // 1000000,
                        c.arch == "x86-64" and "a calibrated TSC"
                                            or "AArch64 cannot read that"))
    end

    local has = {}
    for _, f in ipairs({ "fp", "simd", "aes", "sha1", "sha2", "crc32", "atomics" }) do
      if c[f] then has[#has + 1] = f end
    end

    if #has > 0 then
      out("  features      " .. table.concat(has, " ") .. "\n")
    end
  end

  commands.mem = function()
    local m = ns.read("/Devices/memory")
    if not m then return end
    out(string.format("%d MB of RAM at 0x%x, in %d pages of %d KB\n",
        m.total_mb, m.base, m.pages_total, m.page_size // 1024))
    out(string.format("  %s used, %s free\n",
        fmt_bytes(m.pages_total - m.pages_free, m.page_size),
        fmt_bytes(m.pages_free, m.page_size)))
  end

  commands.ps = function()
    local k = ns.read("/Devices/kernel")
    if not k then return end

    --
    -- **What is running, before how much of the machine is left.**
    --
    -- This printed the pool counts and nothing else, which made it a
    -- summary wearing the name of the command that lists processes. The
    -- numbers were never the hard part to get: `sys.processes` answers
    -- from this shell and always has, and the Processes application has
    -- listed them since it was written. So the prompt had a `kill` with
    -- nowhere to read an id from, and a `ps` that could not tell you what
    -- to kill.
    --
    local rows = sys.processes()

    if rows then
      -- The bands by name. A number here would be five values nobody can
      -- read; `help "sys"` is where the scheduler is explained.
      -- The kernel's names for its bands, which a new band changes.
      local BAND = (sys.scheduler() or {}).band_names or {}

      out(("%-4s %-16s %-8s %6s %8s\n")
          :format("id", "name", "band", "cpu", "caps"))

      for _, r in ipairs(rows) do
        out(("%-4d %-16s %-8s %5d%% %8d%s\n")
            :format(r.id, tostring(r.name or "?"),
                    BAND[r.priority] or tostring(r.priority),
                    tonumber(r.cpu) or 0, tonumber(r.caps) or 0,
                    r.exited and "  (exited)" or ""))
      end

      out("\n")
    end

    out(string.format("threads    %d of %d\n", k.threads, k.threads_max))
    out(string.format("processes  %d of %d\n", k.processes, k.processes_max))
    out(string.format("endpoints  %d of %d\n", k.endpoints, k.endpoints_max))
    out(string.format("spaces     %d of %d\n", k.spaces, k.spaces_max))

    local pct = cpu_usage(k)
    if pct then
      out(string.format("\ncpu        %s %d%% busy since the last look\n",
                        bar(pct, 20), pct))
    else
      out("\ncpu        no reading yet: usage is the difference between two,\n")
      out("           so the first `ps` only starts the clock\n")
    end

    out("\nThe kernel keeps its objects in pools. A pool grows as needed, up to a\n")
    out("limit that depends on this machine's memory. When a pool is full, the\n")
    out("program that asked for more gets an error.\n")
  end

  commands.commands = function()
    local names = {}
    for k in pairs(commands) do names[#names + 1] = k end
    table.sort(names)
    out("  " .. table.concat(names, "  ") .. "\n")
    out("\nThe shell runs anything else as Lua. A leading\n")
    out("slash means a command: /ps runs the command even if `ps`\n")
    out("has a meaning in Lua. A word ending in .lua is a file,\n")
    out("and runs: ./hello.lua, /Home/hello.lua.\n")
    out("`alias` on its own lists the aliases; `alias <name> <command>`\n")
    out("makes one.\n")
  end




  local help = setmetatable({}, {
    __tostring = function() return topics.overview end,
    __call = function(_, what)
      return topics[what or "overview"]
          or ("no help for " .. tostring(what) ..
              "; try shell, fs, gfx, sys or demos")
    end,
  })

  -- What a chunk typed at the prompt can see. `fs` is this process's own
  -- namespace, so what the shell can reach is what the shell was given -
  -- there is no privileged view to hand out.
  commands.help = function(arg)
    out((topics[arg ~= "" and arg or "overview"]
         or ("no help for " .. arg .. "; try shell, fs, gfx, sys, dev or demos\n")))
  end

  env = {
    fs = ns,
    help = help,
    --
    -- One run of text, in a colour. No newline is added, because a run is
    -- not a line: a line in several colours is several of these, and the
    -- console joins them because it appends until a newline arrives.
    --
    --   write("KOSMOS", 0xffcc2222)
    --   write(" ok\n", "good")
    --
    -- A number is 0xAARRGGBB; a name is one of text, dim, good, bad,
    -- accent, tab, ring. Anything else is plain text rather than an error -
    -- a misspelled colour should cost you a colour, not your output.
    --
    write = function(text, colour)
      return write_text(ns, "/Devices/console", tostring(text), colour)
    end,
    print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do
        parts[#parts + 1] = tostring((select(i, ...)))
      end
      out(table.concat(parts, "\t") .. "\n")
    end,
  }
  setmetatable(env, { __index = _G })

  --
  -- **`use` at the prompt, as a program has it** (29 November 2026): a kit
  -- by its name, `use("/Kosmos/Kits/crypto")`, and a Lua library by its
  -- file, loaded into this environment. It hands out nothing the prompt
  -- had not got - a kit is code run in your own process, and a library
  -- reads what this namespace reaches - and it makes a line at the prompt
  -- a script that reaches the system, as the book's examples are written.
  --
  local prompt_loaded = {}

  env.use = function(path)
    local key = tostring(path):lower()

    if prompt_loaded[key] ~= nil then return prompt_loaded[key] end

    local kit = key:match("^/kosmos/kits/([%w_]+)$")

    if kit then
      local value, why = sys.kit(kit)

      if not value then error(("use: %s: %s"):format(path, tostring(why)), 2) end

      prompt_loaded[key] = value
      return value
    end

    local source, err = ns.read(path)

    if type(source) ~= "string" then
      error(("use: %s: %s"):format(path, tostring(err or "no such file")), 2)
    end

    local chunk, why = load(source, "=" .. path, "t", env)

    if not chunk then error(("use: %s"):format(tostring(why)), 2) end

    local value = chunk()

    if value == nil then value = true end

    prompt_loaded[key] = value
    return value
  end

  --------------------------------------------------------------------------
  -- What machine this turned out to be, before what to type at it.
  --
  -- A *program*, run through the same path a typed name goes through,
  -- rather than a block of printing inside the shell. That is the same
  -- argument the autostart below makes and it is worth making twice: there
  -- is one way a program starts, so `neofetch` at the prompt and `neofetch`
  -- at boot are the same thing running with the same authority, and a
  -- banner that wanted a fact the shell does not hold would be refused
  -- exactly as any other program would.
  --
  -- **Wrapped, because a banner may not be able to stop the machine
  -- reaching a prompt.** That is the argument the autostart already makes
  -- about `-fw_cfg opt/kosmos/boot` - a machine you cannot get a prompt on
  -- is a machine you cannot fix from the prompt - and it applies harder
  -- here, since nobody asked for this and it runs on every boot. A failure
  -- is silence and a prompt, never a stop.
  --------------------------------------------------------------------------
  pcall(run_program, "neofetch", "", false)

  out("Kosmos shell.\n")
  out("Type `help` for help, `commands` for what you can type,\n")
  out("or `devices` for the devices in this machine.\n\n")

  --------------------------------------------------------------------------
  -- What the machine was told to start with.
  --
  --   qemu ... -fw_cfg name=opt/kosmos/boot,string=wm
  --
  -- Run through the ordinary command path rather than by a special case,
  -- so `boot=wm` and typing `wm` are the same thing and there is one way a
  -- program starts. Anything in /bin works, with arguments:
  -- `string=wm blocks` opens the desktop with a game on it.
  --
  -- It is a *command line* option and not a setting on disk, because it is
  -- how you decide what this boot is for - and a machine that will not
  -- reach a prompt because of something written in a file is a machine you
  -- cannot fix from the prompt.
  --------------------------------------------------------------------------
  --
  -- **And this command line on the network**, when the machine was told to:
  -- `opt/kosmos/telnetd=23`, which a development stick carries (`roadmap.md`,
  -- remote). In the background and before the desktop, so the Mac can reach
  -- a machine whose screen is the window manager's.
  --
  local telnet_port = sys.boot("opt/kosmos/telnetd")

  if telnet_port and telnet_port ~= "" then
    out("starting telnetd on port " .. telnet_port .. "\n")

    local ok, why = run_program("telnetd", telnet_port, true)

    if not ok then
      out("boot: telnetd: " .. tostring(why) .. "\n")
    end
  end

  -- And over SSH, the same way: `opt/kosmos/sshd=22` (`docs/ssh.md`, S4).
  local ssh_port = sys.boot("opt/kosmos/sshd")

  if ssh_port and ssh_port ~= "" then
    out("starting sshd on port " .. ssh_port .. "\n")

    local ok, why = run_program("sshd", ssh_port, true)

    if not ok then
      out("boot: sshd: " .. tostring(why) .. "\n")
    end
  end

  -- And the chat server: `opt/kosmos/ircd=6697` (`docs/irc.md`, S2).
  local chat_port = sys.boot("opt/kosmos/ircd")

  if chat_port and chat_port ~= "" then
    out("starting ircd on port " .. chat_port .. "\n")

    local ok, why = run_program("ircd", chat_port, true)

    if not ok then
      out("boot: ircd: " .. tostring(why) .. "\n")
    end
  end

  --
  -- **And word that the machine is up**, to whoever the command line names:
  -- `opt/kosmos/ready=192.168.1.38:47700`, which a network boot carries
  -- (`ready.lua`, `tools/netboot.py`). In the background, waiting for the
  -- desktop when this boot is for one.
  --
  local ready_to = sys.boot("opt/kosmos/ready")

  if ready_to and ready_to ~= "" then
    local boot_word = tostring(sys.boot("opt/kosmos/boot") or ""):match("^(%S+)")
    local ok, why = run_program("ready", ready_to .. (boot_word == "wm" and " desktop" or ""),
                                true)

    if not ok then
      out("boot: ready: " .. tostring(why) .. "\n")
    end
  end

  -- **A start from a stick is written down as finished once it is up**, and
  -- a new Kosmos as the one to keep (`docs/selfupdate.md`). After one that
  -- never finished, the next leaves drivers out (`docs/restart.md`).
  if sys.boot("kosmos-boot/place") then
    local boot_word = tostring(sys.boot("opt/kosmos/boot") or ""):match("^(%S+)")

    run_program("system", boot_word == "wm" and "started desktop" or "started", true)
  end

  --
  -- **The VPN that was on, first** (`docs/vpn.md` V6, decision 4): `vpn
  -- boot` brings back the one remembered on - or one whose file says
  -- `OnAtStart` - before anything below can reach the network, and waited
  -- for, since what it asks `wgd` is answered at once and the stack is held
  -- from that answer. Only on a machine that keeps a VPN.
  --
  --
  -- **The keyboard's layout, before anybody types** (`docs/keys.md` K3): the
  -- one chosen in `/Home/Preferences/keyboard`, handed to the console, so
  -- the machine's own prompt types it as the desktop will. A machine where
  -- none was chosen types US, which the console starts with.
  --
  if type(ns.read("/Home/Preferences/keyboard")) == "table" then
    local ok, why = run_program("keyboard", "apply", false)

    if not ok then
      out("boot: keyboard: " .. tostring(why) .. "\n")
    end
  end

  if (ns.list("/Home/Preferences/VPN") or {})[1] then
    local ok, why = run_program("vpn", "boot", false)

    if not ok then
      out("boot: vpn: " .. tostring(why) .. "\n")
    end
  end

  -- What tells a person that a driver was left off (`docs/restart.md` H3).
  if tostring(sys.boot("opt/kosmos/boot") or ""):match("^(%S+)") == "wm" then
    local ok, why = run_program("setaside", "", true)

    if not ok then
      out("boot: setaside: " .. tostring(why) .. "\n")
    end
  end

  -- The time from the network (`docs/timesync.md` T3), in the background:
  -- `timed` waits for an address itself.
  if ns.getattr("/Network") then
    local ok, why = run_program("timed", "", true)

    if not ok then
      out("boot: timed: " .. tostring(why) .. "\n")
    end
  end

  --
  -- **And the sandboxes that start with Kosmos** (`docs/sandboxes.md` S5):
  -- each definition in `/Home/Sandboxes` whose `starts` line says so,
  -- started by `sandbox start` in the background - its image read into its
  -- RAM there, not here, so the boot does not wait for it.
  --
  for _, name in ipairs(ns.list("/Home/Sandboxes") or {}) do
    local text = name ~= "Images" and ns.read("/Home/Sandboxes/" .. name .. "/sandbox.txt")

    if type(text) == "string" and text:match("\nstarts%s+with Kosmos") then
      out("starting the sandbox " .. name .. "\n")

      local ok, why = run_program("sandbox", "start " .. name, true)

      if not ok then
        out("boot: sandbox " .. name .. ": " .. tostring(why) .. "\n")
      end
    end
  end

  --
  -- **And the servers the Servers window marked to start with the machine**
  -- (`/Home/Preferences/servers`, `user/bin/apps/servers.lua`): each by its
  -- program, in the background, before the desktop. The command line is not
  -- started twice when a development stick's option started it above.
  --
  local servers = ns.read("/Home/Preferences/servers")

  if type(servers) == "table" then
    local STARTS = {
      web = function(c)
        return "httpd", ("%d %s"):format(tonumber(c.port) or 80,
                                         quote(tostring(c.folder or "/Home/www")))
      end,
      telnet = function(c) return "telnetd", tostring(tonumber(c.port) or 23) end,
      ssh = function(c)
        return "sshd", tostring(tonumber(c.port) or 22) .. (c.keys_only == true and " keys" or "")
      end,
      chat = function(c) return "ircd", tostring(tonumber(c.port) or 6697) end,
    }

    -- Not the screen's: the window manager starts `vncd` when it starts,
    -- since it is what lends it the desktop (`wm.lua`, `remote`).
    for _, id in ipairs({ "web", "telnet", "ssh", "chat" }) do
      local c = servers[id]

      if type(c) == "table" and c.at_start == true
         and not (id == "telnet" and telnet_port and telnet_port ~= "")
         and not (id == "ssh" and ssh_port and ssh_port ~= "")
         and not (id == "chat" and chat_port and chat_port ~= "") then
        local program, argument = STARTS[id](c)

        out("starting " .. program .. " " .. argument .. "\n")

        local ok, why = run_program(program, argument, true)

        if not ok then
          out("boot: " .. program .. ": " .. tostring(why) .. "\n")
        end
      end
    end

    -- File sharing (`docs/sharing.md` N12c): not a program but `smbd`,
    -- already running and idle, told what to share through its door - the
    -- folders, then the account. Without an address yet it waits, and tries
    -- the port again each second.
    local c = servers.sharing

    if type(c) == "table" and c.at_start == true and type(c.shares) == "table" then
      out("starting file sharing\n")

      -- The machine's one name, as `machinename.lua` has it.
      local machine = ns.read("/Home/Preferences/machine")
      local ok, why = ns.sharing_shares(c.shares)

      if ok then
        ok, why = ns.sharing_start{ account = c.account, hostname = type(machine) == "table" and machine.name
                                               or c.hostname,
                                    port = tonumber(c.port) or 445,
                                    -- `/Home`, and the keyring's file on it,
                                    -- may come after this: waited for.
                                    patient = true }
      end

      if not ok then out("boot: file sharing: " .. tostring(why) .. "\n") end
    end
  end

  --------------------------------------------------------------------------
  -- **The shell** (`docs/shell.md`): the library `user/lib/shell/`, which
  -- a Terminal shares and the host test holds - quoting, variables,
  -- pipes, redirection, globbing, history, completion, scripts. What this
  -- function keeps is what only the machine's prompt has: the commands
  -- that are the machine's, help, and the runner with its capabilities.
  --
  -- This process has no `use`, so the library's files are loaded here,
  -- each once, into an environment that has this namespace as `fs`.
  --------------------------------------------------------------------------
  local shell_libs = {}

  local function shell_use(path)
    local key = path:lower()

    if key == "/kosmos/libraries/files.lua" then return files_door() end

    if shell_libs[key] == nil then
      local source = ns.read(path)
      local chunk, why = nil, source

      if type(source) == "string" then
        chunk, why = load(source, "=" .. path, "t",
                          setmetatable({ fs = ns, use = shell_use }, { __index = _G }))
      end

      if not chunk then error(path .. ": " .. tostring(why), 0) end

      shell_libs[key] = chunk()
    end

    return shell_libs[key]
  end

  shell_pipes = shell_use("/Kosmos/Libraries/shell/pipes.lua")

  --
  -- **A pipeline of programs, side by side** (S7): every stage started,
  -- each with an endpoint of this shell's as its console, and all of them
  -- served at once by `serve_stages`, so `log -f | grep x` shows each line
  -- as it comes. A stage that cannot start stops the ones already started.
  --
  local function run_pipe(stages, how)
    local started = {}

    local function stop_all()
      for _, st in ipairs(started) do
        pcall(sys.kill, st.id)
      end

      for _ in ipairs(started) do sys.wait() end
      for _, st in ipairs(started) do sys.destroy(st.cons) end
    end

    for k, stage in ipairs(stages) do
      local step = { args = stage.how.args, cwd = stage.how.cwd, capture = true,
                     input = (k == 1) and how.input or nil,
                     piped = k > 1 or nil, spawn_only = true }
      local ok_call, ok, why, _, _, id, cons =
        pcall(run_program, stage.argv[1], step.args, true, step)

      if not (ok_call and ok and id and cons) then
        stop_all()
        out("run: " .. tostring(ok_call and why or ok) .. "\n")
        return 1
      end

      started[#started + 1] = { id = id, cons = cons }
    end

    local status, output = serve_stages(started, how.input, how.capture)

    for _, st in ipairs(started) do sys.destroy(st.cons) end

    return status, how.capture and output or nil
  end

  -- The machine's commands, as the library calls them: argv and a context
  -- whose `write` is where the output goes, so `devices > /Home/d.txt`
  -- works. They print through `out`, so `out` points there for the call.
  local function host_command(fn)
    return function(_, ctx)
      local saved = out

      out = function(text) ctx.write(text) end

      local ok, e = pcall(fn, ctx.rest or "")

      out = saved

      if not ok then error(e, 0) end

      return 0
    end
  end

  -- A proxy rather than a copy, so a command `def` makes later is there.
  local host = setmetatable({}, {
    __index = function(_, name)
      local fn = rawget(commands, name)

      return fn and host_command(fn) or nil
    end,
    __pairs = function()
      return function(_, k)
        local name = next(commands, k)

        if name == nil then return nil end

        return name, host_command(commands[name])
      end, nil, nil
    end,
  })

  local shell = shell_use("/Kosmos/Libraries/shell/shell.lua")

  local sh = shell.new{
    fs = ns,
    files = files_door(),
    out = function(text, colour)
      write_text(ns, "/Devices/console", tostring(text), colour)
    end,
    run = function(argv, how)
      local started, ok, why, code, output, id =
        pcall(run_program, argv[1], how.args, how.detach, how)

      -- A launch refused says `run:`, as the prompt always has: it is the
      -- launcher's sentence (an image for another processor, or built for
      -- other protocols), and the suites and Tracker's reader of it,
      -- `launchwhy.lua`, know it by that word.
      if not started then
        out("run: " .. tostring(ok) .. "\n")
        return 1
      end

      if not ok and why ~= nil then out("run: " .. tostring(why) .. "\n") end

      return code or (ok and 0 or 1), output, id
    end,
    run_pipe = run_pipe,
    exists = function(name)
      local path = ns.program(name)

      return path ~= nil and ns.getattr(path) ~= nil
    end,
    programs = function()
      local names = {}

      for _, dir in ipairs({ "/Kosmos/Programs", "/Kosmos/Apps" }) do
        for _, n in ipairs(ns.list(dir) or {}) do
          local stem = tostring(n):match("^(.-)%.lua$")

          if stem then names[#names + 1] = stem end
        end
      end

      return names
    end,
    commands = host,
    raw = { def = true },
    lua = function(src)
      -- `2+2` is not a chunk, it is an expression. Every Lua prompt wraps
      -- the line in `return` first and falls back to the line as written.
      local chunk, err = load("return " .. src, "=stdin", "t", env)

      if not chunk then chunk, err = load(src, "=stdin", "t", env) end

      if not chunk then
        out("error: " .. tostring(err) .. "\n")
        return 1
      end

      local results = table.pack(pcall(chunk))

      if not results[1] then
        out("error: " .. tostring(results[2]) .. "\n")
        return 1
      end

      for i = 2, results.n do
        out(tostring(results[i]) .. (i < results.n and "\t" or "\n"))
      end

      return 0
    end,
    lua_name = shadows_lua,
    lua_var = function(name) return env[name] end,
    read_line = function() return readline() end,
    alive = function(id)
      for _, p in ipairs(sys.processes() or {}) do
        if p.id == id and not p.exited then return true end
      end

      return false
    end,
    wait = function(id)
      while true do
        local got, code = sys.wait()

        if not got or got == id then return code or 0 end
      end
    end,
    home = "/Home",
    cwd = "/",
  }

  sh:start()

  local autostart = sys.boot("opt/kosmos/boot")

  if autostart and autostart ~= "" then
    out("starting " .. autostart .. "\n")

    -- Through the shell, so `boot=wm` and typing `wm` are the same thing
    -- and there is one way a program starts.
    sh:line(autostart, false)
  end

  local function show_prompt()
    for _, run in ipairs((sh:prompt())) do
      write_text(ns, "/Devices/console", run.text, run.colour)
    end
  end

  --
  -- **The line editor, behind a boot word** (`docs/shell.md`, S4 and
  -- decision 1). With `opt/kosmos/lineedit` set, the line is the shell's
  -- own editor's (`lineedit.lua`: the cursor, Control-R, Tab), fed the
  -- console's raw keys (`CON_OP_RAW`) and drawing with `\b`. Without it the
  -- console edits the line as it always has, because the suites type over
  -- the serial line and read the console's echo - and that stays the
  -- default until a gate has run with the editor.
  --
  local lineedit_word = sys.boot and sys.boot("opt/kosmos/lineedit")
  local editor = lineedit_word and lineedit_word ~= "" and lineedit_word ~= "0"
                 and lineedit_word ~= "off" and sh:editor() or nil

  local function edited_line()
    local acts, done = {}, nil

    -- A paste of two lines left the second waiting in the editor.
    if editor:has_pending() then acts, done = editor:feed("") end

    while true do
      for _, act in ipairs(acts) do
        if act[1] == "text" then
          write_text(ns, "/Devices/console", act[2])
        elseif act[1] == "prompt" then
          show_prompt()
        end
      end

      -- Control-D on an empty line is the end of input, and the machine's
      -- prompt has nowhere to end to: it is ignored, as the console's
      -- editor ignores it.
      if done and not done.eof then return done.line end

      local bytes, why = ns.raw_keys("/Devices/console")

      if not bytes then return nil, why end

      acts, done = editor:feed(bytes)
    end
  end

  local function next_line()
    if not editor then return readline() end

    local input, why = edited_line()

    if input ~= nil then return input end

    -- A console that does not know RAW - an image whose Console Kit is
    -- older than this - is said once, and the console's own editing
    -- carries on: a prompt is never lost to a line editor.
    out("kosmos: the line editor cannot read the keys (" .. tostring(why)
        .. "); the console edits the line\n")
    editor = nil
    return readline()
  end

  while true do
    show_prompt()

    local input = next_line()

    if input == nil then return end          -- the console went away

    sh:line(input, true)
    reap()

    if input ~= "" then pcall(sh.save_history, sh) end
  end
end
--------------------------------------------------------------------------

if role == ROLE_SPAWNTEST then
  -- What a process may hand a child, and what it may not.
  --
  -- It reports by exit code rather than by writing, because it deliberately
  -- does not hold the console: the point of the last check is that it cannot
  -- get one. A fixture that needs the console to say why it failed cannot
  -- test not having the console.
  local function check(c, code) if not c then sys.exit(code) end end

  -- A child of its own image, with no capabilities at all. It runs the
  -- selftest, which needs none, and ends.
  local id = sys.spawn(ROLE_SELFTEST, {})
  check(id ~= nil, 10)                      -- spawn failed

  local waited, code = sys.wait()
  check(waited == id, 11)                   -- wait returned the wrong child
  check(code == 0, 12)                      -- the child itself failed

  -- Nothing left to wait for, and saying so beats blocking forever.
  local none = sys.wait()
  check(none == nil, 13)                    -- wait invented a child

  -- And the property worth having: this process does not own the console,
  -- so it cannot give one away. Otherwise any process could promote itself
  -- by spawning a child and asking it to print.
  local promoted = sys.spawn(ROLE_SELFTEST, {}, SPAWN_CONSOLE)
  check(promoted == nil, 14)                -- it handed out a console it lacked

  sys.exit(0)
end

if role == ROLE_INIT then
  sys.name("init")
  --------------------------------------------------------------------------
  -- init.
  --
  -- The kernel used to do this: create the servers, wire up their
  -- capabilities, start them. It is a process now, and the kernel's job ends
  -- at starting this one.
  --
  -- What it can do is bounded by what it holds. It was given the console and
  -- an endpoint for each server it is expected to start, and it passes those
  -- on; it cannot promote a child beyond itself, because a spawn resolves
  -- every capability against the parent's own table and refuses to hand out
  -- a device the parent does not hold.
  --
  -- Supervision is design.md 10's criticality hierarchy in its first form:
  -- init waits, and when a server ends it says so. Restarting one is level 2
  -- and needs somewhere for its state to have lived, which is a decision
  -- design.md deliberately leaves until there is state worth recovering.
  --------------------------------------------------------------------------
  local CONSOLE_EP = 0
  local RAMFS_EP   = 1
  local DEVICES_EP = 2
  local BINFS_EP   = 3

  --
  -- The kernel hands init four endpoints and no more, so the fifth is made
  -- here. That is the right place for it: the kernel's four are the ones it
  -- needs in order to hand the system over, and every server invented after
  -- that is init's business and not the kernel's.
  --
  local LIBFS_EP = sys.endpoint()
  local APPFS_EP = sys.endpoint()
  local DISKFS_EP = sys.endpoint()
  -- The same endpoint for three servers that reach one folder each, by the
  -- badge on it (`DISK_DOOR_*` in `diskproto.h`): the keyring's `/Keyring`,
  -- the map tiles' `/Home/Cache/Maps`, the LLM server's `/Home/Models`.
  local KEYRING_DISK_EP = sys.cap_badge(DISKFS_EP, 1)
  local MAPS_CACHE_DISK_EP = sys.cap_badge(DISKFS_EP, 2)
  local MODELS_DISK_EP = sys.cap_badge(DISKFS_EP, 3)
  local TILES_EP = sys.endpoint()
  -- The window server's manager door (`docs/astra-display.md` D3b-2).
  local WINDOW_EP = sys.endpoint()

  -- **/Discovery** (`docs/sharing.md` N11c): `mdnsd`, what is on the
  -- network by name, for every program, as `/Network` is.
  local MDNS_EP = sys.endpoint()
  -- `/Sandboxes` (`docs/linux.md` L1): its own disk server, on the partition
  -- `opt/kosmos/sandboxes` names, and only on a machine started with one.
  -- Its endpoint is made on every machine, as `/Models`' is below: the
  -- shell's list is positional, and a nil here left a hole once the `ssh`
  -- door came after it (`testing.md` 18.1077). Nothing receives on it
  -- without the word.
  local SANDBOXES_WORD = sys.boot and sys.boot("opt/kosmos/sandboxes")
  local SANDBOXES_EP = sys.endpoint()
  -- `/Models` (`docs/xavier.md`, *Where the models live*): the same, on the
  -- partition `opt/kosmos/models` names. Its endpoint is made on every
  -- machine, since the shell's list is positional and only its last may be
  -- missing; nothing receives on it, and nothing is handed it, without the
  -- word.
  local MODELS_WORD = sys.boot and sys.boot("opt/kosmos/models")
  local MODELS_EP = sys.endpoint()
  local KEYRING_SMB_EP = sys.endpoint()
  local KEYRING_MANAGE_EP = sys.endpoint()
  local KEYRING_MAIL_EP = sys.endpoint()     -- the keyring's `mail` door (`mail.md` M0)
  -- The keyring's `sharing` door, smbd's (`docs/sharing.md` N12c), and
  -- smbd's own door, through which it is started and told what to share.
  local KEYRING_SHARING_EP = sys.endpoint()
  local SMBD_EP = sys.endpoint()
  -- The keyring's `vpn` door, wgd's (`docs/vpn.md` V4): a WireGuard
  -- interface's private key, kept sealed beside every other secret.
  local KEYRING_VPN_EP = sys.endpoint()
  -- The keyring's `lock` and `login` doors (`docs/login.md`, L2): the
  -- password that seals it, and a remote login's check of that password.
  -- The shell holds both always: `lock` to hand to the window manager for
  -- the lock screen (L3), `login` to `telnetd` (L5), directly or through
  -- the window manager, and both to `locktest` in the suite's mode.
  local KEYRING_LOCK_EP = sys.endpoint()
  local KEYRING_LOGIN_EP = sys.endpoint()
  local LOCK_TEST_EP = KEYRING_LOCK_EP
  local LOGIN_TEST_EP = KEYRING_LOGIN_EP
  -- The keyring's `ssh` door (`docs/ssh.md` S3): this machine's SSH host
  -- key, which signs and never leaves, and the keys let in. Held by the
  -- shell to pass on to `sshd`, `ssh-keys` and the window manager.
  -- And `client`, the `sshclient` door (`docs/sshclient.md` T4): passwords
  -- of kind SSH, and this computer's own key, which signs a sign-in and
  -- never leaves; to a program that declares `needs sshclient`, Remote
  -- Terminal and `ssh`. One table, since this chunk is at Lua's limit of
  -- 200 locals - and Chat's `irc` door in it for the same reason
  -- (`docs/irc.md` C2): passwords of kind IRC, to a program that declares
  -- `needs keyring-irc`, `chatd`.
  -- And Wi-Fi's `wifi` door (`docs/wifi.md` W9a): the networks remembered,
  -- to a program that declares `needs keyring-wifi` - Network, the Deskbar
  -- and quick settings - and to `wifid` for W9b.
  local KEYRING_SSH = { host = sys.endpoint(), client = sys.endpoint(), irc = sys.endpoint(),
                        wifi = sys.endpoint(),
                        -- Xavier's `models` door (`docs/xavierclient.md` L3).
                        models = sys.endpoint(),
                        -- The firewall's two doors, here for the locals' sake:
                        -- the stack's, `firewalld`'s alone, and its own.
                        fw_stack = sys.endpoint(), firewall = sys.endpoint(),
                        update = sys.endpoint(),
                        -- What each program was allowed (`docs/security.md` D7).
                        permits = sys.endpoint() }
  KEYRING_SSH.permits_ask = sys.cap_badge(KEYRING_SSH.permits, 1)
  KEYRING_SSH.permits_manage = sys.cap_badge(KEYRING_SSH.permits, 2)
  KEYRING_SSH.answers = sys.cap_badge(DISKFS_EP, 5)
  -- `wgd`'s own door, `/Network/VPN`.
  local VPN_EP = sys.endpoint()

  --
  -- **`/Services`, init's own door** (`docs/restart.md`, step 3): every
  -- server and driver listed, stopped, started and restarted, asked by
  -- `service`. init receives on it for ever once the system is up, and
  -- each child's end is pulsed to it, so one receive hears both.
  --
  local SERVICES_EP = sys.endpoint()
  local AUDIO_EP = sys.endpoint()
  local NET_EP = sys.endpoint()
  -- The stack's second door, `tun0`'s (`docs/vpn.md` V4).
  local NET_TUN_EP = sys.endpoint()
  local BLOCKS_EP = sys.endpoint()
  local BLOCKS_WRITE_EP = sys.endpoint()
  -- `/Devices/disks`: the SATA disks' blocks, from the SATA driver, in
  -- `/Devices/blocks`' protocol - read only, and to every program
  -- (`roadmap.md`, *SATA*, A2).
  local DISKS_EP = sys.endpoint()
  -- And the SATA disks' write endpoint, for the disk servers alone, as
  -- `BLOCKS_WRITE_EP` is the sticks' (A3).
  local DISKS_WRITE_EP = sys.endpoint()

  --
  -- **Frames, between the USB driver and the network stack** (`usb.md` 7d).
  --
  -- Both ends are given it: the stack calls, the driver answers. What
  -- crosses on it is control only - attach, send, info - and the frames
  -- themselves live in a region the stack makes and hands over
  -- (`ethring.h`), which is `CLAUDE.md`'s rule about a stream.
  --
  -- The driver is given it even on a machine with no USB controller,
  -- because the stack asks whether there is an adapter either way and a
  -- question nobody can answer is a stack that never starts.
  --
  local FRAMES_EP = sys.endpoint()

  --
  -- And a second, for the Intel Ethernet driver (`roadmap.md` 5zd-f). One
  -- endpoint each rather than one between them: two servers receiving on one
  -- endpoint is a race about which of them answers, and the stack asks each
  -- in turn and takes the first with a card.
  --
  local PCI_FRAMES_EP = sys.endpoint()
  local DRIVES_EP = sys.endpoint()
  local NTFS_EP = sys.endpoint()            -- the NTFS server's, given to /Drives once it runs
  local BACKLIGHT_EP = sys.endpoint()
  local GPU_EP = sys.endpoint()             -- /Devices/gpu: the GPU's driver
  local USB_EP = sys.endpoint()             -- /Devices/usb: the USB driver's list of devices

  --
  -- **`/Devices/camera`**, answered by the USB driver (`usb.md` §11 8d). Handed
  -- down only to a program that declares `kosmos: needs camera` - and to
  -- the desktop, which declares it so it can pass it on - because a camera
  -- is a thing a program should have to say it wants: what a program was
  -- not handed it cannot reach.
  --
  local CAMERA_EP = sys.endpoint()

  --
  -- **`/Devices/midi`**, answered by the same driver (`usb.md` §12), and
  -- handed down the same way: only to a program that declares `kosmos: needs
  -- midi`, and to the desktop so it can pass it on.
  --
  local MIDI_EP = sys.endpoint()

  --
  -- **Bluetooth** (`bluetooth.md` B2): the USB driver's HCI door, which the
  -- host stack asks through, and the stack's own endpoint - `/Devices/
  -- bluetooth` from B4 - which the driver is given too, so it can pulse the
  -- stack that an adapter arrived or a packet came, and never wait on it.
  --
  local HCI_EP = sys.endpoint()
  local BLUETOOTH_EP = sys.endpoint()

  --
  -- **The radios.** Wi-Fi (`docs/wifi.md`): the station's door,
  -- `/Devices/wifi`, and the wire it offers the network stack, last of the
  -- wires so a cable that carries anything is taken first. And Bluetooth's
  -- keyring door (`docs/bluetooth.md` B7): a paired device's link key,
  -- kept sealed beside every other secret, for the Bluetooth stack alone.
  --
  -- And a real radio's door in the USB driver (`wifiring.h`, W7): the
  -- station hands its ring over through it once, and kicks it after; the
  -- driver pulses the station's door back. With `opt/kosmos/wifi=usb`
  -- the radio's data frames are the driver's, on `FRAMES_EP`, so the
  -- station offers the stack no wire of its own.
  --
  -- One table, since this chunk is at Lua's limit of 200 locals.
  local RADIO = { wifi = wifi_radio(),
                  wifi_door = sys.endpoint(), wifi_frames = sys.endpoint(),
                  wifi_radio = sys.endpoint(), bt_keys = sys.endpoint() }

  --
  -- **`/Notifications`** (`roadmap.md`, *Notifications*): what applications
  -- have said, kept in order with who said it. Mounted for everybody, as
  -- `/Devices/audio` is and for its reason - any program may have something
  -- to say, and what the person allows is decided where it is shown.
  --
  local NOTIFY_EP = sys.endpoint()

  --
  -- **smbfs**, the SMB client (`docs/sharing.md`, step N2): asked through
  -- `/Network`, whose mount carries its capability beside the stack's -
  -- what the stack is asked and what a share is asked never overlap.
  --
  local SMBFS_EP = sys.endpoint()

  if not LIBFS_EP or not APPFS_EP then
    line("init: no endpoint for the library store or the app registry")
    sys.exit(1)
  end

  -- **A failed spawn says which one and why.**
  --
  -- These used to be `if not x then sys.exit(1) end`, and the system would
  -- die at boot in complete silence: no banner, no prompt, no message, with
  -- the kernel's own output looking perfectly healthy above it. That cost a
  -- debugging session the first time a spawn started being refused. init
  -- holds the console at this point precisely so it can say things, and the
  -- one moment it most needs to is when it cannot build the system.
  -- Which child is which, so a death can be named rather than numbered.
  local names = {}

  --
  -- **How each one was started, kept, so one that dies can be started
  -- again** (`docs/restart.md`, step 2). `again` starts it once more on the
  -- same endpoints, with the same authority; `back` says it has been made to
  -- survive that - its clients carry on with a fresh one - and only those
  -- are restarted. The rest are kept too, for `service` to list.
  --
  local kept, services = {}, {}

  -- The endpoints given out to be served, by capability: what `init` asks
  -- after to learn whether a server is still there.
  local watchdog = { serve = sys.serve, serving = {}, left_off = 0 }

  -- What the desktop can do without, by role: left out of the start after
  -- one that did not finish.
  watchdog.WITHOUT = sys.boot("kosmos-boot/start") == "careful"
                     and { [ROLE_AUDIO] = "audio", [ROLE_BLUETOOTH] = "bluetooth", [40] = "wifid",
                           [41] = "iwx", [ROLE_BACKLIGHT] = "backlight", [ROLE_INTELGPU] = "intelgpu" }
                     or {}

  function sys.serve(endpoint)
    local cap, err = watchdog.serve(endpoint)

    if cap then watchdog.serving[cap] = endpoint end
    return cap, err
  end

  local function keep(id, what, again, back, caps)
    local doors = {}

    for _, cap in ipairs(caps or {}) do doors[#doors + 1] = watchdog.serving[cap] end

    local k = { what = what, again = again, back = back or false, deaths = {},
                doors = doors, before = 0,
                id = id, started = sys.ticks(), total = 0,
                stopped = false, gave_up = false }

    if id then names[id], kept[id] = what, k end
    services[#services + 1] = k
    return k
  end

  local function spawned(what, role, caps, flags, back)
    if watchdog.WITHOUT[role] then
      local k = keep(nil, what, function() return sys.spawn(role, caps, flags) end, back, caps)

      k.name, k.left_out, k.gave_up = watchdog.WITHOUT[role], true, true
      watchdog.left_off = watchdog.left_off + 1
      for _, door in ipairs(k.doors) do sys.server_left(door, true) end
      line("init: leaving out " .. what .. ", since the last start did not finish")
      return
    end

    local id, err = sys.spawn(role, caps, flags)

    if id then
      keep(id, what, function() return sys.spawn(role, caps, flags) end, back, caps)
    end

    return id, err
  end

  local function start(what, role, caps, flags, back)
    local id, err = spawned(what, role, caps, flags, back)

    if err then
      line("init: could not start " .. what .. ": " .. tostring(err))
      sys.exit(1)
    end

    return id
  end

  local console = start("the console server", ROLE_CONSOLE,
                        { sys.serve(CONSOLE_EP) }, SPAWN_CONSOLE)
  local ramfs   = start("the ramfs", ROLE_RAMFS, { sys.serve(RAMFS_EP) })
  local devices = start("the device server", ROLE_DEVICES, { sys.serve(DEVICES_EP) })
  -- The two stores come back: they serve the image's own files and hold
  -- nothing a client could lose (`docs/restart.md`, step 4).
  local binfs   = start("the program store", ROLE_BINFS, { sys.serve(BINFS_EP) }, 0, true)
  local libfs   = start("the library store", ROLE_LIBFS, { sys.serve(LIBFS_EP) }, 0, true)
  local appfs   = start("the app registry", ROLE_APPFS, { sys.serve(APPFS_EP) })

  -- The disk, to one process and no other.
  --
  -- The grant is asked for only when there is something to grant. A machine
  -- with no drive is a supported way to run - it is how every display test
  -- runs - and the first version of this asked unconditionally, so the
  -- spawn was refused, `start` did what it is supposed to do about a server
  -- that will not start, and the whole system died at boot on any machine
  -- without a disk.
  --
  -- The server itself starts either way and answers "there is no disk",
  -- which is what keeps this from being two boot paths: what differs is one
  -- flag, not whether a process exists.
  --
  -- And the USB driver's two block endpoints (USB step 5e): `/Devices/blocks`, to
  -- find a stick's Kosmos partition, and the write endpoint, which nothing
  -- else is given - so `/Home` on a stick is this process's to write and
  -- nobody else's, as the kernel's disk is.
  --
  --
  -- And the devices endpoint, for the clock and nothing else it uses: a
  -- file's time is a date now (`roadmap.md` 6za step b), and a server
  -- reaches what it is handed.
  --
  -- The console's endpoint too, since the disk server is C (`diskfs.c`): a
  -- journal replayed and a blank disk formatted are said in the log, where
  -- the Lua one had no console and its `print` went nowhere.
  local diskfs  = start("the disk server", ROLE_DISKFS,
                        -- The SATA disks' two endpoints beside the sticks'
                        -- (A3), so `/Home` can be a partition on either.
                        { sys.serve(DISKFS_EP), BLOCKS_EP, BLOCKS_WRITE_EP, DISKS_EP,
                          DISKS_WRITE_EP, DEVICES_EP, CONSOLE_EP },
                        sys.disk() and SPAWN_DISK or 0)

  --
  -- **`/Sandboxes`, guests' disks on a drive of their own** (`docs/linux.md`
  -- L1; Diego, 14 October 2026: "what if instead /home we crate a new
  -- /Sandboxes drive", "that pollutes the home?"). The same disk server in
  -- a second process, on the stick's partition `opt/kosmos/sandboxes` names,
  -- so a guest that fills its disk fills its own drive and never `/Home`.
  -- No disk grant: it is a stick's partition or nothing, and the kernel's
  -- disk is `/Home`'s.
  --
  if SANDBOXES_WORD then
    start("the sandboxes drive", ROLE_SANDBOXFS,
          { sys.serve(SANDBOXES_EP), BLOCKS_EP, BLOCKS_WRITE_EP, DISKS_EP, DISKS_WRITE_EP,
            DEVICES_EP, CONSOLE_EP }, 0)
  end

  --
  -- **`/Models`, language models on a drive of their own** (`docs/xavier.md`,
  -- *Where the models live*; Diego, 8 November 2026, after `/Home`'s 2 GB
  -- met phi-2's 1.5): the same server a third time, so a model of gigabytes
  -- fills its own partition and never `/Home`.
  --
  if MODELS_WORD then
    start("the models drive", ROLE_MODELSFS,
          { sys.serve(MODELS_EP), BLOCKS_EP, BLOCKS_WRITE_EP, DISKS_EP, DISKS_WRITE_EP,
            DEVICES_EP, CONSOLE_EP }, 0)
  end

  --
  -- The sound device goes here and nowhere else.
  --
  -- Same shape as the disk, and the same conditional: the grant is asked
  -- for only when there is something to grant, because a machine with no
  -- sound card is a supported way to run and asking anyway would fail the
  -- spawn. The server starts either way and answers "this machine has no
  -- sound device", so there is one boot path rather than two.
  --
  -- One owner is the whole design and not a simplification. If every
  -- program could write to the device the last writer would win, and per-
  -- application volume would have nothing to be a volume *of*.
  --
  --
  -- **And the ring a USB speaker's sound goes through** (`usbaudioring.h`,
  -- `docs/usbaudio.md` U3): nine pages, made here once and handed to the
  -- audio server, which writes the mix into it, and to the USB driver,
  -- which feeds the speaker from it. Nobody else is given it, so no other
  -- program can play into a speaker past the mixer or pose as one.
  --
  local USB_AUDIO_REGION = sys.memory(9)

  if not USB_AUDIO_REGION then line("init: no ring for a USB speaker") end

  --
  -- **And a page that outlives it** (`audioproto.h`, `struct audio_kept`,
  -- `docs/restart.md` step 4): its numbering, the master and the output
  -- chosen, and every stream's fader, so a server started again after a
  -- death gives each client back its stream when it opens its ring again.
  -- Third, after the USB ring - and only with it, since a missing second
  -- would make this the second.
  --
  local AUDIO_KEPT = USB_AUDIO_REGION and sys.memory(1) or nil

  --
  -- **And the media clock's page** (`audioproto.h`, `struct audio_clock`;
  -- `docs/mediagraph.md` G1), held here for the same reason: media time
  -- carries on across a restart rather than starting again at nought under
  -- every program reading it. Fourth, and only with the third.
  --
  local AUDIO_CLOCK = AUDIO_KEPT and sys.memory(1) or nil
  local audio = start("the audio server", ROLE_AUDIO,
                      { sys.serve(AUDIO_EP), USB_AUDIO_REGION, AUDIO_KEPT, AUDIO_CLOCK },
                      SPAWN_AUDIO_BAND | (may_pass_audio() and SPAWN_AUDIO or 0),
                      true)

  --
  -- And the network stack, on exactly the same terms.
  --
  -- One owner, for a stronger reason than sound's: a process that can put a
  -- raw frame on the wire can claim any address on the network and read
  -- every frame that reaches the machine. So this is the disk's grant
  -- pointed outwards, and it goes to one process.
  --
  -- Guarded like the disk and the screen, because the kernel refuses a flag
  -- this process does not hold and a machine with no card is a supported way
  -- to run. The server starts either way and answers "there is no card",
  -- which is what makes `ping` say something useful rather than not start.
  --
  --
  -- The USB host controllers: a driver with device authority and the
  -- console's endpoint to report through. On a machine with none it asks, is
  -- told so, and exits without a word.
  --
  -- **Before the network stack**, since 22 September, because the stack asks
  -- this driver whether there is an Ethernet adapter and a call waits for
  -- whoever receives it (`usb.md` 7d). `usb_driver` is whether it started at
  -- all, and the stack is given `FRAMES_EP` only when it did.
  --
  -- It is given the block endpoint it serves (USB step 5d) - a stick's
  -- blocks, to whoever is given `/Devices/blocks` - and the write endpoint, which
  -- only the disk server is given as well (USB step 5e): the right to write
  -- to a stick is holding it.
  --
  --
  -- **The Intel Ethernet controller**, where the machine has one: a driver
  -- with device authority and the console's endpoint to report through, the
  -- same shape the USB driver has and for the same reasons (`drivers.md`).
  -- On a machine with no such card it asks, is told so, and answers the
  -- stack that there is none.
  --
  --
  -- **A SATA controller's driver** (`roadmap.md`, *SATA (AHCI)*): device
  -- authority and the console, as the Ethernet card's, and `/Devices/disks`
  -- to serve. It finds the disks behind the controller, reads what they are
  -- and whether they hold a GPT, says so, and serves their blocks - read
  -- only: it is given no endpoint that writes (A2). On a machine without
  -- one it answers that there are no disks.
  --
  do
    local _, err = spawned("the SATA driver", ROLE_AHCI, { CONSOLE_EP, sys.serve(DISKS_EP), sys.serve(DISKS_WRITE_EP) }, SPAWN_DEVICES)

    if err then line("init: no SATA driver: " .. tostring(err)) end
  end

  -- **A guest, entered and left, when the boot line asks**
  -- (`opt/kosmos/vmtest`; `docs/sandboxes.md`, X1): the kernel's VT-x is
  -- proved on a real PC or not at all, since QEMU's TCG does not emulate
  -- it, so a machine booted from the network can be told to try and says
  -- what happened on its console, which `log` shows.
  --
  if sys.boot("opt/kosmos/vmtest") then
    local _, err = sys.spawn(ROLE_VMTEST, { CONSOLE_EP })

    if err then line("init: no vmtest: " .. tostring(err)) end
  end

  local ether_driver = false

  -- **It comes back** (`docs/restart.md`, step 4): started again on the
  -- same endpoint, it resets the card as it did at boot, and the stack -
  -- told "no ring" by its first SEND, or by the look it takes once a
  -- second - attaches to it again. The address and the connections are the
  -- stack's, so they outlive the driver.
  do
    local _, err = spawned("the Intel Ethernet driver", ROLE_E1000, { CONSOLE_EP, sys.serve(PCI_FRAMES_EP) },
                             SPAWN_DEVICES, true)

    if err then
      line("init: no Intel Ethernet driver: " .. tostring(err))
    else
      ether_driver = true
    end
  end

  --
  -- **An Intel Wi-Fi radio** (`docs/wifi.md` W8): the T14's AX201. Gone at
  -- once on a machine without one; with one, W8b brings it as far as its
  -- firmware saying it is alive, in `log iwx`. Where `wifi_radio` found an
  -- Intel card it is handed a door of its own the station attaches to,
  -- `/Devices/wifi` (W8e) and a wire the network stack takes (W8f4). The
  -- USB driver is handed the station's doors unless the word was `intel`,
  -- and the station uses whichever radio is ready first.
  --
  RADIO.usb = RADIO.wifi and RADIO.wifi:find("usb") and true
  RADIO.iwx_radio = RADIO.wifi and RADIO.wifi:find("intel") and sys.endpoint() or nil
  RADIO.usb_radio = RADIO.usb and RADIO.wifi_radio or sys.endpoint()
  RADIO.usb_door = RADIO.usb and RADIO.wifi_door or sys.endpoint()
  RADIO.iwx_frames = RADIO.iwx_radio and sys.endpoint() or nil
  if not RADIO.iwx_radio then watchdog.WITHOUT[41] = nil end
  do
    local _, err = spawned("the Intel Wi-Fi driver", 41, -- ROLE_IWX in main.c
                           RADIO.iwx_radio
                             and { CONSOLE_EP, sys.serve(RADIO.iwx_radio), RADIO.wifi_door,
                                   sys.serve(RADIO.iwx_frames) }
                             or { CONSOLE_EP }, SPAWN_DEVICES, true)

    if err then line("init: no Intel Wi-Fi driver: " .. tostring(err)) end
  end

  local usb_driver = false

  --
  -- **The game controllers' page** (`padring.h`, `docs/flight.md` F7): the
  -- USB driver writes each pad's latest state into it, and the window
  -- manager reads it - handed a capability that may only read - for the
  -- focused window. Nobody else is given it. `opt/kosmos/pad=test` hands
  -- the writable one to the shell as well, for `padtest` alone, so a suite
  -- on a machine with no pad to plug in can move the sticks.
  --
  local PAD_REGION = sys.memory(1)
  local PAD_READ = PAD_REGION and sys.memory_readonly(PAD_REGION)
  local PAD_TEST = sys.boot("opt/kosmos/pad") == "test" and PAD_REGION or PAD_READ

  if not PAD_READ then line("init: no page for the game controllers") end

  do
    local _, err = spawned("the USB driver", ROLE_XHCI,
                             { CONSOLE_EP, sys.serve(BLOCKS_EP), sys.serve(BLOCKS_WRITE_EP),
                               sys.serve(FRAMES_EP), sys.serve(CAMERA_EP), sys.serve(MIDI_EP), NOTIFY_EP, sys.serve(USB_EP),
                               sys.serve(HCI_EP), BLUETOOTH_EP, PAD_REGION,
                               AUDIO_EP, USB_AUDIO_REGION,
                               sys.serve(RADIO.usb_radio), RADIO.usb_door },
                             SPAWN_DEVICES)

    if err then
      line("init: no USB driver: " .. tostring(err))
    else
      usb_driver = true
    end
  end

  --
  -- **The Bluetooth host stack**, after the driver that carries its
  -- packets, and only with one: its first act is a call to `HCI_EP`, which
  -- would wait for ever on a door nobody receives on. It touches no
  -- hardware, so it is not given the devices - only `SPAWN_INPUT` (512),
  -- for a keyboard's keys and a mouse's movement (`bluetooth.md` B5). A
  -- literal: this chunk is at Lua's limit of 200 locals. It comes back
  -- when it dies: what it knew that matters, the link keys, is in the
  -- keyring, and its clients ask the door again (B7).
  --
  if usb_driver then
    local _, err = spawned("the Bluetooth stack", ROLE_BLUETOOTH, { CONSOLE_EP, sys.serve(BLUETOOTH_EP), HCI_EP,
                                                                RADIO.bt_keys },
                           512, true)

    if err then line("init: no Bluetooth stack: " .. tostring(err)) end
  end

  --
  -- **The Wi-Fi station**: `simulated` gives it wifisim's radio in its own
  -- process; otherwise it is handed the USB driver's door for a Realtek
  -- dongle (W7) and the Intel driver's, as `wifi_radio` chose. Only `SPAWN_WIRE` (1024), to wake the stack for a
  -- frame in its ring. And the keyring's `wifi` door, to join a remembered
  -- network by itself (W9b).
  --
  if RADIO.wifi then
    local _, err = spawned("the Wi-Fi station", 40, -- ROLE_WIFI in main.c
                           { CONSOLE_EP, sys.serve(RADIO.wifi_door), sys.serve(RADIO.wifi_frames),
                             RADIO.usb and RADIO.wifi_radio or RADIO.iwx_radio or RADIO.wifi_radio,
                             KEYRING_SSH.wifi, sys.memory(1), RADIO.usb and RADIO.iwx_radio or nil }, 1024, true)

    if err then line("init: no Wi-Fi station: " .. tostring(err)); RADIO.wifi = nil end
  end

  --
  -- **`FRAMES_EP` only when a USB driver was started**, which is what makes
  -- the stack's attach safe: a call waits for whoever receives it, so a
  -- capability to an endpoint nobody will ever receive on is a stack that
  -- hangs on its first attempt. The driver is spawned above this line for
  -- the same reason.
  --
  --
  -- **`SPAWN_NET` whether or not the kernel found a card**, since 22
  -- September. The grant says *who holds the network*, and the kernel's part
  -- in it is that there is one such process; whether this machine has a card
  -- the kernel can see is a different question that `sys.net` answers for
  -- itself. A machine whose network arrives on a USB Ethernet adapter has no
  -- card here and one stack all the same - and it needs the flag, because
  -- that is how the kernel finds the stack to wake when a frame arrives
  -- (`process_wake_net`, `usb.md` 7d). Without it a ping over the adapter
  -- came back in the stack's own receive deadline, 104 ms, rather than the
  -- network's.
  --
  -- **`may_pass_net` still gates an application's**, further down: a program
  -- that declares `needs network` on a machine with no card gets nothing,
  -- which keeps the stack the only holder exactly where it matters.
  --
  --
  -- **The card on the bus before the adapter in a socket.** A machine may
  -- have both, and a socket is the one somebody may want for something else.
  --
  --
  -- The console second, whatever wires follow: the stack says in the log
  -- what DHCP gave it (`net_server`'s second argument).
  --
  -- And the tunnel's door third (`docs/vpn.md` V4): `tun0`'s operations,
  -- taken through it alone, handed to `wgd` and to the shell to pass on to
  -- a program the image serves that declares `kosmos: needs tunnel`.
  --
  -- And fourth the page init keeps for it (`struct net_kept`): how many
  -- stacks there have been, so one started again hands out no handle an
  -- earlier one did (`docs/restart.md`, step 4).
  -- (In the list rather than a local of its own: this chunk is at Lua's
  -- limit of 200 locals.)
  local wires = { sys.serve(NET_EP), CONSOLE_EP, sys.serve(NET_TUN_EP), sys.memory(1), sys.serve(KEYRING_SSH.fw_stack) }

  if ether_driver then wires[#wires + 1] = PCI_FRAMES_EP end
  if usb_driver then wires[#wires + 1] = FRAMES_EP end
  -- The radio last: wired is preferred, and the first wire present wins.
  -- wifisim's, or the Intel radio's; a USB radio is the USB driver's, on
  -- `FRAMES_EP`.
  if RADIO.wifi == "simulated" then wires[#wires + 1] = RADIO.wifi_frames end
  if RADIO.iwx_frames then wires[#wires + 1] = RADIO.iwx_frames end

  local net = start("the network stack", ROLE_NET, wires, SPAWN_NET, true)

  --
  -- **The SMB client** (`docs/sharing.md` step N2), after the stack it
  -- connects through: its own endpoint, the stack's as a client of it, and
  -- the console's. Idle until somebody connects to a share; a machine with
  -- no network has it all the same and it answers "not answering", which
  -- keeps one boot path.
  --
  --
  -- **The keyring** (`docs/keyring.md`, K4), after the disk it keeps its
  -- file on and before the SMB client that will ask it (K5): its two doors -
  -- `smb`, for smbfs, and `manage`, which goes to the shell to be passed on
  -- by the rule in `keyring_grant` - the disk server's second door, which
  -- reaches `/Keyring` alone, the devices server for the date, and the
  -- console.
  --
  start("the keyring", ROLE_KEYRING, { sys.serve(KEYRING_SMB_EP), sys.serve(KEYRING_MANAGE_EP),
                                       KEYRING_DISK_EP, DEVICES_EP, CONSOLE_EP,
                                       sys.serve(KEYRING_MAIL_EP), sys.serve(KEYRING_SHARING_EP),
                                       sys.serve(KEYRING_VPN_EP), sys.serve(KEYRING_LOCK_EP),
                                       sys.serve(KEYRING_LOGIN_EP), sys.serve(KEYRING_SSH.host),
                                       sys.serve(RADIO.bt_keys), sys.serve(KEYRING_SSH.client),
                                       sys.serve(KEYRING_SSH.irc), sys.serve(KEYRING_SSH.wifi),
                                       KEYRING_SSH.firewall, sys.serve(KEYRING_SSH.models) })

  --
  -- And the keyring's `smb` door, the one that answers passwords (K5): a
  -- share signed into with Remember is kept there, and one remembered signs
  -- in from it - at start too, for the shares that ask to.
  start("the SMB client", ROLE_SMBFS, { sys.serve(SMBFS_EP), NET_EP, CONSOLE_EP,
                                        KEYRING_SMB_EP })

  --
  -- **The map's tiles** (`docs/maps.md` M6d), after the network stack it
  -- fetches through and the disk server whose third door reaches its cache,
  -- `/Home/Cache/Maps`, and nothing else. Idle until a map asks.
  --
  start("the map's tiles", ROLE_TILES, { sys.serve(TILES_EP), NET_EP, MAPS_CACHE_DISK_EP,
                                         CONSOLE_EP })

  --
  -- **The LLM server** (`docs/xavier.md` X3): one language model in memory
  -- for every application that asks, named `/Running/llm`, and reading
  -- `/Home/Models` through the disk server's fourth door and nothing else.
  -- Idle, and holding nothing, until something asks it to load a model.
  --
  -- And `/Models` fourth, where the machine has the drive: then the models
  -- are read from there, and from `/Home/Models` where it has not.
  --
  -- And the GPU's driver third (`xavier.md` X7), which answers that there
  -- is no GPU on a machine without one - so it is always there to ask.
  --
  -- (The LLM server is started after the network's address, below: its
  -- image is looked for on the disk, as the address's settings are.)
  --

  --
  -- **The window server** (`docs/astra-display.md` D3b-2; Diego, 10 October:
  -- started by init at boot), with the screen and the console's endpoint.
  -- It outlives any window manager; the one that may describe the desktop
  -- to it is the one the shell lends its door to (`windowserver_grant`).
  --
  -- **Only where there is a screen, and not through `start`**: a machine
  -- with no display is a supported way to run, and asking to hand it a
  -- screen it does not have was refused - and `start` ends init when a
  -- spawn fails, which stopped every headless machine at boot. A window
  -- server that cannot start is a line in the log, as the power button is.
  --
  -- **mdnsd** (`docs/sharing.md` N11c), after the network stack it binds
  -- its port through; on a machine with no card it answers that there is
  -- no network, and asks nothing.
  --
  -- **It comes back** (`docs/restart.md`, step 4): the page below, which
  -- init holds and `mdnsd` writes what it publishes in, outlives it, so an
  -- `mdnsd` started again announces `smbd`'s sharing again without `smbd`
  -- being told; and the stack lets the port go to it, its last self being
  -- gone. What windows browse they ask for again on their own clock.
  local MDNS_KEPT = sys.memory(1)
  start("the discovery server", ROLE_MDNSD, { sys.serve(MDNS_EP), NET_EP, CONSOLE_EP, MDNS_KEPT },
        0, true)
  -- **/Network/VPN** (`docs/vpn.md` V4): `wgd`, WireGuard. It holds the
  -- stack's tunnel door, which nothing else in the system does but `tun`
  -- at the prompt, and the keyring's `vpn` door, which nothing else does.
  -- Idle until it is asked to connect.
  --
  -- Its seventh capability is the page the VPN that is on is kept in
  -- (`struct vpn_kept`), which init holds while `wgd` and the stack come
  -- and go (`docs/restart.md`, step 4).
  local VPN_KEPT = sys.memory(1)
  start("the VPN", ROLE_WGD, { sys.serve(VPN_EP), NET_EP, NET_TUN_EP, CONSOLE_EP,
                               KEYRING_VPN_EP, DEVICES_EP, VPN_KEPT }, 0, true)

  -- **/Network/Firewall** (`docs/firewall.md` F2): who may reach this
  -- machine. Nothing comes in until it has sent the stack its rules.
  start("the firewall", 42, { -- ROLE_FIREWALL in main.c
    sys.serve(KEYRING_SSH.firewall), KEYRING_SSH.fw_stack, DISKFS_EP, DEVICES_EP, CONSOLE_EP, NOTIFY_EP,
  }, 0, true)

  -- **permitd** (`docs/security.md` D7): what a person allowed each program on
  -- the disk, kept in `/Permissions` through the disk server's fourth door.
  start("the permissions", 44, { -- ROLE_PERMITS in main.c
    sys.serve(KEYRING_SSH.permits), sys.cap_badge(DISKFS_EP, 4), DISKFS_EP, CONSOLE_EP, DEVICES_EP,
  }, 0, true)

  -- **smbd** (`docs/sharing.md` N12c), at every boot and idle: it opens no
  -- port until its own door, lent to the Servers window and `sharing`
  -- alone, says START - with the shares they set and the account whose NT
  -- hash it keeps through the keyring's `sharing` door - and `mdnsd`'s,
  -- to say on the network that this machine shares (N13).
  start("the file sharing server", ROLE_SMBD, { NET_EP, CONSOLE_EP, DISKFS_EP,
                                                sys.serve(SMBD_EP), KEYRING_SHARING_EP, MDNS_EP,
                                                KEYRING_SSH.firewall })

  if may_pass_screen() then
    local id, err = spawned("the window server", ROLE_WINDOWSERVER,
                            { sys.serve(WINDOW_EP), CONSOLE_EP, GPU_EP }, SPAWN_SCREEN)

    if not id then
      line("init: no window server: " .. tostring(err))
    end
  end

  --
  -- **The power button**, the first driver outside the kernel.
  --
  -- Handed the console server's endpoint and nothing else, so it can report
  -- without owning the console - which would let it read every key on the
  -- machine. On a board with no such button it asks, is told there is none,
  -- and exits.
  --
  -- **Not through `start`**, because `start` ends init when a spawn fails,
  -- which is right for the console and the filesystem and wrong for a
  -- button. An optional driver that cannot start is a line in the log.
  --
  do
    local _, err = spawned("the power button driver", ROLE_POWERBUTTON, { CONSOLE_EP }, SPAWN_DEVICES)

    if err then
      line("init: no power button driver: " .. tostring(err))
    end
  end

  --
  -- **The backlight**, the same way: device authority, the console's
  -- endpoint, and the one it serves `/Devices/backlight` on. It reads the Intel
  -- display engine's two PWM controllers, says what they hold, raises a dim
  -- one to a comfortable level, and then answers for the brightness keys; on
  -- a machine without Intel graphics it says so and answers "no backlight",
  -- because a driver that exited would leave its endpoint with nobody on the
  -- other end and every caller waiting.
  --
  do
    local _, err = spawned("the backlight driver", ROLE_BACKLIGHT, { CONSOLE_EP, sys.serve(BACKLIGHT_EP) },
                             SPAWN_DEVICES)

    if err then
      line("init: no backlight driver: " .. tostring(err))
    end
  end

  --
  -- **The GPU's driver** (`docs/m700-2d.md`): it looks at the display
  -- engine once - which pipes run, what each plane scans out and from
  -- where, whether a cursor plane is on - and then answers `/Devices/gpu`,
  -- the cursor plane's test first (step 3). A machine without an Intel GPU
  -- hears that it has none, and the driver answers that.
  --
  do
    local _, err = spawned("the GPU driver", ROLE_INTELGPU, { CONSOLE_EP, sys.serve(GPU_EP) }, SPAWN_DEVICES)

    if err then
      line("init: no GPU look: " .. tostring(err))
    end
  end

  --
  -- And the drive server, which reads what is on those sticks (USB step 6b).
  --
  -- `BLOCKS_WRITE_EP` is for the FAT and exFAT volumes on sticks
  -- (`docs/drivewrite.md`). The USB driver refuses it the partitions the
  -- disk servers guard.
  --
  -- Started whether or not there is a USB driver, for the disk server's
  -- reason: a machine with no stick is a supported way to run - it is how
  -- every display test runs - and a server that answers "no volumes" keeps
  -- one boot path where a spawn that is skipped would leave `/Drives`
  -- unmounted and every program asking about it getting a different error.
  --
  --
  -- **And `DISKS_EP`, the computer's own disks** (`docs/drives.md`,
  -- *Internal disks*): the M700's Windows volume at `/Drives` beside a
  -- stick's. Read only: it is not given the disks' write endpoint. The SATA driver refuses a read
  -- of `/Home`'s and `/Sandboxes`' partitions to every holder of it.
  --
  start("the drive server", ROLE_DRIVES,
        { sys.serve(DRIVES_EP), BLOCKS_EP, CONSOLE_EP, DISKS_EP, BLOCKS_WRITE_EP, NOTIFY_EP,
          DEVICES_EP })

  -- **/Devices/update** (`docs/selfupdate.md` U2): puts a new, signed Kosmos
  -- on the stick this one started from. It holds the sticks' write door.
  start("the update server", 43, { -- ROLE_UPDATE in main.c
    sys.serve(KEYRING_SSH.update), BLOCKS_EP, BLOCKS_WRITE_EP, CONSOLE_EP,
  }, 0, true)

  -- And the notification server, which needs nothing but the console to say
  -- what it was told: who sent a post is the kernel's to say (`SYS_SENDER`).
  --
  -- **It comes back** (`docs/restart.md`, step 4): its numbering is kept in
  -- the page below, which init holds, so one started again numbers on and
  -- the Deskbar, asking for what came after the last it saw, shows the
  -- next banner. What was said before is lost, and the server says so.
  local NOTIFY_KEPT = sys.memory(1)
  start("the notification server", ROLE_NOTIFY, { sys.serve(NOTIFY_EP), CONSOLE_EP, NOTIFY_KEPT },
        0, true)

  --
  -- And its address, which init asks for or gives because the stack has no
  -- namespace to read a setting from.
  --
  -- **From the network by DHCP, since 29 September**; it was written in -
  -- QEMU's 10.0.2.15, with the router and the resolver at 10.0.2.2 and
  -- 10.0.2.3 - for as long as the stack had no UDP, and the M700 sat on a
  -- network of 192.168.0 under that address. `/Home/Preferences/network`
  -- still names one by hand, so a machine that must have a fixed address is
  -- a file rather than a rebuild - the same arrangement `.appearance` has.
  --
  -- **Given whether or not the kernel found a card**, which it was not until
  -- 22 September. An address is the *stack's*, not a card's: a machine whose
  -- network arrives on a USB Ethernet adapter has no card the kernel knows
  -- about and a wire all the same (`usb.md` 7d), and `may_pass_net` guarding
  -- this meant it came up with no address at all - `ping` said "this machine
  -- has no address yet" with the adapter attached and frames moving. That
  -- flag is about the *capability* the stack is spawned with, which the
  -- kernel does refuse without a card, and it still guards that.
  --
  do
    --
    -- init has no namespace of its own - it hands them out - so this makes
    -- one holding only what the address needs: `/Network` to configure, and the
    -- disk to read the settings from if there is one.
    --
    local mine = new_namespace()

    mine.mount("/Network", NET_EP, nil, "net")

    if DISKFS_EP then
      mine.mount("/Home", DISKFS_EP, "/Home", "disk")
      mine.mount_system_apps(DISKFS_EP)
    end

    --
    -- Nothing by default: an address, a router and a resolver come from
    -- DHCP unless `.network` names them.
    --
    local address, netmask, gateway = nil, "255.255.255.0", nil
    local dns = nil
    --
    -- In `/Home/Preferences` since 28 September (`roadmap.md` 6s d), and at
    -- the top of `/Home` before: this runs before the shell has moved it,
    -- on the one boot that does, so the old place is asked when the new
    -- one has nothing.
    --
    local ok_read, saved = pcall(mine.read, "/Home/Preferences/network")

    if not (ok_read and type(saved) == "table") then
      ok_read, saved = pcall(mine.read, "/Home/.network")
    end

    if not (ok_read and type(saved) == "table") then saved = {} end

    address = saved.address or address
    netmask = saved.netmask or netmask
    gateway = saved.gateway or gateway
    dns     = saved.dns or dns

    local function bytes(text)
      local a, b, c, d =
        tostring(text):match("^%s*(%d+)%.(%d+)%.(%d+)%.(%d+)%s*$")

      if not a then return "\0\0\0\0" end

      return string.char(tonumber(a) % 256, tonumber(b) % 256,
                         tonumber(c) % 256, tonumber(d) % 256)
    end

    --
    -- **The cable's own settings** (Network's Ethernet page, 6 December
    -- 2026): `ipv4` "dhcp" or "manual", `dns_from` and `gateway_from`
    -- "dhcp" or "own", read by the rules `ipv4.settings` has - written out
    -- here because init runs before there is a `/Kosmos/Libraries` to use,
    -- and held to that library by `tools/test_ipv4.lua`'s file. A file from
    -- before the words is used as given: an address is "manual", and its
    -- DNS server its own. And `wired = "off"`: the cable turned off, before
    -- anything is asked through it.
    --
    -- What the stack takes for one interface or network, from what is kept.
    local function settings_of(s, address, netmask, gateway, dns)
      local how = s.ipv4 or (address and "manual") or "dhcp"
      local dns_from = s.dns_from or ((s.ipv4 == nil and address and dns) and "own") or "dhcp"
      local settings = { manual = how == "manual" or nil }

      if how == "manual" then
        settings.address, settings.netmask = bytes(address), bytes(netmask)
        settings.gateway = bytes(gateway or "0.0.0.0")
      elseif s.gateway_from == "own" and gateway then
        settings.own_gateway, settings.gateway = true, bytes(gateway)
      end

      if dns_from == "own" and dns then
        settings.dns = {}

        for word in tostring(dns):gmatch("[^,%s]+") do
          if #settings.dns < 4 then settings.dns[#settings.dns + 1] = bytes(word) end
        end

        if #settings.dns == 0 then settings.dns = nil end
      end

      return settings
    end

    local settings = settings_of(saved, address, netmask, gateway, dns)

    -- Which adapter is used first, as Network's Connections page keeps it.
    if type(saved.order) == "string" then
      local order = {}

      for word in saved.order:gmatch("%a+") do order[#order + 1] = word end

      local ok, set, why = pcall(mine.net_order, "/Network", order)

      line("init: adapters used in the order " .. saved.order
           .. ((ok and set) and "" or (", but the network stack refused: " .. tostring(ok and why or set))))
    end

    if saved.wired == "off" then
      local off, why_off = mine.net_link("/Network", "wired", false)

      line(off and "init: the cable is off, as Network's settings say"
           or ("init: the cable would not turn off: " .. tostring(why_off)))
    end

    --
    -- **From the network, unless the file says otherwise** (`roadmap.md`,
    -- remote; Diego, 29 September). An address in `.network` is used as it
    -- always was; without one the stack asks by DHCP, and says in the log
    -- what it was given. Under QEMU that is 10.0.2.15 with the router at
    -- 10.0.2.2 and the resolver at 10.0.2.3 - what was written here before -
    -- from QEMU's own DHCP server; on the M700, what its router gives.
    --
    local ok, why = mine.net_ifconfig("/Network", "wired", settings)

    -- Settings the stack refused - an address of 0.0.0.0 - are what no
    -- file said: DHCP, as a machine without one has.
    if not ok then
      line("init: the network stack would not take the cable's settings: "
           .. tostring(why) .. "; asking DHCP")
      ok, why = mine.net_ifconfig("/Network", "wired", {})
    end

    if not ok then
      line("init: the network stack would not take its address: "
           .. tostring(why))
    end

    -- Each Wi-Fi network's own settings, used when the radio joins it.
    if type(saved.wifi) == "table" then
      for name, s in pairs(saved.wifi) do
        if type(name) == "string" and type(s) == "table" then
          local ok, why = mine.net_ifconfig("/Network", "radio",
                            settings_of(s, s.address, s.netmask, s.gateway, s.dns), name)

          if not ok then
            line("init: the network stack would not take a Wi-Fi network's settings: "
                 .. tostring(why))
          end
        end
      end
    end
  end

  --
  -- **On Vulkan where `/Home/System/LLM` has its image** (`xavier.md` X12,
  -- V4): the same server with a Vulkan driver linked in, which hands a
  -- loaded model's whole forward pass to the GPU - Intel's driver's image
  -- on a machine with an Intel GPU, lavapipe's elsewhere. Where neither is
  -- there, or one will not load, the server in this image, on the
  -- processor, with a line saying why.
  --
  -- **Here, after the network's address, and not with the other servers**:
  -- asking `/Home` waits on the disk server, which on a machine whose
  -- `/Home` is a stick waits for the stick (`usb_home_late`). Asked up
  -- there, every server after this one waited too, and the stick plugged
  -- in late was never read. The address's settings are the first thing
  -- init reads from `/Home`; this is the second.
  --
  local llm_caps = { APPFS_EP, MODELS_DISK_EP, CONSOLE_EP, GPU_EP,
                     MODELS_WORD and MODELS_EP or nil }
  local llm_id

  if DISKFS_EP and sys.boot("opt/kosmos/llm") ~= "cpu" then
    local mine = new_namespace()

    mine.mount("/Home", DISKFS_EP, "/Home", "disk")

    local names_here = has_gpu("intel-gpu") and { "llm-anv.elf", "llm-vk.elf" } or { "llm-vk.elf" }

    for _, name in ipairs(names_here) do
      local file = "/Home/System/LLM/" .. name
      local attrs = mine.getattr(file)

      if attrs and IMAGES.stale(mine, "/Home/System/LLM") then
        line("init: the LLM server is the processor's: " .. file .. " is another build's")
        break
      elseif attrs then
        local region, length = IMAGES.load(mine, file)
        local why = length

        if region then
          llm_id, why = sys.spawn_image(region, length, ROLE_LLM, llm_caps, 0)
        end

        if llm_id then
          keep(llm_id, "the LLM server", function()
            return sys.spawn_image(region, length, ROLE_LLM, llm_caps, 0)
          end)
          line("init: the LLM server from " .. file)
        else
          line("init: the LLM server is the processor's: " .. tostring(why))
        end
        break
      end
    end
  end

  if not llm_id then start("the LLM server", ROLE_LLM, llm_caps) end

  --
  -- **The NTFS server** (`ntfsproto.h`, `docs/drives.md` *NTFS*): NTFS
  -- volumes read for `/Drives` by `libntfs-3g`, in an image of its own,
  -- `ntfs.elf` - a `system` package in `/Home/System/NTFS`, as the LLM's
  -- images are in theirs, and started here for the LLM server's reason:
  -- after `/Home` can be read. It is handed its endpoint, the USB driver's
  -- *read* endpoint and the console's, and nothing else.
  --
  -- **And then the drive server is told**, in a message carrying the other
  -- side of that endpoint: the drive server takes it from this process
  -- alone, and asks nothing of a server until one is there to answer -
  -- a call blocks until somebody receives, so an endpoint given at birth
  -- and never served would have stopped every program that looked at an
  -- NTFS stick. Without the image an NTFS volume is listed and not opened.
  --
  if DISKFS_EP then
    local mine = new_namespace()

    mine.mount("/Home", DISKFS_EP, "/Home", "disk")

    local file = "/Home/System/NTFS/ntfs.elf"

    if mine.getattr(file) and IMAGES.stale(mine, "/Home/System/NTFS") then
      line("init: no NTFS server: " .. file .. " is another build's")
    elseif mine.getattr(file) then
      local region, length = IMAGES.load(mine, file)
      local id, why = nil, length

      if region then
        id, why = sys.spawn_image(region, length, ROLE_NTFS,
                                  { sys.serve(NTFS_EP), BLOCKS_EP, CONSOLE_EP, DISKS_EP }, 0)
      end

      if id then
        keep(id, "the NTFS server", function()
          return sys.spawn_image(region, length, ROLE_NTFS,
                                 { sys.serve(NTFS_EP), BLOCKS_EP, CONSOLE_EP }, 0)
        end)

        -- `DRIVES_OP_ATTACH` (7): a request whose path is empty, and the
        -- endpoint travelling with it (`drivesproto.h`).
        local reply, err = sys.call_raw(DRIVES_EP,
            string.pack("<I4I4I8I4I4", 7, 0, 0, 0, 0) .. string.rep("\0", 256), NTFS_EP)
        local answered = reply and string.unpack("<I4", reply) == 0

        line(answered and ("init: the NTFS server from " .. file)
             or ("init: the drive server would not take the NTFS server: " .. tostring(err)))
      else
        line("init: no NTFS server: " .. tostring(why))
      end
    end
  end

  local _ = audio
  local _net = net

  -- The shell gets both endpoints, in the order it expects them, and the
  -- screen.
  --
  -- The screen belongs to whichever process composes, which is the
  -- window manager - and the shell is what starts it, by the ordinary
  -- command path (`opt/kosmos/boot`, `string=wm`), so the shell holds the
  -- screen in order to pass it on: the kernel refuses a flag the parent
  -- does not hold. It also means `gfx.screen()` works at the prompt before
  -- there is a desktop, and a person can draw. init decides, the same way
  -- it already decides who gets the console.
  --
  -- It does *not* get the console: it prints by asking the console server,
  -- like everything else, and `sys.write` from the prompt returning -102 is
  -- the demonstration.
  local shell = start("the shell", ROLE_SHELL,
                      -- `DRIVES_EP` last, so no index already given out
                      -- moves: every one of these is positional and the
                      -- runner names them by number further down.
                      { CONSOLE_EP, RAMFS_EP, DEVICES_EP, BINFS_EP, LIBFS_EP,
                        APPFS_EP, DISKFS_EP, AUDIO_EP, NET_EP, BLOCKS_EP,
                        DRIVES_EP, BACKLIGHT_EP, CAMERA_EP, MIDI_EP,
                        NOTIFY_EP, SMBFS_EP, KEYRING_MANAGE_EP, TILES_EP,
                        KEYRING_MAIL_EP, WINDOW_EP, MDNS_EP, SMBD_EP,
                        -- Before `/Sandboxes`, which a machine may not have:
                        -- a list with a gap in it ends at the gap.
                        USB_EP, GPU_EP, BLUETOOTH_EP, MODELS_EP, DISKS_EP,
                        -- The pads' page, read-only, and for `padtest` the
                        -- writable one under `opt/kosmos/pad=test` (the
                        -- read-only one again otherwise, so no gap).
                        PAD_READ, PAD_TEST,
                        -- `tun0`'s door (`docs/vpn.md` V4), to pass on.
                        NET_TUN_EP,
                        -- `/Network/VPN` (`docs/vpn.md` V4), to pass on.
                        VPN_EP,
                        -- `/Services`, init's own door (`docs/restart.md`
                        -- step 3), to pass on to `service`.
                        SERVICES_EP,
                        -- The keyring's `lock` and `login` doors for
                        -- `locktest`, in the suite's mode (`docs/login.md`).
                        LOCK_TEST_EP, LOGIN_TEST_EP,
                        SANDBOXES_EP,
                        -- The keyring's `ssh` door (`docs/ssh.md` S3).
                        KEYRING_SSH.host,
                        -- `/Devices/wifi`, the station's (`docs/wifi.md`).
                        RADIO.wifi_door,
                        -- The keyring's `sshclient` door (`sshclient.md` T4).
                        KEYRING_SSH.client,
                        -- The keyring's `irc` door, Chat's (`irc.md` C2).
                        KEYRING_SSH.irc,
                        -- The keyring's `wifi` door (`wifi.md` W9a).
                        KEYRING_SSH.wifi,
                        -- `/Network/Firewall` (`docs/firewall.md` F2), to pass on.
                        KEYRING_SSH.firewall,
                        -- The keyring's `models` door (`xavierclient.md` L3).
                        KEYRING_SSH.models,
                        -- `/Devices/update` (`selfupdate.md` U2), to pass on.
                        KEYRING_SSH.update,
                        -- `permitd`'s two doors: to ask, and to change.
                        KEYRING_SSH.permits_ask, KEYRING_SSH.permits_manage,
                        -- `/Answers`, the disk server's fifth door.
                        KEYRING_SSH.answers },
                      -- The screen, and authority over processes.
                      --
                      -- The shell needs the second in order to *pass it
                      -- on*: the desktop declares it needs it, and the task
                      -- manager declares it to the desktop. The kernel
                      -- refuses a flag the parent does not hold, so without
                      -- this the chain breaks at the first link and the
                      -- desktop will not start at all - which is what
                      -- happened, and is the model saying no correctly.
                      --
                      -- It also makes a `kill` command in the shell
                      -- possible, which is where it belongs.
                      --
                      -- The screen is asked for only when there is one, for
                      -- the reason spelled out above the disk server: the
                      -- kernel refuses a flag this process does not hold,
                      -- and it does not hold the screen on a machine with
                      -- no display. Asking anyway made `make serial` - and
                      -- any real board without a framebuffer - die at boot
                      -- with the shell never starting. The same mistake,
                      -- twice, in the same function.
                      --
                      -- And the network card, on exactly the terms above:
                      -- the shell holds it in order to *pass it on*, because
                      -- the kernel refuses a flag the parent does not hold
                      -- and the stack is started from a prompt. Guarded like
                      -- the screen and the disk, because a machine with no
                      -- card is a supported way to run and asking anyway
                      -- would kill the shell at boot on one - which is the
                      -- same mistake this function has now made four times.
                      --
                      (may_pass_screen() and SPAWN_SCREEN or 0)
                      | SPAWN_AUDIO_BAND
                      | (may_pass_net() and SPAWN_NET or 0)
                      | SPAWN_PROCCTL
                      | SPAWN_PROFILE
                      | 2048)  -- SPAWN_CLOCK, to hand on to `timed`

  --
  -- **Started again, three times a minute** (`docs/restart.md`, step 2). A
  -- server that dies as it starts would otherwise loop for ever; a fourth
  -- death inside `WITHIN` seconds is given up on and said. Counted on the
  -- counter, which is for measuring, with its rate beside it.
  --
  local counter_hz = (sys.info() or {}).counter_hz or 0
  watchdog.MINUTE, watchdog.MOST = 60, 3

  -- **Whether each one is still there** (`docs/restart.md`, step 6), asked
  -- every `LOOK` seconds of those that can be started again. One that has
  -- collected nothing for `SILENT` looks in a row is ended, and `ended`
  -- starts it again. A deadline of its own would count a paused computer as
  -- silence; counting looks does not. Nor does a look count while programs
  -- above them hold the processors, but for one that is getting time.
  watchdog.LOOK, watchdog.SILENT, watchdog.WITHIN = 3, 5, 300
  watchdog.READY = 1                    -- `THREAD_READY` in kernel/thread.h

  local function recent_deaths(k, now)
    local recent = {}

    for _, at in ipairs(k.deaths) do
      if counter_hz > 0 and now - at < (k.silent and watchdog.WITHIN or watchdog.MINUTE) * counter_hz then
        recent[#recent + 1] = at
      end
    end

    return recent
  end

  -- Whether calls to a server's doors are refused, now that it will not come
  -- back. A door another one serves too is left as it is.
  function watchdog.refuse(k, left)
    for _, door in ipairs(k.doors) do
      local shared = false

      for _, other in ipairs(services) do
        for _, theirs in ipairs(other ~= k and other.id and other.doors or {}) do
          shared = shared or theirs == door
        end
      end

      if not shared then sys.server_left(door, left) end
    end
  end

  -- Started once more, its new process kept as its own.
  local function launch(k)
    watchdog.refuse(k, false)

    local new, err = k.again()

    if not new then
      watchdog.refuse(k, true)
      line("init: couldn't start " .. k.what .. " again: " .. tostring(err))
      return false
    end

    k.id, k.started, k.gave_up, k.stopped = new, sys.ticks(), false, false
    k.left_out = false
    k.before = k.before + watchdog.unanswered(k)
    kept[new] = k
    names[new] = k.what
    return true
  end

  local function again(k)
    local now = sys.ticks()
    local recent = recent_deaths(k, now)

    recent[#recent + 1] = now
    k.deaths = recent

    if #recent > watchdog.MOST then
      k.gave_up = true
      watchdog.left_off = watchdog.left_off + 1
      watchdog.refuse(k, true)
      line(("init: %s died %d times in %s; not started again")
           :format(k.what, #recent, k.silent and "five minutes" or "a minute"))
      return
    end

    if launch(k) then
      line(("init: %s started again (%d of %d this minute)"):format(k.what, #recent, watchdog.MOST))
    end
  end

  -- The fewest looks unanswered at any of its doors: a server with several
  -- is there if it still collects from one.
  function watchdog.unanswered(k)
    local least

    for _, door in ipairs(k.doors) do
      local asked = sys.server_asked(door)

      if asked and (not least or asked < least) then least = asked end
    end

    -- What stood when it was started again was the one before it.
    if (least or 0) < k.before then k.before = 0 end
    return (least or 0) - k.before
  end

  -- While one of them is ready to run and gets no time: the ones that do get
  -- some, by process. Nil when none is held up. Asked twice, five ticks
  -- apart, since one just woken is ready too.
  function watchdog.starved()
    local before, held, ran = {}, false, {}

    for _, p in ipairs(sys.processes() or {}) do before[p.id] = p end
    sys.sleep(5)

    for _, p in ipairs(sys.processes() or {}) do
      local was, k = before[p.id], kept[p.id]

      if was and k and k.back then
        ran[p.id] = p.ticks ~= was.ticks
        held = held or (not ran[p.id] and p.state == watchdog.READY and was.state == watchdog.READY)
      end
    end

    return held and ran or nil
  end

  -- One a look, the longest silent first: a server waiting for a driver
  -- that hangs is silent too, and answers again once the driver is ended.
  function watchdog.look()
    local worst, most = nil, watchdog.SILENT - 1
    local silent = {}

    for _, k in ipairs(services) do
      if k.id and k.back and not k.stopped then
        local asked = watchdog.unanswered(k)

        if asked > 0 then silent[k] = asked end
      end
    end

    local ran = next(silent) and watchdog.starved()

    for k, asked in pairs(silent) do
      if ran and not ran[k.id] then k.before = k.before + 1
      elseif asked > most then worst, most = k, asked end
    end

    if worst then
      worst.silent = true
      line(("init: %s has not answered for %d seconds; ended")
           :format(worst.what, most * watchdog.LOOK))
      sys.kill(worst.id)
    end
  end

  -- What each one calls itself, read while it is alive - and while it has
  -- ended and is not yet collected, which is when a death is pulsed - so a
  -- stopped one is still found by its name.
  local function learn_names()
    for _, p in ipairs(sys.processes() or {}) do
      local k = kept[p.id]

      if k and p.name and p.name ~= "" then k.name = p.name end
    end
  end

  -- One child ended, collected and said.
  local function ended(id, code, death)
    -- **Said out loud.**
    --
    -- This used to be recorded into a local and dropped, on the reasoning
    -- that the console server might be the thing that just died. That is
    -- true and it is still no reason to say nothing: a process that dies
    -- takes its own error message with it, because it prints by asking the
    -- console server and a dead process asks nothing. init is the only one
    -- left who knows, and a system where a server can vanish in silence is
    -- a system that lies to you.
    --
    -- It found this the first time it mattered: the shell died on a bad
    -- edit and the only symptom was a prompt that never answered.
    local what = names[id] or ("process " .. tostring(id))
    local k = kept[id]

    kept[id] = nil
    names[id] = nil
    if k then
      k.id = nil
      if code ~= 0 and not k.stopped then k.total = k.total + 1 end
    end

    if k and k.stopped ~= "to start again" and (code == 0 or k.stopped or not k.back) then
      watchdog.refuse(k, true)
    end

    if code == 0 then
      line("init: " .. what .. " exited cleanly")
      return
    end

    -- Stopped on purpose is not a death: `stopped` was said when asked.
    if k and k.stopped then return end

    line("init: " .. what .. " died with code " .. tostring(code)
         .. (death and (", " .. tostring(death.fault)) or ""))

    -- A clean exit is a choice - a driver with no device - and stays
    -- ended, as does one stopped on purpose. Anything else, for one that
    -- comes back, is started again.
    if k and k.back then
      again(k)
    elseif k then
      watchdog.left_off = watchdog.left_off + 1
    end
  end

  --
  -- **`/Services`** (`serviceproto.h`): a request is answered, a pulse is
  -- a child that ended. Every request is a declared shape and anything else
  -- is refused by its size.
  --
  local REQUEST, REPLY = "<I4I4c24", "<I4I4I4I4I4I4I4I4c24c48"
  local CHILD_ENDED = 1
  local OP_LIST, OP_STOP, OP_START, OP_RESTART = 1, 2, 3, 4
  local ERR_END, ERR_NAME, ERR_RUNNING, ERR_STOPPED, ERR_SPAWN, ERR_SHAPE = 1, 2, 3, 4, 5, 6

  assert(#string.pack(REQUEST, 0, 0, "") == 32 and
         #string.pack(REPLY, 0, 0, 0, 0, 0, 0, 0, 0, "", "") == 104,
         "serviceproto.h and init disagree")

  local function row(status, k)
    if not k then
      return string.pack(REPLY, status, 0, 0, 0, 0, 0, #services, watchdog.left_off, "", "")
    end

    local now = sys.ticks()
    local flags = (k.id and 1 or 0) | (k.back and 2 or 0)
                  | (k.stopped and 4 or 0) | (k.gave_up and 8 or 0) | (k.left_out and 16 or 0)
    local up = (k.id and counter_hz > 0) and (now - k.started) // counter_hz or 0

    return string.pack(REPLY, status, flags, k.id or 0, k.total,
                       #recent_deaths(k, now), up, #services, watchdog.left_off,
                       (k.name or ""):sub(1, 24), k.what:sub(1, 48))
  end

  local function named(want)
    for _, k in ipairs(services) do
      if k.name == want then return k end
    end
  end

  local function answer(bytes)
    if #bytes ~= 32 then return row(ERR_SHAPE) end

    local op, index, name = string.unpack(REQUEST, bytes)

    name = name:gsub("%z.*$", "")
    learn_names()

    if op == OP_LIST then
      local k = services[index + 1]
      return row(k and 0 or ERR_END, k)
    end

    local k = named(name)

    if not k then return row(ERR_NAME) end

    if op == OP_STOP or op == OP_RESTART then
      if not k.id then
        if op == OP_STOP then return row(ERR_STOPPED, k) end
      else
        -- Marked first, so its end is not a death to answer; the end
        -- itself arrives as a pulse and is collected there.
        k.stopped = op == OP_STOP and "for good" or "to start again"
        line("init: " .. k.what .. " stopped" .. (op == OP_RESTART and ", to start again" or ""))
        sys.kill(k.id)

        if op == OP_STOP then return row(0, k) end

        -- Restarted on the same endpoints, which needs the old one gone
        -- first: collected here rather than left for the pulse.
        local id, code, death = sys.wait()

        while id and id ~= k.id do
          ended(id, code, death)
          id, code, death = sys.wait()
        end

        if id then ended(id, code, death) end
      end
    elseif op == OP_START then
      if k.id then return row(ERR_RUNNING, k) end
    else
      return row(ERR_SHAPE)
    end

    if not launch(k) then return row(ERR_SPAWN, k) end

    line("init: " .. k.what .. " started")
    return row(0, k)
  end

  local told = sys.child_pulse(SERVICES_EP, CHILD_ENDED)

  if not told then line("init: no pulse for a child's end; /Services does not answer") end

  -- What ended before anything would have been told: collected now, its
  -- name read first, while the process table still lists it - the power
  -- button driver, which exits on a machine without one, was `?`.
  if told then learn_names() end

  while told do
    local id, code, death = sys.wait(true)

    if not id then break end
    ended(id, code, death)
  end

  -- And now it does what an init does, which is outlive everything and
  -- notice when something ends - and answer `/Services` meanwhile.
  watchdog.ticks = watchdog.LOOK * ((sys.info() or {}).tick_hz or 250)
  watchdog.at = sys.ticks() + watchdog.LOOK * counter_hz

  while true do
    if not told then
      local id, code, death = sys.wait()

      if not id then sys.exit(0) end
      ended(id, code, death)
    else
      local bytes, sender, sent = sys.receive_raw(SERVICES_EP, false, watchdog.ticks)

      -- Nothing here takes a capability, and one kept is one more every time.
      if bytes and sent >= 0 then sys.release(sent) end

      if sys.ticks() >= watchdog.at then
        watchdog.look()
        watchdog.at = sys.ticks() + watchdog.LOOK * counter_hz
      end

      if bytes and sender == 0 then
        -- A child ended - perhaps several, merged into one pulse: every one
        -- ready is collected.
        learn_names()

        while true do
          local id, code, death = sys.wait(true)

          if not id then break end
          ended(id, code, death)
        end
      elseif bytes then
        sys.reply_raw(sender, answer(bytes))
      end
    end
  end
end

if role == ROLE_SHELL then
  sys.name("shell")
  -- The capabilities init granted, in the order it granted them.
  shell_main(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21,
             22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42,
             43, 44, 45)
  return
end

if role == ROLE_SELFTEST then
  -- Lua itself, at user level, on a heap it cannot grow. No capabilities and no
  -- server: this checks that the language works out here, which everything
  -- above quietly assumes.
  local function check(c, what) if not c then error("selftest: " .. what) end end

  line("selftest: Lua " .. _VERSION .. " at user level")
  check(2 + 2 == 4, "arithmetic")
  check(1 / 2 == 0.5 and math.type(1 / 2) == "float", "floats")
  check(math.sqrt(16.0) == 4.0, "the math library")
  check(("kosmos"):upper() == "KOSMOS", "strings")

  local co = coroutine.create(function(a)
    local b = coroutine.yield(a * 2)
    return b + 1
  end)
  local _, x = coroutine.resume(co, 21)
  local _, y = coroutine.resume(co, 100)
  check(x == 42 and y == 101, "coroutines")

  local ok, err = pcall(function() error("deliberate") end)
  check(ok == false and err:find("deliberate"), "pcall")

  check(io == nil and os == nil and debug == nil, "a forbidden library is present")

  --
  -- The collector reclaims what was allocated. Measured as a *difference*,
  -- not a ratio.
  --
  -- This used to assert `peak > before * 2 and after < peak / 2`, which is
  -- a statement about the size of the baseline heap rather than about the
  -- collector: it passes while this chunk is small and fails when it grows,
  -- because two thousand small tables are a fixed amount of memory and
  -- doubling a larger number takes more of them. Adding an audio server to
  -- this file broke it, and the collector was working perfectly.
  --
  -- What the test is for is that allocation costs memory and collection
  -- gives it back. So: the rise has to be real, and nearly all of it has to
  -- come back. Neither depends on what else happens to be on the heap.
  --
  collectgarbage()
  local before = collectgarbage("count")
  local t = {}
  for i = 1, 2000 do t[i] = { i } end
  local peak = collectgarbage("count")
  t = nil
  collectgarbage()
  local after = collectgarbage("count")

  local rose = peak - before
  local kept = after - before

  check(rose > 50, "allocating two thousand tables cost no memory")
  check(kept < rose / 4, "the collector did not reclaim")
  line(string.format("selftest: gc %.0fK, +%.0fK allocated, %.0fK kept",
                     before, rose, kept))

  line("selftest: done")
  return
end


--------------------------------------------------------------------------
-- `use("/Kosmos/Libraries/ui.lua")` - a library, loaded into this program's world.
--
-- Not `require`. There is no package path, no search, no C loader and no
-- global module table: a library is a file in this process's namespace,
-- and a program that was not given /Kosmos/Libraries does not have one. That is the
-- same sentence as everywhere else in this system, applied to code.
--
-- The library is loaded with *this program's* environment, so it sees the
-- same `fs`, `gfx` and `sys` the program does and cannot reach anything
-- the program could not. A library is not more privileged than its
-- caller; it is the caller, spelled in another file.
--
-- Cached per process, so `use` twice is one read and one compile, and two
-- callers in the same program share one instance of whatever it returns.
--------------------------------------------------------------------------
--
-- **One `use`, for a program and for a worker** (`docs/nowait.md` N2): a
-- worker on a thread of a program is handed the same `use`, over its own
-- copy of the namespace and into its own environment, so it was taken out
-- of the runner rather than written again for the worker.
--
local function program_use(env, ns)
  local loaded = {}

  return function(path)
    --
    -- Cached by the path folded, as a name is found (`roadmap.md` 6s): a
    -- library asked for as `/Kosmos/Libraries/ui.lua` and as `/LIB/UI.lua` is one file,
    -- and two instances of it would be two sets of its state.
    --
    local key = tostring(path):lower()

    if loaded[key] ~= nil then
      return loaded[key]
    end

    --
    -- A kit is a library that happens to be C.
    --
    -- `use("/Kosmos/Libraries/ui.lua")` reads Lua out of the namespace and runs it;
    -- `use("/Kosmos/Kits/pdf")` gets a table the runtime built. The caller writes
    -- the same line either way, which is the point: where a library's speed
    -- comes from is not something the program using it should have to know,
    -- and a kit that later grows a Lua half - or a Lua library that has its
    -- hot loop moved into C - should not change a single call site.
    --
    -- Kits come through the namespace rather than as globals so that the
    -- rule the rest of the system runs on still holds: what you were not
    -- given, you do not have. A program with no `use` has no kits.
    --
    local kit = key:match("^/kosmos/kits/([%w_]+)$")

    if kit then
      local value, why = sys.kit(kit)

      if not value then
        error(("use: %s: %s"):format(path, tostring(why)), 2)
      end

      loaded[key] = value
      return value
    end

    --
    -- **An application's own C, by its file** (`docs/elf.md` step 5):
    -- `use("doom.elf")` is the table the engine in that image builds, from
    -- a program running in it - which is what `-- kosmos: image doom.elf`
    -- in its header made it. Not a kit: `/Kosmos/Kits` is what Kosmos
    -- ships, and Doom's engine is Doom's.
    --
    local image = key:match("^([%w_%-]+)%.elf$")

    if image then
      local value, why = sys.kit(image, true)

      if not value then
        error(("use: %s: %s"):format(path, tostring(why)), 2)
      end

      loaded[key] = value
      return value
    end

    local source, err = ns.read(path)

    if not source then
      error(("use: %s: %s"):format(path, tostring(err)), 2)
    end

    local chunk, why = load(source, "=" .. path, "t", env)

    if not chunk then
      error(("use: %s: %s"):format(path, tostring(why)), 2)
    end

    local value = chunk()

    -- A library that returns nothing still counts as loaded, or every call
    -- after the first would run it again.
    if value == nil then value = true end

    loaded[key] = value
    return value
  end
end

--------------------------------------------------------------------------
-- **A worker: a Lua state of its own, on a thread of a program's process**
-- (`docs/nowait.md` N2, `docs/threads.md` step 8). The thread kit
-- (`user/kits/thread/thread_kosmos.c`) opens the state on its new thread
-- and runs this chunk as `"worker"`, with what the program's side packed -
-- its source, its args, and a copy of its namespace (`ns.for_worker`) - and
-- the worker's end of the channel. What it gets is a program's world: `fs`
-- over the same servers, `use`, `print` and `write` to the same console,
-- `cwd`. Not `gfx`, nor `run`: a worker works, and the window draws.
--
-- **It does not name the process**: `sys.name` is the process's, and the
-- process is still the program. A string role, so no number is taken from
-- the list above, and a function, so its locals are its own and not this
-- chunk's.
--------------------------------------------------------------------------
if role == "worker" then
  return (function(setup, channel)
    if type(setup) ~= "table" or type(setup.source) ~= "string" then
      error("a worker started with nothing to run", 0)
    end

    local ns = new_namespace()
    local copy = setup.namespace or {}
    local protos = {}

    for _, m in ipairs(copy.mounts or {}) do
      ns.mount(m.prefix, m.cap, m.root, m.proto, m.also, m.readonly)
      protos[m.prefix] = m.proto
    end

    -- After the mounts, as the runner does: a registry's names are looked
    -- up when first used, and the worker asks for itself.
    for _, a in ipairs(copy.autos or {}) do
      ns.mount_registry(a.prefix, a.cap, protos[a.prefix])
    end

    ns.confined = copy.confined

    local doors = copy.doors or {}

    if doors.keyring then ns.keyring_door(doors.keyring) end
    if doors.mail_keys then ns.mail_keys_door(doors.mail_keys) end
    if doors.irc_keys then ns.irc_keys_door(doors.irc_keys) end
    if doors.wifi_keys then ns.wifi_keys_door(doors.wifi_keys) end
    if doors.model_keys then ns.model_keys_door(doors.model_keys) end
    if doors.sharing then ns.sharing_door(doors.sharing) end
    ns.permits_door(doors.permits)
    if doors.tunnel then ns.tunnel_door(doors.tunnel) end

    local function out(text) write_text(ns, "/Devices/console", text) end

    local env = {
      fs = ns,
      args = setup.args,
      cwd = setup.cwd or "/",
      write = function(text, colour)
        return write_text(ns, "/Devices/console", tostring(text), colour)
      end,
      print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do
          parts[#parts + 1] = tostring((select(i, ...)))
        end
        out(table.concat(parts, "\t") .. "\n")
      end,
    }

    env.use = program_use(env, ns)
    setmetatable(env, { __index = _G })

    -- What this process says of itself, for a library that asks.
    sys.program = setup.program

    local name = tostring(setup.name or "worker")
    local chunk, why = load(setup.source, "=" .. name, "t", env)

    if not chunk then
      out(("%s: %s\n"):format(name, tostring(why)))
      error(why, 0)
    end

    local ok, e = pcall(chunk, channel, setup.args)

    -- Said where the program's own errors are said, and handed back to the
    -- kit, which tells the window why its worker ended.
    if not ok then
      out(("%s: %s\n"):format(name, tostring(e)))
      error(tostring(e), 0)
    end
  end)(select(2, ...))
end

if role == ROLE_RUNNER then
  --------------------------------------------------------------------------
  -- A program, in a process of its own.
  --
  -- This is what `exec` looks like when there is no ambient authority. The
  -- shell spawns this, hands it capabilities it chose, and sends it the
  -- source over IPC; the program runs with a namespace built from exactly
  -- those capabilities and can reach nothing else. There is no path search,
  -- no inherited environment and no global tree - a program that was not
  -- given the screen simply cannot draw.
  --
  -- What arrives in the message is the *path*, and this process fetches the
  -- source itself through the namespace built below. Why it is that way
  -- rather than the other is spelt out where the namespace is built.
  --------------------------------------------------------------------------
  sys.name("run")

  local SOURCE_EP = 0

  local req, who = sys.receive(SOURCE_EP)
  if not req then return end

  --
  -- **An image built for other protocols says so, and runs nothing**
  -- (`tools/protostamp.py`; Diego, 4 October, "launching doom raises an
  -- error and does not work"). The launcher said which protocols the system
  -- speaks; this runtime knows which it was built for. An installed
  -- application linked before a protocol changed reads the system wrong in
  -- ways that look like anything but that - Doom's "ui.lua:1: unexpected
  -- symbol" - so the refusal is a sentence, and its button says it.
  --
  if req.protostamp and req.protostamp ~= sys.protostamp then
    local name = tostring(req.path or "it"):match("([^/]+)%.lua$") or tostring(req.path)

    sys.reply(who, { ok = false,
                     error = ("%s is for another Kosmos (protocols %s, and this "
                              .. "system's %s): build it again - make install-apps")
                             :format(name, sys.protostamp, req.protostamp) })
    return
  end

  local ns = new_namespace()
  -- The namespace is built before the program is fetched, because fetching
  -- it goes through the namespace: the shell sends a *name*, not the source.
  --
  -- The first version sent the source in the message and could not: a
  -- program is several kilobytes and a message is 2048 bytes. Sending the
  -- name is better than making it fit, and not only because it works - the
  -- shell no longer has to read a program in order to start one, and the
  -- bytes cross the boundary once instead of twice.

  -- Whatever the shell handed over, in the order it promised. A missing one
  -- is simply not mounted, and the program finds that path does not exist.
  -- `"console"` whoever is behind it. A terminal window mounts itself here
  -- for its child, and a terminal speaks the same protocol the server does -
  -- through the same kit, which is the whole reason that kit exists. The
  -- runner cannot tell the two apart and must not need to.
  if req.console then ns.mount("/Devices/console",   req.console, nil, "console") end
  if req.data    then ns.mount("/Temporary",         req.data, nil, "ram") end
  if req.bin     then mount_bin_folders(ns, req.bin) end
  if req.devices then ns.mount("/Devices",           req.devices, nil, "dev") end
  if req.lib     then ns.mount("/Kosmos/Libraries",  req.lib, nil, "bin") end

  -- A kit is in this process's own image, so every program has the folder
  -- that lists them, answered in-process (`kits_request`).
  ns.mount("/Kosmos/Kits", true, nil, "kits")
  if req.app     then ns.mount_registry("/Running", req.app, "app") end
  if req.disk    then
    if req.home then
      ns.mount_narrowed(req.disk, req.home)
    else
      ns.mount("/Home", req.disk, "/Home", "disk")
    end

    ns.mount_system_apps(req.disk)
  end
  if req.sandboxes then ns.mount("/Sandboxes", req.sandboxes, "/Sandboxes", "disk") end
  if req.models then ns.mount("/Models", req.models, "/Models", "disk") end

  -- After the disk, because this replaces what that mounted. The shell
  -- decided once, at boot, whether there is a filesystem to put `/Home` on;
  -- a program that decided for itself could disagree with the shell that
  -- started it, and then `ls /Home` would depend on who was asking.
  if req.home_in_memory and req.data then
    ns.mount("/Home", req.data, "/Home", "ram")

    -- What the disk says about itself, from the disk, as the shell's are.
    if req.disk then
      for _, name in ipairs({ ".super", ".format", ".device" }) do
        ns.mount("/Home/" .. name, req.disk, "/Home/" .. name, "disk")
      end
    end
  end

  -- After `/Devices`, because longest prefix wins and this is a different
  -- server from the one that answers the rest of it.
  if req.audio   then ns.mount("/Devices/audio",   req.audio, nil, "audio") end
  if req.net     then ns.mount("/Network",         req.net, nil, "net", req.share) end
  if req.blocks  then ns.mount("/Devices/blocks",  req.blocks, nil, "blocks") end
  if req.disks   then ns.mount("/Devices/disks",   req.disks, nil, "blocks") end
  if req.drives  then ns.mount("/Drives",          req.drives, nil, "drives") end
  if req.wifi then
    ns.mount("/Devices/wifi", req.wifi, nil, "wifi")
  end

  if req.usb then
    ns.mount("/Devices/usb", req.usb, nil, "usb")
  end

  if req.gpu then
    ns.mount("/Devices/gpu", req.gpu, nil, "gpu")
  end

  if req.backlight then
    ns.mount("/Devices/backlight", req.backlight, nil, "backlight")
  end
  if req.camera  then ns.mount("/Devices/camera",  req.camera, nil, "camera") end
  if req.midi    then ns.mount("/Devices/midi",    req.midi, nil, "midi") end
  if req.bluetooth then
    ns.mount("/Devices/bluetooth", req.bluetooth, nil, "bluetooth")
  end
  if req.notify  then ns.mount("/Notifications",   req.notify, nil, "notify") end
  if req.keyring then ns.keyring_door(req.keyring) end
  if req.tiles   then ns.mount("/Tiles",           req.tiles, nil, "tiles") end
  if req.mdns    then ns.mount("/Discovery",       req.mdns, nil, "mdns") end
  if req.mailkeys then ns.mail_keys_door(req.mailkeys) end
  if req.irckeys then ns.irc_keys_door(req.irckeys) end
  if req.wifikeys then ns.wifi_keys_door(req.wifikeys) end
  if req.modelkeys then ns.model_keys_door(req.modelkeys) end
  if req.sharing then ns.sharing_door(req.sharing) end
  ns.permits_door(req.permissions or req.permits)
  if req.answers then ns.mount("/Answers", req.answers, "/Answers", "disk") end
  if req.tunnel then ns.tunnel_door(req.tunnel) end
  if req.vpn then ns.mount("/Network/VPN", req.vpn, nil, "vpn") end
  if req.firewall then ns.mount("/Network/Firewall", req.firewall, nil, "firewall") end
  if req.update then ns.mount("/Devices/update", req.update, nil, "update") end
  if req.services then ns.mount("/Services", req.services, nil, "services") end
  if req.windowserver then
    ns.mount("/Windowserver", req.windowserver, nil, "windowserver")
  end

  if IMAGES.doors_tested() then
    for _, door in ipairs(IMAGES.TESTED_DOORS) do
      if req[door] then ns.mount("/Doors/" .. door, req[door], nil, door) end
    end
  end

  -- Whatever the parent shared, at the indices it said, and *after* the
  -- defaults so that a parent can replace one. A program that was started
  -- by another program can be handed things the shell never had - and can
  -- be handed a different version of something it would have had anyway,
  -- which is how a terminal gives its child a console that draws into a
  -- window.
  if req.mounts then
    for _, m in ipairs(req.mounts) do
      ns.mount(m.path, m.index, nil, m.proto)
    end
  end

  local function out(s) write_text(ns, "/Devices/console", s) end

  --
  -- **Faces off the disk** (`roadmap.md` 6zz j5): what `gfx` reads when a
  -- character needs a face the image does not carry - Japanese, Korean,
  -- Chinese - from `/Home/Fonts`, into a region of its own that the face
  -- keeps for the life of the process. Asked for only when a character
  -- needs it, so a process that never draws one reads nothing; and through
  -- this program's namespace, so one with no `/Home` has none and draws `?`.
  --
  gfx.font_loader(function(file)
    local path = "/Home/Fonts/" .. file
    local attrs = ns.getattr(path)
    local size = attrs and tonumber(attrs.size)

    if not size or size < 12 then return false end

    local region = sys.memory((size + 4095) // 4096)
    local at = region and sys.memory_map(region)

    if not at or ns.read_into(path, region, 0, size) ~= size then
      if region then sys.release(region) end
      return false
    end

    local ok, why = gfx.font_fallback(file, at, size)

    out(("fonts: %s, %d bytes, %s\n"):format(file, size,
                                             ok and "loaded" or tostring(why)))
    return ok == true
  end)

  --
  -- A program can start a program.
  --
  -- The shell does it by spawning one of these and naming a path; a program
  -- has no way to, because the runner's role number is init's business and
  -- not a program's. So the runner - which *is* one, and knows the number -
  -- offers it, along with the capabilities it was given. A program can pass
  -- on no more than it holds, which is the same rule as everywhere else.
  --
  -- `detach` is the difference between `run` and `benchmark`: with it the
  -- child answers as soon as it has been told what to run, and gets on with
  -- it, so the launcher is not held for the ten seconds the work takes.
  -- Without it the answer comes back when the program is finished, which is
  -- what a command line wants.
  --
  -- `shares` hands the child capabilities this program holds, each under a
  -- name in the child's namespace: run(path, args, detach, { ["/Running/wm"] = c }).
  --
  -- This is how a program becomes a server for its own children. The window
  -- manager needs it: it makes an endpoint, starts applications, and each
  -- one finds it at a path - without any of them being able to name it any
  -- other way, and without the shell that started the manager knowing that
  -- endpoint exists at all.
  --
  -- The rule is the same one as everywhere: a program can pass on no more
  -- than it holds. `shares` names capabilities out of this process's own
  -- table, and the kernel refuses an index this process does not have.
  --
  -- `where` is the directory the child starts in. Without it a program run
  -- from a Terminal always started at the Terminal's *parent's* cwd, so
  -- `cd` moved the prompt and nothing that ran from it.
  --
  -- `pace`, when given, is called while an installed program's image is read
  -- off the disk, a window at a time (`IMAGES.load`): the window manager
  -- passes `coroutine.yield`, so it draws while an application starts.
  --
  local function launch(path, argument, detach, shares, where, pace, opts)
    local ep = sys.endpoint()
    if not ep then return false, "no endpoint" end

    -- The four the runner always passes, then whatever is being shared.
    -- Order is the contract: the child is told which index each landed at,
    -- because a capability table is indexed and never named.
    -- The audio server comes last, and has to be here: a program launched
    -- by another program - which is every application, because the window
    -- manager launches them - gets its namespace from this list, and
    -- without it `/Devices/audio` is a path that does not exist. The Mixer said
    -- "nothing is playing" while two tones were running, because they were
    -- not able to reach the server to say otherwise.
    -- `req.backlight` last, matching `backlight = 12` in the request below
    -- and the order init hands them to the shell. Every entry here is named by
    -- number on the other side, so a new one goes on the end or every index
    -- after it means something different.
    -- The folders it declared, or this program's own `/Home` (`IMAGES.home`).
    local attrs = ns.getattr(path)
    local allowed = IMAGES.permitted(ns, path, attrs, opts and opts.asker, opts and opts.ask)
    local home, folders = IMAGES.home(ns, path, attrs, argument, where or req.cwd or "/",
                                      opts and opts.asker, allowed)

    if not home and folders then
      sys.destroy(ep)
      return false, path .. ": " .. folders
    end

    local caps = { sys.serve(ep), req.console, req.data, req.bin, req.devices,
                   req.lib, req.app, home or req.disk, req.audio, req.net,
                   req.drives, req.backlight, req.notify,
                   req.share }
    local mounts = {}

    --
    -- A share carries its protocol, because a capability is not enough to
    -- say what is behind it.
    --
    -- This passed the index alone, and the child mounted it speaking Lua
    -- tables - which was right while every server did. It stopped being
    -- right when `/Devices/console` became a struct: a terminal shares its own
    -- endpoint there, the child mounted it with no protocol, and a `write`
    -- arrived at the terminal as 83 bytes of serialised table where 1036
    -- bytes of `con_request` were expected.
    --
    -- The parent is the one that knows. It is asserting "I am a console" by
    -- mounting itself at that path, and the protocol is the other half of
    -- that sentence. A bare capability still works and still means tables,
    -- which is what every share before this one meant.
    --
    if shares then
      for path_, share in pairs(shares) do
        local cap, proto = share, nil

        if type(share) == "table" then
          cap, proto = share.cap, share.proto
        end

        caps[#caps + 1] = cap
        mounts[#mounts + 1] = { path = path_, index = #caps - 1,
                                proto = proto }
      end
    end

    -- What the child declared it needs, from what the request handed this
    -- runner (`spawn_grants`): a Telnet session or a Terminal starting one
    -- is held to the same as the shell (`testing.md` 18.648).
    local flags, at = spawn_grants(ns, path, caps, {
      camera = req.camera, midi = req.midi, bluetooth = req.bluetooth,
      keyring = req.keyring, tiles = req.tiles, mailkeys = req.mailkeys,
      windowserver = req.windowserver, sharing = req.sharing, mdns = req.mdns,
      sandboxes = req.sandboxes, models = req.models, gpu = req.gpu,
      usb = req.usb, disks = req.disks, blocks = req.blocks, pad = req.pad, padtest = req.padtest,
      wifi = req.wifi,
      locktest = req.locktest, logintest = req.logintest, lock = req.lock,
      tunnel = req.tunnel, vpn = req.vpn, services = req.services,
      sshkeys = req.sshkeys, sshclient = req.sshclient, irckeys = req.irckeys,
      wifikeys = req.wifikeys, firewall = req.firewall, modelkeys = req.modelkeys,
      update = req.update, permits = req.permits, permissions = req.permissions,
      answers = req.answers,
    }, allowed)

    -- In the program's own image when it names one (`IMAGES.spawn`).
    local id, why = IMAGES.spawn(ns, path, RUNNER_ROLE, caps, flags, pace)

    if home then
      if id then ns.narrow_for(home, id) end
      sys.release(home)
    end

    if not id then
      sys.destroy(ep)
      return false, why or "no process"
    end

    -- **A command line too long for a message is refused, not raised**
    -- (`testing.md` 18.734): it went into this one call whole, and a
    -- question of 1593 bytes to `xavier` over Telnet raised "value does
    -- not fit in a message" here - inside telnetd, which ended. The
    -- child, never sent its job, ends when `ep` goes.
    local sent, reply = pcall(sys.call, ep, {
      path = path, args = argument or "", cwd = where or req.cwd or "/",
      detach = detach and true or false,
      -- A stage of a pipe the Terminal runs, which reads what the one
      -- before it wrote (`terminal.lua`, `files.input`).
      piped = opts and opts.piped or nil,
      console = 1, data = 2, bin = 3, devices = 4, lib = 5, app = 6,
      disk = 7, audio = 8, net = 9, blocks = at.blocks, drives = 10,
      backlight = 11, notify = 12, share = req.share and 13 or nil,
      camera = at.camera, midi = at.midi, keyring = at.keyring, tiles = at.tiles,
      mailkeys = at.mailkeys, windowserver = at.windowserver, mdns = at.mdns,
      sharing = at.sharing, sandboxes = at.sandboxes, models = at.models,
      gpu = at.gpu, usb = at.usb, disks = at.disks, bluetooth = at.bluetooth,
      wifi = at.wifi,
      pad = at.pad, padtest = at.padtest, tunnel = at.tunnel, vpn = at.vpn,
      services = at.services, locktest = at.locktest, logintest = at.logintest,
      lock = at.lock, sshkeys = at.sshkeys, sshclient = at.sshclient,
      irckeys = at.irckeys, wifikeys = at.wifikeys, firewall = at.firewall,
      modelkeys = at.modelkeys, update = at.update,
      permits = at.permits, permissions = at.permissions, answers = at.answers,
      mounts = (#mounts > 0) and mounts or nil,

      -- Which protocols the system speaks, for an image built for others
      -- to say so (`tools/protostamp.py`).
      protostamp = sys.protostamp,

      -- Inherited rather than decided again. This is a program starting a
      -- program - the window manager starting Tracker is the case that
      -- matters - and a child that worked out for itself where `/Home` is
      -- could disagree with its parent, which would mean `ls /Home`
      -- answering differently depending on who asked.
      home_in_memory = req.home_in_memory or nil,
      home = folders or req.home,
    })

    -- Destroyed either way. It was a private channel for one message and
    -- there are only ninety-six of them; leaving it is how the pool runs
    -- out for reasons nobody can see.
    sys.destroy(ep)

    if not sent then
      return false, ("its command line, %d bytes, is too long to hand to it"):format(#(argument or ""))
    end
    if not reply then return false, "no answer" end

    -- The child's id as well as whether it started. Whoever launched
    -- something is the only one who may end it, and cannot without this.
    return reply.ok, reply.error, id
  end

  -- The same names, from C: what a ported library reaches with `open` is
  -- what this program's `fs` does, and nothing more (`docs/w3.md` W3d).
  sys.storage_start(ns.storage_mounts(), req.cwd or "/")

  local env = {
    fs = ns,
    args = req.args or "",

    -- The game controllers' page, for the desktop that was granted it,
    -- and its writable twin for `padtest` (`padring.h`): a region's
    -- capability, not a door, so it is handed over as a number.
    pad = req.pad,
    pad_write = padtest_grant(req.path) and req.padtest or nil,

    -- The keyring's `lock` and `login` doors: both for `locktest` in the
    -- suite's mode alone (`locktest_grant`, `docs/login.md`), and `lock`
    -- for the window manager, whose lock screen it is (L3).
    lock_door = (locktest_grant(req.path) and req.locktest)
                or (windowserver_grant(req.path) and req.lock) or nil,
    login_door = (locktest_grant(req.path) or req.path == "/Kosmos/Programs/telnetd.lua"
                  or req.path == "/Kosmos/Programs/sshd.lua")
                 and req.logintest or nil,
    -- The keyring's `ssh` door, to the programs `ssh_grant` names.
    ssh_door = ssh_grant(req.path) and req.sshkeys or nil,
    -- And `sshclient`, to a program granted it (`SPAWN_GRANTED`).
    sshclient_door = req.sshclient,

    -- Where the caller thought it was. The working directory is the
    -- shell's idea and servers know nothing about it, so it travels with
    -- the request rather than being asked for: a program that wants to
    -- resolve a relative path needs it, and nothing else does.
    cwd = req.cwd or "/",
    run = launch,

    -- True when the shell is feeding this program what a pipe or a `<`
    -- gave it, as lines read from `/Devices/console` (`files.input`). A
    -- program that reads a file when given one reads this when given
    -- none - and only then, so `wc` typed alone at the prompt still says
    -- how to use it rather than waiting for a keyboard that never ends.
    piped = req.piped == true or nil,

    --
    -- Control-C, for a program that runs long enough to need interrupting.
    --
    -- Cooperative, and that is not a shortcut being papered over: there is
    -- no way to stop a process from outside yet. `process_exit` is suicide
    -- by construction - it panics if it is not the running process - and a
    -- kill would have to unlink the target from three IPC queues and settle
    -- what happens to whoever is holding a reply handle for it. That is its
    -- own piece of work, written up in roadmap.md, not something to bolt on
    -- here.
    --
    -- So this is what it says it is: a program that asks can be stopped, and
    -- a program that never asks cannot. A program given no console always
    -- gets false, which is right - it cannot be typed at either.
    --
    interrupted = function()
      return ns.interrupted("/Devices/console") == true
    end,
    --
    -- One run of text, in a colour. No newline is added, because a run is
    -- not a line: a line in several colours is several of these, and the
    -- console joins them because it appends until a newline arrives.
    --
    --   write("KOSMOS", 0xffcc2222)
    --   write(" ok\n", "good")
    --
    -- A number is 0xAARRGGBB; a name is one of text, dim, good, bad,
    -- accent, tab, ring. Anything else is plain text rather than an error -
    -- a misspelled colour should cost you a colour, not your output.
    --
    write = function(text, colour)
      return write_text(ns, "/Devices/console", tostring(text), colour)
    end,
    print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do
        parts[#parts + 1] = tostring((select(i, ...)))
      end
      out(table.concat(parts, "\t") .. "\n")
    end,
  }
  env.use = program_use(env, ns)

  setmetatable(env, { __index = _G })

  local path = req.path

  --
  -- Named after what it is running.
  --
  -- Every one of these called itself "run", so `ps` and the process app
  -- showed a column of identical names and the only way to tell two
  -- applications apart was their id. The name is what a process table is
  -- for. And the whole path beside it, which Processes shows: two of the
  -- same name are told apart by where they came from (`roadmap.md` 6m).
  --
  sys.name((path:match("([^/]+)%.lua$") or path:match("([^/]+)$") or "run"),
           path)

  -- And kept, for what this process says of itself: a window it opens
  -- names the file it runs, which is how the Deskbar finds its picture
  -- whoever started it (`roadmap.md` 6r).
  sys.program = path

  local source, read_err = ns.read(path)

  if not source then
    sys.reply(who, { ok = false, error = tostring(read_err) })
    return
  end

  local chunk, err = load(source, "=" .. path, "t", env)

  if not chunk then
    sys.reply(who, { ok = false, error = tostring(err) })
    return
  end

  -- Detached: answer now, work afterwards. The caller wanted it started,
  -- not finished, and holding it until the program ends would make
  -- "start four of these" mean "run four of these one at a time".
  --
  -- **The error is said out loud, and it used to be thrown away.**
  --
  -- `pcall(chunk)` with the result unused, which is a detached program
  -- dying in complete silence: nothing on the screen, nothing on the serial
  -- line, and - because the window manager does not reap a window whose
  -- process has gone - a window still sitting there looking perfectly
  -- normal. Every graphical application is launched this way, so this was
  -- the silence behind every application crash this desktop has ever had.
  --
  -- It cost an afternoon: a window that had died on its first pass was read
  -- as a window that was hung, then as a lost mouse event, then as a
  -- message-size limit, and the one thing that would have said otherwise in
  -- ten seconds was this line.
  --
  -- The attached path four lines below has always reported - it hands the
  -- error back in the reply, which is how a program run from the shell
  -- prints its own traceback. Detaching is not a reason to stop saying why
  -- something failed; it is only a reason not to *wait* for it.
  if req.detach then
    sys.reply(who, { ok = true })

    local trace
    local ok, e = xpcall(chunk, function(why)
      trace = sys.traceback()
      return why
    end)

    if not ok then
      --
      -- `out`, not `print`.
      --
      -- The child's `print` is `env.print`, which writes to the console
      -- through the namespace; this scope is the *runner's* and its `print`
      -- is Lua's own, which in a freestanding build goes nowhere at all.
      -- The first version of this fix used it and was as silent as the bug
      -- it was fixing - and it took a probe that printed successfully from
      -- inside the program, three lines away, to see the difference.
      --
      out(path .. ": " .. tostring(e) .. "\n" .. (trace and trace .. "\n" or ""))

      --
      -- **And said where it is seen** (`roadmap.md`, *Notifications*): an
      -- application started from the desktop that stops on an error is an
      -- alert, under its own name - this process is still it - with the
      -- error's first line. The log has the whole of it.
      --
      pcall(function()
        local crashreport = env.use("/Kosmos/Libraries/crashreport.lua")
        local name = crashreport.name_of(path)
        local wrote, report = pcall(crashreport.write, { program = path, name = name,
                                                         error = tostring(e), trace = trace })

        env.use("/Kosmos/Libraries/notify.lua").post{
          title = name .. " stopped",
          body = (tostring(e):match("^[^\n]*") or ""):sub(1, 200),
          alert = true, open = wrote and report or nil }
      end)

      -- **And ended as a failure.** It ended with code 0 whatever
      -- happened, so whoever collects it - the shell, the IDE, `telnetd`
      -- saying "(exit code 1)" to the Mac - could not tell a program that
      -- died of an error from one that finished.
      sys.exit(1)
    end

    return
  end

  -- pcall, so a program that raises reports it instead of taking this
  -- process down without a word. It is its own process either way; this
  -- just means the shell hears why - and its code says it failed.
  --
  -- **And `sys.exit` answers the shell first.** It ended this process on
  -- the spot, before the reply below, and the shell was waiting for that
  -- reply on an endpoint that outlives the process: the prompt never came
  -- back after any program that said `sys.exit(1)` (`install`, refusing a
  -- broken package, on 12 October). So while the program runs, `sys.exit`
  -- ends *it* - unwinding as an error does, to here - and the shell hears
  -- its code before the process ends with it. A program that wraps its own
  -- `sys.exit` in a `pcall` catches it, which is the one cost.
  local really_exit = sys.exit
  local exiting = setmetatable({}, { __tostring = function() return "exit" end })

  sys.exit = function(code)
    exiting.code = math.tointeger(code) or 0
    error(exiting, 0)
  end

  local ok, e = pcall(chunk)

  sys.exit = really_exit

  local code = (e == exiting) and exiting.code or (ok and 0 or 1)

  if e == exiting then ok, e = code == 0, nil end

  sys.reply(who, { ok = ok, error = not ok and e and tostring(e) or nil, code = code })

  if code ~= 0 then sys.exit(code) end

  return
end


-- A client. The name it mounts the filesystem under is its own business,
-- and is the whole demonstration: the same server, two processes, two
-- different worlds.
local mount_point = (role == ROLE_CLIENT_B) and "/files" or "/Temporary"

local fs = new_namespace()

-- `"ram"` because the server on the other end is `user/servers/ramfs.c` and
-- speaks `ramproto.h`. A mount with no protocol means Lua tables, which is
-- what this said while the ramfs was Lua and what made both of these checks
-- fail the moment it was not.
fs.mount(mount_point, CAP, nil, "ram")

line("client: mounted the ramfs at " .. mount_point)

-- Everything below asserts as well as prints. A failure raises, the chunk
-- returns non-zero, and the test that runs these processes sees it; printing
-- alone would make a broken run look like a working one to anything that is
-- not a person reading the output.
local function check(condition, what)
  if not condition then error("client: " .. what) end
end

-- write and read back. `read` returns a table, not a string to be parsed,
-- which is the whole argument in design.md 4.4.
check(fs.write(mount_point .. "/sensor", { celsius = 47.2, unit = "C" }),
      "write failed")
check(fs.write(mount_point .. "/note", "hello"), "write of a string failed")

local sensor = fs.read(mount_point .. "/sensor")
check(type(sensor) == "table", "read did not return a table")
check(sensor.celsius == 47.2 and sensor.unit == "C", "read returned the wrong table")
line("client: " .. mount_point .. "/sensor -> " .. sensor.celsius
     .. " " .. sensor.unit .. "  (a table, not a string)")

local entries = fs.list(mount_point)
check(#entries == 2 and entries[1] == "note" and entries[2] == "sensor",
      "list returned the wrong entries")
line("client: " .. mount_point .. " contains " .. table.concat(entries, ", "))

local attrs = fs.getattr(mount_point .. "/note")
check(attrs ~= nil and attrs.size == 5, "getattr returned the wrong size")

-- And the property the milestone is about. The other client mounted the same
-- server somewhere else. That name does not exist here, and the answer is
-- "no such path" rather than "denied": nothing was refused, because there was
-- nothing to refuse.
local other = (mount_point == "/Temporary") and "/files" or "/Temporary"
local value, err = fs.read(other .. "/sensor")
check(value == nil, "the other client's mount point was visible")
check(err:find("no such path") ~= nil, "the wrong error for an unmounted path")
line("client: " .. other .. "/sensor -> " .. tostring(value) .. ", " .. err)

-- An operation the server does not implement is an error, not a crash, and
-- the server keeps serving afterwards.
local ok = fs.read(mount_point)               -- a directory is not readable
check(ok == nil, "reading a directory should have failed")
check(fs.read(mount_point .. "/sensor") ~= nil, "the server stopped serving")

line("client: done")
