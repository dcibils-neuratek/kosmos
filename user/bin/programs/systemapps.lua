-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network update permissions
-- systemapps: Kosmos's own applications on the disk, held to this build -
-- and every installed package, held to the server's.
--
--   systemapps                 each one looked at, and brought from the
--                              boot's package server when it is not this
--                              build's
--                              - and each installed package brought
--                              again when its files are not the server's
--   systemapps internet        the same from the released packages, and a
--                              newer Kosmos put on the stick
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
-- **Under Kosmos Launcher** the server is the Launcher, which hands out the
-- Essentials that came with this Kosmos (`opt/kosmos/essentials`). **On a
-- stick updated from a Mac** they are in a folder on this disk
-- (`packages.CARRIED`), which goes once they are in.
--
-- **A release looks on the internet too** (`docs/packages.md` P9), when it
-- starts and once a day, unless the person turned that off in Preferences.
-- It brings what is newer and leaves an app that is open for the next time.
-- When it is off or nothing answers, a release offers the Essentials this
-- disk lacks in a notification, and its button installs them.
--
-- **Any other build without a server** prints which copies it can't start.

local files = use("/Kosmos/Libraries/files.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local packages = use("/Kosmos/Libraries/packages.lua")

local HERE = "/Home/System/Apps"
local WEBKIT = "/Home/System/WebKit"
local ADDRESS_S = 60                      -- seconds to wait for DHCP's answer
local ASK_EVERY_S = 10                    -- seconds between asking a server that did not answer
local ASK_S = 30 * 60                     -- and how long to go on asking

local internet = tostring(args or ""):find("internet", 1, true) ~= nil

-- The released packages are the next to ask, in a process of their own.
local function then_internet()
  if not internet and not packages.server() and packages.automatic() then
    run("/Kosmos/Programs/systemapps.lua", "internet", true)
  end
end

local function say(line)
  print("systemapps: " .. line)
end

local on_disk = packages.in_folder

-- Why the copy here is not the one to keep, or nil when it is: `p` is what
-- the server offers, nil without one.
local function stale(m, p)
  if not m then return "not on this disk" end

  if sys.protostamp and m.protocols ~= sys.protostamp then
    return ("another build's, for other protocols (%s; this is %s)")
           :format(tostring(m.protocols), tostring(sys.protostamp))
  end

  -- With a sum of the files on both, only other files count: a later
  -- commit that built the same bytes is kept.
  if p and p.sums and m.sums == p.sums then return nil end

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

-- "Music and Paint", "JetSki, Music and Paint".
local function joined(names)
  if #names < 2 then return names[1] or "" end

  return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end

-- Offers the Essentials this disk lacks or has from an older Kosmos.
local function offer_essentials()
  local want = packages.essentials_wanted()
  local apps = {}

  for _, m in ipairs(want.older) do
    if (m.section or "") ~= "" then apps[#apps + 1] = m.title or m.name end
  end

  if #want.older + #want.missing == 0 then return end

  say(("offering Essentials: %d older, %d missing"):format(#want.older, #want.missing))

  local title, body = "Kosmos can install its essential apps", "JetSki, Music, Video Player and Paint."

  if #want.older > 0 then
    title = "Your apps need an update"
    body = #apps == 0 and "Some parts of them came with an older Kosmos."
           or ("%s came with an older Kosmos."):format(joined(apps))
  end

  use("/Kosmos/Libraries/notify.lua").post{
    title = title, body = body, alert = true,
    actions = { { "Install", "pkg install essentials" } } }
end

-- An older Kosmos's Essentials, left behind.
local carried = packages.carried()

if carried and use("/Kosmos/Libraries/selfupdate.lua").newer(sys.build().version, carried) then
  files.remove(packages.CARRIED)
end

local handed = packages.handed()
local server = packages.server() or handed

-- What a release says when it can't bring the apps itself.
local function offer()
  local disk = fs.read("/Home/.super")

  if disk and disk.formatted ~= false and disk.blocks then offer_essentials() end
end

if internet then
  if packages.server() or not packages.automatic() then return end

  server = packages.source()
  ADDRESS_S = ASK_S
end

if not server then
  if use("/Kosmos/Libraries/deskbarmenu.lua").release() then
    if packages.automatic() then then_internet() else offer() end
    return
  end

  local folders = {}

  for _, entry in ipairs(fs.list(HERE) or {}) do
    folders[#folders + 1] = files.join(HERE, tostring(type(entry) == "table" and entry.name or entry))
  end

  if fs.getattr(WEBKIT) then folders[#folders + 1] = WEBKIT end

  for _, folder in ipairs(folders) do
    local why = stale(on_disk(folder))

    if why then
      say(("%s is %s, and no server has this build's - write the stick "
           .. "again, or netboot"):format(folder:match("([^/]+)$"), why))
    end
  end

  return
end

-- The network's address first: DHCP answers after login on a netboot.
local tick_hz = (sys.info() or {}).tick_hz or 250
local waited = 0

while server ~= packages.CARRIED and not ipv4.given((fs.net_info("/Network") or {}).address) do
  if waited == 0 then say("waiting for an address to ask " .. server) end
  if waited >= ADDRESS_S then
    say(("no address after %d seconds; nothing brought from %s"):format(ADDRESS_S, server))
    if internet then offer() end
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
--
-- A newer Kosmos is offered, never installed here (`docs/selfupdate.md`): a
-- restart is a person's. It is asked for whether or not there are packages.
-- One started from the network is brought by it, and is not offered another.
--
local on_stick = ((use("/Kosmos/Libraries/selfupdate.lua").state() or {}).place or 0) ~= 0

-- Puts the new Kosmos on the stick and its apps on the disk, and asks for
-- the restart. Without the apps it still starts, and brings them then.
local function bring_kosmos(kosmos)
  local banner = packages.banner()

  local function show(part, got, total)
    banner.show({ title = "Downloading Kosmos " .. kosmos.version, body = part,
                  progress = math.min(1, got / math.max(1, total)) })
  end

  local ok, why = packages.install(kosmos, server, function(got) show("The system", got, kosmos.zip) end)

  if not ok then
    banner.done()
    say("couldn't bring Kosmos " .. kosmos.version .. ": " .. tostring(why))
    return
  end

  local n, missing = packages.fetch_ahead(kosmos, server, function(got, total) show("Its apps", got, total or 0) end)

  banner.done()
  say(n and ("%d of its apps wait for the restart"):format(n)
      or "its apps come after the restart: " .. tostring(missing))

  pcall(function()
    use("/Kosmos/Libraries/notify.lua").post{
      title = "Kosmos " .. kosmos.version .. " is ready", body = "It starts when you restart. " .. (kosmos.about or ""),
      alert = true, actions = { { "Restart", "restart" }, { "Details", "packages kosmos" } } }
  end)

  return n ~= nil
end

-- True when a new Kosmos and its apps are ready for the restart, so the
-- apps of this one stay as they are.
local function look_for_kosmos()
  local kosmos = on_stick and server ~= handed and packages.offer(server)

  if not kosmos then return end

  on_stick = false

  if packages.current(kosmos) then return internet and packages.carried() == kosmos.version end

  say("Kosmos " .. kosmos.version .. " is available")

  if internet then
    return bring_kosmos(kosmos)
  end

  pcall(function()
    use("/Kosmos/Libraries/notify.lua").post{
      title = "Kosmos " .. kosmos.version .. " is available", body = kosmos.about,
      actions = { { "Details", "packages kosmos" } } }
  end)
end

local list, why = packages.index(server)
local asked = 0

if look_for_kosmos() then return end

-- A folder answers once: one that doesn't read is of no use.
if not list and server == packages.CARRIED then
  say(("couldn't use the apps in %s: %s"):format(server, tostring(why)))
  files.remove(server)
  then_internet()
  return
end

while not list do
  if asked == 0 then
    say(("could not ask %s: %s - asking again every %d s"):format(server, tostring(why), ASK_EVERY_S))
  end

  if asked >= ASK_S then
    say(("%s did not answer in %d s: %s; nothing brought"):format(server, ASK_S, tostring(why)))
    if internet then offer() end
    return
  end

  sys.sleep(tick_hz * ASK_EVERY_S)
  asked = asked + ASK_EVERY_S
  list, why = packages.index(server)
  if look_for_kosmos() then return end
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
      say(("couldn't remove %s's old copy in %s: %s"):format(p.name, folder, tostring(oops)))
    end
  end
end

--
-- **What this update brings**, gathered before anything is fetched, so it
-- can be said whole: Kosmos's own whose copy is not this build's, and
-- every installed package whose files are not the server's.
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

-- Why `p`'s copy here is not the one to keep, or nil when it is - asked
-- again of each just before it is fetched, since a click may have brought
-- it meanwhile (`docs/updating.md`, question 2).
local gone = packages.removed()

-- Whether the Launcher's Essentials came in already. A person may have
-- updated an app since, and that newer copy stays.
local settled = server == handed and fs.read(packages.ESSENTIALS_FOR) == sys.build().version

local essential = {}

for name in packages.BUNDLES[1].brings:gmatch("%S+") do essential[name] = true end

-- Whether to leave `p` alone: a released copy that is no newer than the one
-- here, one this disk never had, or one a folder of apps does not hold.
local function leave(p)
  if server == packages.CARRIED then return not fs.getattr(server .. "/" .. p.name .. ".zip") end
  if not internet then return false end

  local m = p.kind == "system" and p.into and on_disk(p.into) or packages.installed(p.name)

  if not m then return not essential[p.name] end

  return m.protocols == sys.protostamp
         and not use("/Kosmos/Libraries/selfupdate.lua").newer(p.version, m.version)
end

local function wanted(p)
  if p.kind == "bundle" or leave(p) then return nil end

  if p.kind == "system" then
    if gone[p.name] then return nil end

    return p.into and stale(on_disk(p.into), not settled and p or nil) or nil
  end

  local m = packages.installed(p.name)

  return m and differs(m, p) or nil
end

local todo, by_name = {}, {}

for _, p in ipairs(list) do
  by_name[p.name] = p

  local reason = wanted(p)

  if reason and internet and packages.in_use(p, by_name) then
    say(p.name .. " is open, so its update waits")
    reason = nil
  end

  if p.kind == "system" and gone[p.name] then
    say(p.name .. " stays out: the person removed it")
  elseif p.kind == "system" and p.into and not reason then
    say(("%s is this build's, %s"):format(p.name, tostring(p.build)))
    old_copy(p)
  elseif p.kind ~= "system" and p.kind ~= "bundle" and packages.installed(p.name) and not reason then
    say(("%s is the server's, %s"):format(p.name, tostring(p.version)))
  elseif reason and sys.protostamp and p.protocols ~= sys.protostamp then
    say(("%s here is %s, and the server's is for other protocols too (%s) - make "
         .. "the packages again from this tree"):format(p.name, reason, tostring(p.protocols)))
    failed = true
  elseif reason then
    todo[#todo + 1] = { p = p, reason = reason,
                        before = p.kind == "system" and on_disk(p.into) or packages.installed(p.name) }
  end
end

--
-- **What others depend on first, then the index's order** (`docs/updating.md`,
-- question 5). The index lists JetSki before WebKit, and Music, Paint and
-- Video before Media, so walked in its order JetSki's new copy was in place
-- before the WebKit it needs, and for that stretch JetSki looked current
-- and failed when opened. `packages.plan` puts what a package stands on
-- before it; only what this update brings is kept from it.
--
local order = todo

do
  local names, here = {}, {}

  for _, t in ipairs(todo) do
    names[#names + 1] = t.p.name
    here[t.p.name] = t
  end

  local plan, why = packages.plan(names, by_name)

  if plan then
    order = {}

    for _, p in ipairs(plan) do
      if here[p.name] then order[#order + 1] = here[p.name] end
    end
  elseif #names > 0 then
    say("couldn't plan the order, so using the index's: " .. tostring(why))
  end
end

--
-- **Said while it happens** (`docs/updating.md`): one banner that stays and
-- fills - "Updating 16 packages", the one coming in with its bytes, how
-- many are done, the bytes of the whole - and a report the window manager
-- reads for the marks on the icons. Both at most four times a second.
--
local notify_ok, notify = pcall(use, "/Kosmos/Libraries/notify.lua")
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
local DETAILS = { "Details", "packages" }
local AGAIN = { "Try Again", "systemapps" }

local items, total = {}, 0

for _, t in ipairs(order) do
  local p = t.p
  local deps = {}

  for d in tostring(p.depends or ""):gmatch("%S+") do deps[#deps + 1] = d:lower() end

  t.item = { name = p.name, bytes = p.zip or 0, state = "waiting", got = 0,
             program = packages.program_of(p), depends = deps,
             title = p.title or p.name }
  items[#items + 1] = t.item
  total = total + (p.zip or 0)
end

local report = { state = "running", list = items }
local banner = packages.banner()
local told_at = 0

local function mb(bytes)
  local m = (bytes or 0) / (1024 * 1024)

  return m >= 10 and ("%d"):format(math.floor(m + 0.5)) or ("%.1f"):format(m)
end

-- "JetSki opens when WebKit is in", for each application clicked while it
-- was still to come (`wm` writes which), until it is in.
local function waiting_lines()
  local text = fs.read(packages.UPDATE_ASKED)
  local lines = {}

  if type(text) ~= "string" then return lines end

  local u = packages.read_update(packages.update_text(report))

  for program in text:gmatch("[^\n]+") do
    for _, it in ipairs(items) do
      if it.program == program and it.state ~= "done" then
        local first = nil

        for _, d in ipairs(it.depends) do
          local dep = u.by_name[d]
          if dep and dep.state ~= "done" then first = dep.title break end
        end

        lines[#lines + 1] = ("%s opens when %s is ready"):format(it.title, first or "it")
      end
    end
  end

  return lines
end

local function tell(now)
  if not now and sys.ticks() - told_at < hz // 4 then return end

  told_at = sys.ticks()
  fs.write(packages.UPDATING, packages.update_text(report))

  if not notify_ok then return end

  local u = packages.read_update(packages.update_text(report))
  local coming = nil

  for _, it in ipairs(items) do
    if it.state == "coming" then coming = it end
  end

  local lines = { coming and ("%s, %s of %s MB"):format(coming.title, mb(coming.got), mb(coming.bytes))
                  or "Asking the package server" }

  for _, l in ipairs(waiting_lines()) do lines[#lines + 1] = l end

  local t = { title = ("Updating %d package%s"):format(#items, #items == 1 and "" or "s"),
              body = table.concat(lines, "\n"),
              progress = u.got / math.max(1, u.total),
              under = { ("%d of %d done"):format(u.done, u.count),
                        ("%s of %s MB"):format(mb(u.got), mb(u.total)) },
              actions = { DETAILS } }

  banner.show(t, true)
end

if #items > 0 then
  say(("%d package%s to bring, %s MB, in this order: %s"):format(#items, #items == 1 and "" or "s",
      mb(total), table.concat((function()
        local n = {}
        for _, it in ipairs(items) do n[#n + 1] = it.name end
        return n
      end)(), ", ")))
  fs.write(packages.UPDATE_ASKED, "")
  tell(true)
  -- The window manager follows the report from now (`D.follow_update`).
  pcall(fs.send, "/Running/wm", { type = "updating", changed = true })
end

local brought = {}          -- what came in, with what was here before: said at the end
local gone_at = nil         -- the package the server stopped answering during

for i, t in ipairs(order) do
  local p, it = t.p, t.item

  if gone_at then
    it.state = "left"
  else
    local reason = wanted(p)

    if not reason then
      -- Brought meanwhile, by a click on it (`wm`'s `pkg install`).
      it.state = "done"
      say(("%s arrived meanwhile, %s"):format(p.name, tostring(p.version or p.build)))
      brought[#brought + 1] = { p = p, before = t.before }
      tell(true)
    else
      say(("%s here is %s: bringing %d MB from %s"):format(p.name, reason,
                                                           (p.zip or 0) // (1024 * 1024), server))
      it.state = "coming"
      tell(true)

      local ok, oops, word = packages.install(p, server, function(got)
        it.got = got or 0
        tell(false)
      end, function() return wanted(p) end)

      if ok and word == "another" then
        -- A click brought it while this one waited on its note.
        it.state, it.got = "done", it.bytes
        say(("%s arrived meanwhile, %s"):format(p.name, tostring(p.version or p.build)))
        brought[#brought + 1] = { p = p, before = t.before }
      elseif ok then
        it.state, it.got = "done", it.bytes
        say(("%s is in %s, %s"):format(p.name, p.into,
            p.kind == "system" and ("build " .. tostring(p.build)) or tostring(p.version)))
        brought[#brought + 1] = { p = p, before = t.before }
        if p.kind == "system" then old_copy(p) end
      else
        it.state = "failed"
        say(("couldn't bring %s: %s"):format(p.name, tostring(oops)))
        failed = true

        -- **The server went: stop** (question 3). Each one after would
        -- wait thirty seconds for a server that is gone.
        if word == "unreachable" then
          gone_at = p
          say(("the package server stopped answering during %s; skipped the %d after it")
              :format(p.name, #order - i))
        end
      end

      tell(true)
    end
  end
end

--
-- **At the end**: the banner gives way to what `packages.announce` posts,
-- kept in the history - or, when some were not brought, to an alert that
-- says which and why, with Try Again and Details, shown under Do Not
-- Disturb as well (question 4): an application that will not open until
-- it is fixed is worth interrupting for.
--
report.state = failed and #items > 0 and "failed" or "over"
if #items > 0 then
  fs.write(packages.UPDATING, packages.update_text(report))
  pcall(fs.send, "/Running/wm", { type = "updating", changed = true })
end
banner.done()

local left = {}

for _, it in ipairs(items) do
  if it.state ~= "done" then left[#left + 1] = it.title end
end

if #left > 0 and notify_ok then
  local why = gone_at and ("The package server stopped answering during %s. "):format(gone_at.title or gone_at.name)
              or "Kosmos couldn't update some packages. "
  local who = #left == 1 and ("%s keeps its old copy and won't open until you update it."):format(left[1])
              or ("%s and %s keep their old copies and won't open until you update them.")
                 :format(table.concat(left, ", ", 1, #left - 1), left[#left])

  notify.post{ title = ("%d of %d packages updated"):format(#items - #left, #items),
               body = why .. who, alert = true, urgent = true,
               actions = { AGAIN, DETAILS } }
  say(("%d of %d brought; not: %s"):format(#items - #left, #items, table.concat(left, ", ")))
else
  -- What came in, said once (`packages.announce`): Kosmos's own and the
  -- rest together.
  packages.announce(brought, server ~= handed and ", from " .. server .. ", for this build." or nil)
  if server == handed then packages.essentials_in() end
end

-- Tried once. What didn't come in is offered from the internet instead.
if server == packages.CARRIED then files.remove(packages.CARRIED) end

then_internet()

if failed then sys.exit(1) end
