-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network
-- systemapps: Kosmos's own applications on the disk, held to this build -
-- and every installed package, held to the server's.
--
--   systemapps                 each one looked at, and brought from the
--                              boot's package server when it is not this
--                              build's
--                              - and each installed package brought
--                              again when its files are not the server's
--
-- **Kosmos's own, too big for the image** (Diego, 15 November 2026:
-- "/Home/System, seen as /Kosmos"): JetSki is 208 MB, so it lives on the
-- disk in /Home/System/Apps/JetSki and every program sees it, read only, as
-- /Kosmos/Apps/JetSki (`ns.SYSTEM_APPS`). A stick's build writes it there
-- with its `package.txt`, so a stick's is its own build's already.
-- **And Kosmos's WebKit** (`docs/mailweb.md` W1), the image JetSki and Mail
-- run in, in /Home/System/WebKit, seen as /Kosmos/WebKit: a `system`
-- package as JetSki is, and brought the same way.
--
-- **A netboot brings the rest of the system and not the disk**, so the
-- copy there is whatever the last stick or netboot left. Started by the
-- window manager at login, as `maild` is, this asks the boot's server
-- (`opt/kosmos/packages`, the Mac) for its index, and every package of kind
-- `system` whose copy here is missing, for other protocols, or of another
-- build is installed from it - fetched to the disk, held to its manifest,
-- swapped in by renames (`packages.install`).
--
-- **Without a server** nothing can be brought, and a copy for other
-- protocols is said, since Kosmos refuses to start its image.

local files = use("/Kosmos/Libraries/files.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local packages = use("/Kosmos/Libraries/packages.lua")

local HERE = "/Home/System/Apps"
local WEBKIT = "/Home/System/WebKit"
local ADDRESS_S = 60                      -- seconds to wait for DHCP's answer
local ASK_EVERY_S = 10                    -- seconds between asking a server that did not answer
local ASK_S = 30 * 60                     -- and how long to go on asking

local function say(line)
  print("systemapps: " .. line)
end

-- The manifest a folder carries, or nil.
local function on_disk(into)
  local text = fs.read(files.join(into, "package.txt"))

  return type(text) == "string" and packages.parse(text)[1] or nil
end

-- Why the copy here is not the one to keep, or nil when it is: `p` is what
-- the server offers, nil without one.
local function stale(m, p)
  if not m then return "not on this disk" end

  if sys.protostamp and m.protocols ~= sys.protostamp then
    return ("another build's, for other protocols (%s; this is %s)")
           :format(tostring(m.protocols), tostring(sys.protostamp))
  end

  if p and (m.build or "") ~= (p.build or "") then
    return ("build %s, and the server's is %s"):format(tostring(m.build), tostring(p.build))
  end

  -- The same build's name with other files in it: a tree rebuilt before it
  -- was committed (`tools/packages.py`, `sums`).
  if p and p.sums and m.sums ~= p.sums then
    return ("build %s with other files (%s; the server's %s)"):format(tostring(m.build),
                                                                     tostring(m.sums), p.sums)
  end

  return nil
end

local server = packages.server()

if not server then
  local folders = {}

  for _, entry in ipairs(fs.list(HERE) or {}) do
    folders[#folders + 1] = files.join(HERE, tostring(type(entry) == "table" and entry.name or entry))
  end

  if fs.getattr(WEBKIT) then folders[#folders + 1] = WEBKIT end

  for _, folder in ipairs(folders) do
    local why = stale(on_disk(folder))

    if why then
      say(("%s is %s, with no server to bring this build's from - write the stick "
           .. "again, or netboot"):format(folder:match("([^/]+)$"), why))
    end
  end

  return
end

-- The network's address first: DHCP answers after login on a netboot.
local tick_hz = (sys.info() or {}).tick_hz or 250
local waited = 0

while not ipv4.given((fs.net_info("/Network") or {}).address) do
  if waited == 0 then say("waiting for an address to ask " .. server) end
  if waited >= ADDRESS_S then
    say(("no address after %d seconds; nothing brought from %s"):format(ADDRESS_S, server))
    return
  end

  sys.sleep(tick_hz)
  waited = waited + 1
end

--
-- **Asked until it answers** (`docs/packages.md` P6). It was asked once, 5 s
-- into the boot, and on 27 November the Mac's package server was not
-- running yet: "connection refused", and the M700 kept JetSki 0.12.105 for
-- the whole boot and refused to start it. So every `ASK_EVERY_S` until
-- `ASK_S` have gone, said once; and the index it answers with is kept
-- (`packages.OFFERED`), which is what the menus offer from.
--
local list, why = packages.index(server)
local asked = 0

while not list do
  if asked == 0 then
    say(("could not ask %s: %s - asking again every %d s"):format(server, tostring(why), ASK_EVERY_S))
  end

  if asked >= ASK_S then
    say(("%s did not answer in %d s: %s; nothing brought"):format(server, ASK_S, tostring(why)))
    return
  end

  sys.sleep(tick_hz * ASK_EVERY_S)
  asked = asked + ASK_EVERY_S
  list, why = packages.index(server)
end

if asked > 0 then say(("%s answered after %d s"):format(server, asked)) end

local failed = false

--
-- **A copy from before it was Kosmos's own**: JetSki was a package that
-- installed into /Home/Apps/JetSki until 0.11.431. Once this build's is in
-- place, a folder of the same name there whose manifest names the same
-- package is that old copy - 208 MB, and a second JetSki in every list -
-- and goes. A folder with any other manifest, or none, is a person's, and
-- stays.
--
local function old_copy(p)
  local folder = files.join("/Home/Apps", tostring(p.into):match("([^/]+)$") or "")
  local m = on_disk(folder)

  if folder ~= "/Home/Apps/" and m and m.name == p.name and m.into ~= p.into then
    local ok, oops = files.remove(folder)

    if ok then
      say(("%s's copy from before it was Kosmos's own, in %s, is gone"):format(p.name, folder))
    else
      say(("%s's old copy in %s stayed: %s"):format(p.name, folder, tostring(oops)))
    end
  end
end

local brought = {}          -- what came in, with what was here before: said at the end

for _, p in ipairs(list) do
  if p.kind == "system" and p.into then
    local reason = stale(on_disk(p.into), p)

    if not reason then
      say(("%s is this build's, %s"):format(p.name, tostring(p.build)))
      old_copy(p)
    elseif sys.protostamp and p.protocols ~= sys.protostamp then
      say(("%s here is %s, and the server's is for other protocols too (%s) - make "
           .. "the packages again from this tree"):format(p.name, reason, tostring(p.protocols)))
      failed = true
    else
      say(("%s here is %s: bringing %d MB from %s"):format(p.name, reason,
                                                           (p.zip or 0) // (1024 * 1024), server))
      local had = on_disk(p.into)
      local ok, oops, word = packages.install(p, server)

      if ok then
        say(("%s is in %s, build %s"):format(p.name, p.into, tostring(p.build)))
        if word ~= "another" then brought[#brought + 1] = { p = p, before = had } end
        old_copy(p)
      else
        say(("%s was not brought: %s"):format(p.name, tostring(oops)))
        failed = true
      end
    end
  end
end

--
-- **And every other installed package** (`docs/packages.md` P5; Diego, 22
-- November 2026: "yes, make it update apps automatically at boot"). Quake
-- III would not start on the M700: its copy was 0.12.66's, made for other
-- protocols, and nobody had typed `install` after the netboot. So each
-- package `/Home/Packages` says is installed is brought again when its
-- files are not the server's - `sums`, one hash over every file's SHA-256,
-- so a new revision that changed nothing in Doom does not fetch Doom, and
-- one for other protocols always differs, its image carrying the stamp.
--
local function differs(m, p)
  if sys.protostamp and m.protocols and m.protocols ~= sys.protostamp then
    return ("made for other protocols (%s; this is %s)"):format(tostring(m.protocols),
                                                                tostring(sys.protostamp))
  end

  if p.sums and m.sums then
    return m.sums ~= p.sums and ("%s, with other files than the server's %s")
                                :format(tostring(m.version), tostring(p.version)) or nil
  end

  -- A manifest from before `sums`: its version is all there is.
  if (m.version or "") ~= (p.version or "") then
    return ("%s, and the server's is %s"):format(tostring(m.version), tostring(p.version))
  end

  return nil
end

for _, p in ipairs(list) do
  local m = p.kind ~= "system" and packages.installed(p.name)

  if m then
    local reason = differs(m, p)

    if not reason then
      say(("%s is the server's, %s"):format(p.name, tostring(p.version)))
    elseif sys.protostamp and p.protocols ~= sys.protostamp then
      say(("%s here is %s, and the server's is for other protocols too (%s) - make "
           .. "the packages again from this tree"):format(p.name, reason, tostring(p.protocols)))
      failed = true
    else
      say(("%s here is %s: bringing %d MB from %s"):format(p.name, reason,
                                                           (p.zip or 0) // (1024 * 1024), server))
      local ok, oops, word = packages.install(p, server)

      if ok then
        say(("%s is in %s, %s"):format(p.name, p.into, tostring(p.version)))
        if word ~= "another" then brought[#brought + 1] = { p = p, before = m } end
      else
        say(("%s was not brought: %s"):format(p.name, tostring(oops)))
        failed = true
      end
    end
  end
end

-- What came in, said once (`packages.announce`): Kosmos's own and the
-- rest together.
packages.announce(brought, ", from " .. server .. ", for this build.")

if failed then sys.exit(1) end
