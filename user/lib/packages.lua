-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Packages from a package server: the index, a package's manifest, and
-- putting one in place - the one copy `pkg`, `install` and the Packages
-- window share (`docs/packages.md`).
--
--   local packages = use("/Kosmos/Libraries/packages.lua")
--   packages.server()                   the boot's server, or nil
--   packages.source()                   that, or the released packages' address
--   packages.fetch_index(server, opts)  the index's text, its signature checked
--   packages.index(server)              the packages offered, or nil, why
--   packages.offer(server, opts)        the Kosmos offered, as a package
--   packages.installed(name)            what is installed, its manifest, or nil
--   packages.install(p, server)         fetched, checked, put in place
--   packages.plan(names, by_name)       those and what they depend on, in order
--   packages.needed_by(name)            installed packages that depend on it
--   packages.remove(name)               exactly the files it installed
--   packages.command(words, say)        `pkg`, at the prompt: list, install,
--                                       remove, update
--
-- **What a package is**: a zip of its folder with `package.txt` inside - a
-- line a fact, a key, spaces, the value; a file's line its size, its
-- SHA-256 and its path last - written by `tools/packages.py` from the
-- application's own header. The index is every manifest without its files,
-- a package a paragraph.
--
-- **Checked before anything installed is touched**: the manifest's
-- protocols must be this build's (`sys.protostamp`), and every file must
-- have the size and the SHA-256 the manifest gives; a package that fails
-- either is taken away again and nothing installed changes.
-- **Put in place without a moment of nothing there**: unpacked beside the
-- installed folder on the same disk, swapped in by renames, the old one
-- removed. **Kept**: the manifest it was installed from, in /Home/Packages -
-- what is installed, from which version, and every file it put there.

local files = use("/Kosmos/Libraries/files.lua")
local clock = use("/Kosmos/Libraries/clock.lua")

--
-- **The network's libraries when they are wanted**, not when this is: the
-- Deskbar's menu reads what is offered (`offered_apps`) and never fetches,
-- and should not carry HTTP and zip to do it.
--
local network = {}

function network.http() return use("/Kosmos/Libraries/http.lua") end
function network.download() return use("/Kosmos/Libraries/download.lua") end
function network.crypto() return use("/Kosmos/Kits/crypto") end
function network.update() return use("/Kosmos/Libraries/selfupdate.lua") end
function network.zip() return use("/Kosmos/Libraries/zip.lua") end
function network.deskbarmenu() return use("/Kosmos/Libraries/deskbarmenu.lua") end
function network.prefs() return use("/Kosmos/Libraries/prefs.lua") end

local loaded = {}

local function lib(name)
  loaded[name] = loaded[name] or network[name]()
  return loaded[name]
end

local packages = {}

packages.KEPT = "/Home/Packages"

--
-- **The server's index, kept** (`docs/packages.md` P6, install on request):
-- written each time the index is read, so the Deskbar's menu, the launcher
-- pad and the dock can show what the server offers without asking it - a
-- server gone quiet is a list a little old, never a menu that waits. Not in
-- `KEPT`, whose every file is an installed package's manifest.
--
packages.OFFERED = "/Home/System/offered.txt"

-- The packages a person removed, a name a line. A bundle and the update at
-- login leave these out until the person installs them again.
packages.REMOVED = "/Home/System/removed.txt"

-- The Kosmos whose Essentials came in last. The same Essentials can serve two
-- versions, so their own version can't say it.
packages.ESSENTIALS_FOR = "/Home/System/essentials.txt"

--
-- The bundles (`docs/packages.md` P8). A bundle is a package of kind `bundle`
-- with no files of its own, and what it brings is its `depends`.
-- `tools/packages.py` reads this table, one bundle to two lines, and leaves
-- out what it did not build. The first is Essentials, which every Kosmos
-- should have and each release carries.
--
packages.BUNDLES = {
  { name = "essentials", title = "Essentials", about = "The apps every Kosmos should have",
    brings = "jetski webkit music media video paint ntfs" },
  { name = "games", title = "Games", about = "Classic games, and a Super Nintendo for your own",
    brings = "doom quake snes quake3" },
  { name = "developer-tools", title = "Developer", about = "What you need to write programs in C and JavaScript",
    brings = "developer jsc" },
}

-- The boot's package server, `opt/kosmos/packages` - the Mac, named by
-- `make netboot` - or nil.
function packages.server()
  local s = sys.boot and sys.boot("opt/kosmos/packages") or nil

  return (type(s) == "string" and s ~= "") and s or nil
end

-- A folder on this disk with the packed Essentials of a Kosmos: its signed
-- list, and a zip for each package. Updating a stick puts it there.
packages.CARRIED = "/Home/System/Essentials"

-- The version of Kosmos that folder is for, or nil.
function packages.carried()
  local text = fs.read(packages.CARRIED .. "/index.txt")

  return type(text) == "string" and (packages.parse(text)[1] or {}).version or nil
end

-- Where this version's Essentials come from without the internet: Kosmos
-- Launcher's address, the folder above, or nil.
function packages.handed()
  local s = sys.boot and sys.boot("opt/kosmos/essentials") or nil

  if type(s) == "string" and s ~= "" then return s end

  return packages.carried() == sys.build().version and packages.CARRIED or nil
end

local function is_folder(server)
  return server:sub(1, 1) == "/"
end

--
-- The packages released for everyone (`docs/packages.md` P7). They are on
-- GitHub, in a release named after the processor and the protocols, so a
-- machine only sees packages it can run. `KEY` is the public half of the
-- key their index is signed with. While it is empty there is no address.
--
packages.RELEASED = "https://github.com/dcibils-neuratek/kosmos/releases/download/packages-%s-%s"
packages.KEY = "93540b62c514ee4e3a54a185ea4cc01cbb43f85df670ea6f4ddf1e7ca3d9c7f5"
packages.REDIRECTS = 5

-- And Kosmos itself, the same for every protocol, since a new one may speak
-- others (`docs/selfupdate.md`).
packages.RELEASED_KOSMOS = "https://github.com/dcibils-neuratek/kosmos/releases/download/kosmos-x86_64"

-- The released packages for the protocols `stamp`. A boot can name another
-- address, for a test (`opt/kosmos/released`).
function packages.released(stamp)
  local named = sys.boot and sys.boot("opt/kosmos/released")

  if type(named) == "string" and named ~= "" then return "http://" .. named end

  local arch = (fs.read("/Devices/cpu") or {}).arch

  if packages.KEY == "" or not arch or not stamp then return nil end

  return packages.RELEASED:format((arch:gsub("-", "_")), stamp)
end

function packages.source()
  return packages.server() or packages.released(sys.protostamp)
end

-- Whether this Kosmos looks for updates by itself: a release, unless the
-- person turned it off in Preferences.
function packages.automatic()
  return lib("deskbarmenu").release() and lib("prefs").read("updates").automatic ~= false
end

-- What to call a server in a sentence a person reads.
function packages.name_of(server)
  return server:match("^%a+://([^/]+)") or server
end

local function base(server)
  return server:find("://", 1, true) and (server:gsub("/+$", "")) or "http://" .. server
end

--
-- The key a server's index has to be signed with, or nil when it needs no
-- signature. A boot can name one (`opt/kosmos/packages-key`). A full address
-- and Kosmos Launcher's always need one, and a plain `address:port`, on the
-- local network, does not. A folder on this disk needs one in a release.
--
local function key_for(server)
  local named = sys.boot and sys.boot("opt/kosmos/packages-key")

  if type(named) == "string" and named ~= "" then return named end

  if is_folder(server) then
    return sys.boot and sys.boot("opt/kosmos/release") == "1" and packages.KEY or nil
  end

  return (server:find("://", 1, true) or server == packages.handed()) and packages.KEY or nil
end

--
-- **A manifest or an index, read**: a list of packages, each its facts by
-- key and, for a manifest, `files`, each `{ path, size, sha }`. Paragraphs
-- are packages; `#` starts a comment.
--
function packages.parse(text)
  local out, cur = {}, nil

  for line in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
    if line:match("^%s*$") then
      cur = nil
    elseif not line:match("^#") then
      local key, value = line:match("^(%S+)%s*(.-)%s*$")

      if key then
        if not cur then
          cur = { files = {} }
          out[#out + 1] = cur
        end

        if key == "file" then
          local size, sha, path = value:match("^(%d+)%s+(%x+)%s+(.+)$")

          if path then
            cur.files[#cur.files + 1] = { path = path, size = tonumber(size), sha = sha:lower() }
          end
        else
          cur[key] = value
        end
      end
    end
  end

  for _, p in ipairs(out) do
    p.bytes, p.zip = tonumber(p.bytes) or 0, tonumber(p.zip) or 0
    p.needs = p.needs or ""
    p.depends = p.depends or ""
  end

  return out
end

-- A small file from the server. Redirects are followed, because GitHub keeps
-- a release's files at another address, but never from https to http.
local function get(server, name, opts)
  if is_folder(server) then
    local text = fs.read(server .. "/" .. name)

    if type(text) == "string" then return text end

    return nil, server .. " has no " .. name
  end

  local address = base(server) .. "/" .. name

  for _ = 0, packages.REDIRECTS do
    local reply, why = lib("http").get(address, opts)

    if not reply then return nil, tostring(why) end

    local status, head, body = lib("http").parse(reply)

    if status == 200 then return body end

    local to = status >= 300 and status < 400 and head:match("\n[Ll]ocation:%s*(%S+)")

    if not to or not to:find("^https?://")
       or (address:find("^https:") and not to:find("^https:")) then
      return nil, ("the server said %d for %s"):format(status, name)
    end

    address = to
  end

  return nil, "the server sent " .. name .. " round in circles"
end

-- `name`.txt, held to `name`.sig when there is a `key`.
local function signed(server, name, key, opts)
  local text, why = get(server, name .. ".txt", opts)

  if not text then return nil, why end

  if key then
    local signature = get(server, name .. ".sig", opts)

    if not signature or not lib("crypto").signed(text, (signature:gsub("%s+$", "")), key) then
      return nil, "Kosmos did not sign its list of packages", "unsigned"
    end
  end

  return text
end

--
-- The index's text, or nil, why, and "unsigned" when it came without the
-- signature it needs. The signature is `index.sig`, in hexadecimal, over
-- the index's bytes. `opts` are `http.get`'s, `pause` among them.
--
function packages.fetch_index(server, opts)
  return signed(server, "index", key_for(server), opts)
end

-- Where a server keeps the Kosmos it offers.
local function kosmos_at(server)
  return server == packages.released(sys.protostamp) and server:find("^https:") and packages.RELEASED_KOSMOS
         or server
end

--
-- The Kosmos `server` offers, as a package called `kosmos`, or nil and why:
-- none is offered, or no stick here has room for one. Always signed, by any
-- server.
--
function packages.offer(server, opts)
  local room, why = lib("update").room(opts and opts.pause)

  if not room then return nil, why end

  local text

  text, why = signed(kosmos_at(server), "kosmos", key_for(server) or packages.KEY, opts)

  if not text then return nil, why end

  local p = packages.parse(text)[1]

  if not p or p.name ~= "kosmos" or not p.version or p.zip == 0 or #(p.sha256 or "") ~= 64 then
    return nil, "it does not describe the Kosmos it offers"
  end

  p.into = nil
  return p
end

function packages.index(server)
  local text, why = packages.fetch_index(server)

  if not text then return nil, why end

  local list, by_name = packages.parse(text), {}

  for _, p in ipairs(list) do by_name[p.name] = p end

  -- The Launcher hands out Essentials alone, and a menu offers more.
  if server ~= packages.handed() then
    files.make_folder(files.parent(packages.OFFERED))
    fs.write(packages.OFFERED, text)
  end

  return list, by_name
end

--
-- **What is installed**: the manifest kept when it was, or nil. A record
-- from before manifests - one line, the build - is said as that build.
--
function packages.installed(name)
  if name == "kosmos" then return { name = name, version = sys.build().version, files = {} } end

  local kept = fs.read(packages.KEPT .. "/" .. name)

  if type(kept) ~= "string" then return nil end

  local m = packages.parse(kept)[1]

  if m and m.version then return m end

  return { name = name, version = kept:gsub("%s+$", ""), files = {} }
end

-- What a person removed, as a set of names.
function packages.removed()
  local out = {}

  for name in tostring(fs.read(packages.REMOVED) or ""):gmatch("%S+") do out[name] = true end

  return out
end

-- Writes down that a person removed `name`, or that it is back.
local function set_removed(name, gone)
  local set, names = packages.removed(), {}

  if (set[name] or false) == gone then return end

  set[name] = gone or nil
  for n in pairs(set) do names[#names + 1] = n end
  table.sort(names)
  files.make_folder(files.parent(packages.REMOVED))
  fs.write(packages.REMOVED, #names > 0 and table.concat(names, "\n") .. "\n" or "")
end

local function by_kept_name()
  local out = {}

  for _, q in ipairs(packages.kept_index()) do out[q.name] = q end

  return out
end

--
-- What bundle `p` still has to bring: each package it names that is not here
-- as the server offers it, and that the person did not remove. `by_name` is
-- the index's, the kept one when not given.
--
function packages.missing(p, by_name)
  local gone, out = packages.removed(), {}

  by_name = by_name or by_kept_name()

  for name in p.depends:gmatch("%S+") do
    local q = by_name[name]

    if q and not gone[name] and not packages.current(q) then out[#out + 1] = q end
  end

  return out
end

-- Writes down that this Kosmos has its Essentials.
function packages.essentials_in()
  files.make_folder(files.parent(packages.ESSENTIALS_FOR))
  fs.write(packages.ESSENTIALS_FOR, sys.build().version)
end

-- The manifest in the folder `into`, or nil.
function packages.in_folder(into)
  local text = fs.read(files.join(into, "package.txt"))

  return type(text) == "string" and packages.parse(text)[1] or nil
end

-- Kosmos's own packages on this disk, by name, from the manifest in each
-- folder. A stick's build lays them without a record in `packages.KEPT`.
local function own()
  local out = {}

  for _, root in ipairs{ "/Home/System/Apps", "/Home/System" } do
    for _, entry in ipairs(fs.list(root) or {}) do
      local m = packages.in_folder(files.join(root, tostring(type(entry) == "table" and entry.name or entry)))

      if m and m.name then out[m.name] = m end
    end
  end

  return out
end

--
-- The Essentials this disk lacks or has from an older Kosmos, less what the
-- person removed: names in `missing`, manifests in `older`. It asks no
-- server.
--
function packages.essentials_wanted()
  local gone, here, out = packages.removed(), own(), { missing = {}, older = {} }
  local this = sys.build().version

  for name in packages.BUNDLES[1].brings:gmatch("%S+") do
    local m = here[name]

    if gone[name] then
      -- Left out.
    elseif not m then
      out.missing[#out.missing + 1] = name
    elseif lib("update").newer(this, m.version) or (sys.protostamp and m.protocols ~= sys.protostamp) then
      out.older[#out.older + 1] = m
    end
  end

  if fs.read(packages.ESSENTIALS_FOR) == this then out.older = {} end

  return out
end

--
-- Downloads the apps that go with `kosmos`, a Kosmos that starts next, into
-- `packages.CARRIED`: every one here that its list has other files for. They
-- go in when it starts. Returns how many, or nil and why.
--
function packages.fetch_ahead(kosmos, server, progress)
  local from = server == packages.released(sys.protostamp) and packages.released(kosmos.protocols) or server
  local key = key_for(from)
  local text, why = signed(from, "index", key)

  if not text then return nil, why end

  local list, here, n = packages.parse(text), own(), 0

  if not list[1] or list[1].version ~= kosmos.version then
    return nil, "the server has no apps for it yet"
  end

  files.remove(packages.CARRIED)
  files.make_folder(packages.CARRIED)

  for _, p in ipairs(list) do
    local m = here[p.name] or packages.installed(p.name)

    if m and p.kind ~= "bundle" and m.sums ~= p.sums then
      local ok, oops = lib("download").file(base(from) .. "/" .. p.name .. ".zip",
                                            packages.CARRIED .. "/" .. p.name .. ".zip",
                                            { size = p.zip, sha256 = p.sha256, progress = progress })

      if not ok then
        files.remove(packages.CARRIED)
        return nil, oops
      end

      n = n + 1
    end
  end

  -- The list last: without it the folder is not used.
  if key then fs.write(packages.CARRIED .. "/index.sig", (get(from, "index.sig"))) end
  fs.write(packages.CARRIED .. "/index.txt", text)
  return n
end

-- Whether `p`, or an app that needs it, is open.
function packages.in_use(p, by_name)
  local open = {}

  for _, q in ipairs(sys.processes()) do
    if not q.exited then open[q.name] = true end
  end

  for _, other in pairs(by_name) do
    local _, folder = packages.program_of(other)

    if folder and open[folder:lower()]
       and (other == p or (" " .. (other.depends or "") .. " "):find(" " .. p.name .. " ", 1, true)) then
      return true
    end
  end

  return false
end

-- Whether what is installed is what is offered. With a sum of their files
-- on both, that and the protocols decide, so a package rebuilt the same by
-- a later version or commit is not taken again. A package with no kept
-- manifest is held to the one in its folder: a stick writes JetSki and
-- WebKit into /Home/System with theirs and keeps none in `KEPT`.
function packages.current(p)
  if p.name == "kosmos" then
    return not lib("update").newer(p.version, sys.build().version) or lib("update").ready()
  end

  if p.kind == "bundle" then return #packages.missing(p) == 0 end

  local m = packages.installed(p.name)

  if not m and p.into then
    local text = fs.read(files.join(p.into, "package.txt"))

    m = type(text) == "string" and packages.parse(text)[1] or nil
  end

  if m == nil then return false end

  if m.sums and p.sums then
    return m.sums == p.sums and (m.protocols or "") == (p.protocols or "")
  end

  return m.version == p.version and (m.build or "") == (p.build or "")
         and (p.sums == nil or m.sums == p.sums)
end

--
-- **Every file as its manifest says**, in `folder`: its size, and its
-- SHA-256 by the Crypto Kit. Nil and the first that is not.
--
local function verify(folder, manifest)
  for _, f in ipairs(manifest.files) do
    local size, sha = lib("download").sum(files.join(folder, f.path))

    if not size then return nil, f.path .. " is missing" end
    if size ~= f.size then
      return nil, ("%s is %d bytes, not %d"):format(f.path, size, f.size)
    end
    if sha ~= f.sha then
      return nil, f.path .. " is damaged: its SHA-256 differs"
    end
  end

  return true
end

--
-- **One package installed by one process at a time** (`docs/packages.md`
-- P6). The boot's update (`systemapps`) and a click on an offered
-- application (`wm`'s `pkg install`) can ask for the same package at once,
-- and both would download beside `into` and move its folders about: two
-- `.zip`s written over each other, one install's `.new` removed as the
-- other's leftover. So whoever installs a package holds a note in
-- `/Temporary/packages` - a word of its own, the bytes come, and when it
-- last said so - and a second asker waits for it, showing those bytes as
-- its own, and then finds the package current and has nothing to do. A
-- note not touched for `BUSY_QUIET_S` is one whose installer died, and is
-- taken over. /Temporary is in memory, so a boot never finds an old one.
--
packages.BUSY = "/Temporary/packages"
packages.BUSY_QUIET_S = 120

local function busy_note(name)
  return packages.BUSY .. "/" .. name .. ".busy"
end

local function read_busy(name)
  local text = fs.read(busy_note(name))

  if type(text) ~= "string" then return nil end

  local word, got, at = text:match("^(%S+) (%d+) (%-?%d+)")

  return word and { word = word, got = tonumber(got), at = tonumber(at) } or nil
end

local function write_busy(name, word, got)
  fs.write(busy_note(name), ("%s %d %d\n"):format(word, got or 0, sys.ticks()))
end

local tick_hz

local function nap()
  tick_hz = tick_hz or (sys.info and sys.info().tick_hz) or 250
  sys.sleep(math.max(1, tick_hz // 4))
end

-- Holds `name`'s note, waiting while another process holds it. True when
-- this one holds it; false when another held it and has finished, which
-- the caller follows by asking whether the package is current now.
function packages.hold(name, progress)
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
  local word = ("%x-%x"):format(sys.ticks(), math.random(0, 0x7fffffff))
  local waited = false

  files.make_folder(packages.BUSY)

  while true do
    local held = read_busy(name)

    if not held or sys.ticks() - held.at > packages.BUSY_QUIET_S * hz then
      write_busy(name, word, 0)
      nap()                                    -- two who wrote at once: one word stays

      held = read_busy(name)

      if held and held.word == word then return true, word end
    else
      if not waited then
        print(("packages: another program is installing %s - waiting for it"):format(name))
        waited = true
      end

      if progress then progress(held.got) end

      nap()

      if not fs.getattr(busy_note(name)) then return false end
    end
  end
end

function packages.let_go(name, word)
  local held = read_busy(name)

  if held and held.word == word then files.remove(busy_note(name)) end
end

--
-- **One package fetched, checked and put in place.** True, or nil and why -
-- and only one process at it at a time (`packages.hold`, above). `still`,
-- when given, is asked once the package is this one's to install: false when
-- another brought it since the caller looked, and nothing is fetched.
--
function packages.install(p, server, progress, still)
  local mine, word = packages.hold(p.name, progress)

  if not mine then
    -- The other installer finished: current now, or it failed and this
    -- tries again, holding the note itself.
    local m = packages.installed(p.name)

    if m and packages.current(p) then return true, m, "another" end

    return packages.install(p, server, progress, still)
  end

  if still and not still() then
    packages.let_go(p.name, word)
    return true, packages.installed(p.name), "another"
  end

  local quarter = ((fs.read("/Devices/cpu") or {}).counter_hz or 4) // 4
  local told = sys.ticks()

  local ok, a, b, c = pcall(packages.install_held, p, server, function(got)
    -- The bytes, for anyone waiting - at most four times a second - and
    -- the note's time with them, which is what says this one is alive.
    if sys.ticks() - told >= quarter then
      told = sys.ticks()
      write_busy(p.name, word, got)
    end

    if progress then progress(got) end
  end)

  packages.let_go(p.name, word)

  if not ok then return nil, tostring(a), "other" end

  return a, b, c
end

--
-- **Why an install failed, in one word** (`docs/packages-redesign.md`,
-- question 4), the third thing `install` returns beside its sentence - so
-- the Packages window chooses what to say by a word and never by reading
-- this file's English:
--
--   unreachable     the download did not come
--   damaged         it came, and would not open or is not what was made
--   other-version   it was made for another Kosmos's protocols
--   space           the disk had no room for it
--   other           anything else: a folder that would not move
--
local function written(oops)
  return tostring(oops):lower():find("full", 1, true) and "space" or "other"
end

function packages.install_held(p, server, progress)
  if p.name == "kosmos" then return lib("update").bring(p, base(kosmos_at(server)), progress) end

  local fresh, old, archive = p.into .. ".new", p.into .. ".old", p.into .. ".zip"

  -- Onto the disk as it arrives, beside where it goes as `.new` and `.old`
  -- are, never a Lua string: JetSki's is 72 MB, and a region reaches a
  -- disk's file and not /Temporary. A leftover archive is another build's,
  -- and would be resumed, so it goes.
  files.make_folder(files.parent(p.into))
  if fs.getattr(archive) then files.remove(archive) end

  -- With a signed index, the sum it gives is what makes the zip trusted.
  if key_for(server) and not (p.sha256 and p.sha256:match("^%x+$") and #p.sha256 == 64) then
    return nil, "the signed list has no SHA-256 for it", "damaged"
  end

  local ok, oops, wrong

  if is_folder(server) then
    archive = server .. "/" .. p.name .. ".zip"

    local size, sum = lib("download").sum(archive)

    ok = size ~= nil and sum == p.sha256
    oops, wrong = archive .. (size and " is damaged" or " is missing"), "wrong"
  else
    ok, oops, wrong = lib("download").file(base(server) .. "/" .. p.name .. ".zip", archive,
                                 { size = (p.zip or 0) > 0 and p.zip or nil,
                                   sha256 = p.sha256, progress = progress })
  end

  if not ok then
    if fs.getattr(archive) then files.remove(archive) end

    -- A server's refusal ends at its status: the page it sent with it is
    -- HTML, and was said whole on a button and in a window.
    oops = tostring(oops)
    return nil, oops:match("^(.-answered %d+)") or oops,
           wrong == "wrong" and "damaged"
           or oops:find("couldn't write", 1, true) and written(oops) or "unreachable"
  end

  -- Leftovers of an install that stopped halfway, first.
  if fs.getattr(fresh) then files.remove(fresh) end
  if fs.getattr(old) then files.remove(old) end

  ok, oops = lib("zip").extract{ from = archive, into = fresh }
  files.remove(archive)

  if not ok then return nil, "couldn't open it: " .. tostring(oops), "damaged" end

  -- **Its manifest, held to this build and to its files.**
  local text = fs.read(files.join(fresh, "package.txt"))
  local manifest = type(text) == "string" and packages.parse(text)[1] or nil
  local refused, word = nil, "damaged"

  if not manifest or manifest.name ~= p.name then
    refused = "it has no manifest with its name"
  elseif sys.protostamp and manifest.protocols ~= sys.protostamp then
    word = "other-version"
    refused = ("it needs other protocols (%s; this Kosmos has %s) - build its "
               .. "package again from this tree"):format(tostring(manifest.protocols),
                                                         tostring(sys.protostamp))
  else
    local whole, why = verify(fresh, manifest)

    if not whole then refused = why end
  end

  if refused then
    files.remove(fresh)
    return nil, refused, word
  end

  if fs.getattr(p.into) then
    ok, oops = files.move(p.into, old)
    if not ok then
      files.remove(fresh)
      return nil, "couldn't move the installed one: " .. tostring(oops), written(oops)
    end
  end

  ok, oops = files.move(fresh, p.into)

  if not ok then
    if fs.getattr(old) then files.move(old, p.into) end
    return nil, "couldn't put the new one in place: " .. tostring(oops), written(oops)
  end

  if fs.getattr(old) then files.remove(old) end

  -- What it declares was shown before it was installed, so it is allowed
  -- that, for these files (`docs/security.md` D7).
  local noted, unnoted = fs.permit("install", p.into)

  if not noted then print("packages: no permissions noted for " .. p.name .. ": " .. tostring(unnoted)) end

  files.make_folder(packages.KEPT)
  fs.write(packages.KEPT .. "/" .. p.name, text)
  fs.setattr(packages.KEPT .. "/" .. p.name,
             { type = "package", version = manifest.version, installed = (clock.now() or {}).epoch })
  set_removed(p.name, false)
  return true, manifest
end

local function words_of(text)
  local out = {}

  for w in tostring(text or ""):gmatch("%S+") do out[#out + 1] = w:lower() end

  return out
end

--------------------------------------------------------------------------
-- **Install on request** (`docs/packages.md` P6; Diego, 27 November 2026:
-- "so i might have the jetski icon but its not really installed (we might
-- need to add a marker to it like a small arrow that needs to be
-- downloaded) so upon clicking it will download from the packages server
-- the first time"). Read from the kept index, never the server.
--------------------------------------------------------------------------

-- What the kept index offers, or an empty list.
function packages.kept_index()
  local text = fs.read(packages.OFFERED)

  return type(text) == "string" and packages.parse(text) or {}
end

--
-- **The program a package's application is started by**: `Doom/doom.lua`
-- in its folder, as `filetypes.installed` finds it, and Kosmos's own seen
-- through `/Kosmos/Apps` (`ns.SYSTEM_APPS`). Nil for a package a person
-- does not open - WebKit, JSC - whose manifest names no section.
--
function packages.program_of(p)
  if not p.into or (p.section or "") == "" then return nil end

  local folder = p.into:match("([^/]+)$")

  if not folder then return nil end

  if p.into:find("^/Home/System/Apps/") then
    return "/Kosmos/Apps/" .. folder .. "/" .. folder:lower() .. ".lua", folder
  end

  return p.into .. "/" .. folder:lower() .. ".lua", folder
end

--
-- **What a click brings, in bytes**: the package's zip and each dependency's
-- that is not already current. `by_name` the kept index's, read when not
-- given.
--
function packages.to_bring(p, by_name)
  by_name = by_name or by_kept_name()

  if p.kind == "bundle" then
    local sum = 0

    for _, q in ipairs(packages.missing(p, by_name)) do sum = sum + (q.zip or 0) end

    return sum
  end

  local bytes = p.zip or 0

  for _, dep in ipairs(words_of(p.depends)) do
    local d = by_name[dep]

    if d and not packages.current(d) then bytes = bytes + (d.zip or 0) end
  end

  return bytes
end

--
-- **The applications offered and not here**: each `{ name, folder,
-- program, title, icon, section, bytes }`, `bytes` what a click brings -
-- its zip and every dependency's not already current. `store` answers
-- `getattr`, `fs` on the machine.
--
function packages.offered_apps(store)
  store = store or fs

  local list, by_name, out = packages.kept_index(), {}, {}

  for _, p in ipairs(list) do by_name[p.name] = p end

  for _, p in ipairs(list) do
    local program, folder = packages.program_of(p)

    if program and not store.getattr(program) then
      out[#out + 1] = { name = p.name, folder = folder, program = program,
                        title = p.title, icon = p.icon, section = p.section,
                        bytes = packages.to_bring(p, by_name) }
    end
  end

  return out
end

--
-- **The package a program or a name is**: what `wm` asks when a launch
-- names something that is not here, or here for other protocols. A path is
-- compared with each package's program, a bare name with its own and with
-- its program's short name - `jetski`.
--
function packages.for_program(name)
  name = tostring(name or "")

  for _, p in ipairs(packages.kept_index()) do
    local program = packages.program_of(p)

    if program then
      local short = program:match("([^/]+)%.lua$")

      if program == name or (not name:find("/", 1, true)
                             and (p.name == name:lower() or short == name:lower())) then
        return p, program
      end
    end
  end

  return nil
end

--
-- **Whether an application here was made for another Kosmos**: its
-- folder's manifest names protocols that are not this system's. A folder
-- with no manifest - a person's own application - is never stale.
--
function packages.stale(program)
  -- Only an application with a folder of its own can carry a manifest:
  -- `/Home/Apps/Doom/doom.lua`, `/Kosmos/Apps/JetSki/jetski.lua`.
  local folder = tostring(program or ""):match("^(.*/Apps/[^/]+)/[^/]+%.lua$")
  local text = folder and fs.read(folder .. "/package.txt")
  local m = type(text) == "string" and packages.parse(text)[1] or nil

  return m ~= nil and sys.protostamp ~= nil and m.protocols ~= nil
         and m.protocols ~= sys.protostamp
end

-- One file or one empty folder gone, as `files.remove` deletes each.
local function delete(path)
  return fs.send(path, { type = "delete" })
end

--
-- **What to install, in order**: each name and what it depends on, the
-- dependencies first, each once - and nothing already installed at the
-- version offered unless it was asked for by name. A bundle brings what it
-- names, less what the person removed, and has nothing to install itself. Nil
-- and why for a name or a dependency the server does not offer, or a circle
-- of them.
--
function packages.plan(names, by_name)
  local out, placed, visiting = {}, {}, {}
  local gone = packages.removed()

  local function visit(name, asked)
    if placed[name] then return true end
    if visiting[name] then return nil, name .. " depends on itself, through others" end

    local p = by_name[name]

    if not p then return nil, name .. " - the server offers no such package" end

    visiting[name] = true

    for _, dep in ipairs(words_of(p.depends)) do
      local left_out = p.kind == "bundle" and gone[dep]
      local ok, why = left_out or visit(dep, false)

      if not ok then return nil, ("%s needs %s: %s"):format(name, dep, why) end
    end

    visiting[name] = nil
    placed[name] = true

    if p.kind ~= "bundle" and (asked or not packages.current(p)) then out[#out + 1] = p end

    return true
  end

  for _, name in ipairs(names) do
    local ok, why = visit(name, true)

    if not ok then return nil, why end
  end

  return out
end

-- Whether `p` and everything it depends on are here as the server offers
-- them. Dependencies the kept index cannot answer for are not counted.
function packages.whole(p)
  if not packages.current(p) then return false end

  local plan = packages.plan({ p.name }, by_kept_name())

  return plan == nil or #plan == 1
end

--------------------------------------------------------------------------
-- **The update at login, reported** (`docs/updating.md`). `systemapps`
-- writes where it is to `UPDATING` - the whole file each time, a line a
-- package - and whoever wants to show it reads it: the window manager for
-- the marks on the icons and a click on one still to come, Quick settings
-- for its row. One writer, one shape, one reader's function (`read_update`).
--
--   update running|over|failed
--   package NAME BYTES STATE GOT PROGRAM DEPENDS TITLE...
--
-- STATE is `waiting`, `coming` (GOT bytes of BYTES so far), `done`,
-- `failed`, or `left` - not tried, since the server went before it.
-- PROGRAM is what opens it, `-` for none; DEPENDS the names it stands on,
-- with commas, `-` for none. /Temporary is in memory, so a boot never finds
-- an old one.
--------------------------------------------------------------------------

packages.UPDATING = "/Temporary/updating.txt"

-- And the applications a person clicked while they were still to come,
-- a program a line, written by the window manager: the banner says each
-- opens when what it waits for is in.
packages.UPDATE_ASKED = "/Temporary/updating-asked.txt"

function packages.update_text(u)
  local out = { "update " .. tostring(u.state or "running") }

  for _, it in ipairs(u.list or {}) do
    local deps = it.depends and #it.depends > 0 and table.concat(it.depends, ",") or "-"

    out[#out + 1] = ("package %s %d %s %d %s %s %s"):format(it.name, it.bytes or 0, it.state,
                                                          it.got or 0, it.program or "-", deps,
                                                          it.title or it.name)
  end

  return table.concat(out, "\n") .. "\n"
end

-- The report read back: `{ state, list, by_name, count, done, total, got }`
-- with `got` the bytes of the whole update come so far; nil without one.
function packages.read_update(text)
  if type(text) ~= "string" then return nil end

  local state = text:match("^update (%a+)")

  if not state then return nil end

  local u = { state = state, list = {}, by_name = {}, count = 0, done = 0, total = 0, got = 0 }

  for line in text:gmatch("[^\n]+") do
    local name, bytes, st, got, program, deps, title =
      line:match("^package (%S+) (%d+) (%a+) (%d+) (%S+) (%S+) (.*)$")

    if name then
      local it = { name = name, bytes = tonumber(bytes), state = st, got = tonumber(got),
                   program = program ~= "-" and program or nil, depends = {}, title = title }

      if deps ~= "-" then
        for d in deps:gmatch("[^,]+") do it.depends[#it.depends + 1] = d end
      end

      u.list[#u.list + 1] = it
      u.by_name[name] = it
      u.count = u.count + 1
      u.total = u.total + it.bytes

      if st == "done" then
        u.done = u.done + 1
        u.got = u.got + it.bytes
      elseif st == "coming" then
        u.got = u.got + math.min(it.got, it.bytes)
      end
    end
  end

  return u
end

--
-- **What each application's icon wears** while the update runs: by its
-- program, a fraction from 0 to 1 while it or what it stands on comes in -
-- counted over both, so JetSki's ring is mostly WebKit's bytes - `waiting`
-- while none of that has started, `stale` once the update failed and left
-- it as it was (P6's amber arrow), and nothing once it is in.
--
-- `others` is what `packages.standing_on` answers: applications the update
-- does not bring, marked while something they depend on comes in.
--
local function in_mb(bytes)
  local m = (bytes or 0) / (1024 * 1024)

  return m >= 10 and ("%d"):format(math.floor(m + 0.5)) or ("%.1f"):format(m)
end

packages.in_mb = in_mb

function packages.update_marks(u, others)
  local marks, words = {}, {}

  if not u then return marks, words end

  local list = table.move(u.list, 1, #u.list, 1, {})

  if u.state == "running" then
    for _, it in ipairs(others or {}) do list[#list + 1] = it end
  end

  for _, it in ipairs(list) do
    if it.program then
      local seen, bytes, got = {}, 0, 0
      local started, failed, all_done = false, false, true

      local function add(one)
        if not one or seen[one.name] then return end

        seen[one.name] = true
        bytes = bytes + one.bytes

        if one.state == "done" then got, started = got + one.bytes, started or one.bytes > 0
        elseif one.state == "coming" then got, started = got + math.min(one.got, one.bytes), true
        elseif one.state == "failed" or one.state == "left" then failed = true end

        if one.state ~= "done" then all_done = false end

        for _, d in ipairs(one.depends) do add(u.by_name[d]) end
      end

      add(it)

      -- And what a row says beside it: "9 of 15 MB", "Waiting", "Update".
      if all_done then
        marks[it.program] = nil
      elseif failed then
        marks[it.program], words[it.program] = "stale", "Update"
      elseif u.state == "running" then
        marks[it.program] = started and math.max(0.01, got / math.max(1, bytes)) or "waiting"
        words[it.program] = started and ("%s of %s MB"):format(in_mb(got), in_mb(bytes)) or "Waiting"
      end
    end
  end

  return marks, words
end

-- The applications here that update `u` does not bring and that depend on
-- something it does, as rows for `update_marks`: nothing of their own to
-- fetch, and `depends` naming every package of the update they need.
function packages.standing_on(u)
  local by_name, out = {}, {}

  for _, p in ipairs(packages.kept_index()) do by_name[p.name] = p end

  for name, p in pairs(by_name) do
    local program = not u.by_name[name] and packages.program_of(p)

    if program and fs.getattr(program) then
      local seen, needs = {}, {}

      local function visit(q)
        for _, dep in ipairs(words_of(q and q.depends)) do
          if not seen[dep] then
            seen[dep] = true
            if u.by_name[dep] then needs[#needs + 1] = dep end
            visit(by_name[dep])
          end
        end
      end

      visit(p)

      if #needs > 0 then
        out[#out + 1] = { name = name, program = program, bytes = 0, got = 0,
                          state = "done", depends = needs }
      end
    end
  end

  return out
end

-- Every package installed here, by its kept manifest.
function packages.all_installed()
  local out = {}

  for _, name in ipairs(fs.list(packages.KEPT) or {}) do
    local m = packages.installed(name)

    if m and m.kind ~= "bundle" then out[#out + 1] = m end
  end

  return out
end

-- The installed packages that depend on `name`.
function packages.needed_by(name)
  local out = {}

  for _, m in ipairs(packages.all_installed()) do
    for _, dep in ipairs(words_of(m.depends)) do
      if dep == name then out[#out + 1] = m.name end
    end
  end

  return out
end

--
-- **Exactly the files it installed**, by its kept manifest, and its own
-- `package.txt`; then each folder they leave empty, deepest first, and the
-- record. A file a person put beside them stays, and so does its folder.
--
function packages.remove(name)
  local m = packages.installed(name)

  if not m then return nil, name .. " is not installed" end

  if not m.into then
    return nil, name .. " has no manifest, so Kosmos doesn't know which files are its own - install it again first"
  end

  local folders = {}

  for _, f in ipairs(m.files) do
    local where = files.join(m.into, f.path)

    if fs.getattr(where) then delete(where) end

    local dir = files.parent(where)

    while dir and #dir > #m.into do
      folders[dir] = true
      dir = files.parent(dir)
    end
  end

  if fs.getattr(files.join(m.into, "package.txt")) then delete(files.join(m.into, "package.txt")) end

  fs.permit("forget", files.join(m.into, "package.txt"))

  local deepest = {}

  for dir in pairs(folders) do deepest[#deepest + 1] = dir end
  table.sort(deepest, function(a, b) return #a > #b end)
  deepest[#deepest + 1] = m.into

  for _, dir in ipairs(deepest) do
    local inside = fs.list(dir)

    if inside and #inside == 0 then delete(dir) end
  end

  delete(packages.KEPT .. "/" .. name)
  set_removed(name, true)
  return true, m
end

-- A banner that stays while packages come in and fills as they do
-- (`docs/updating.md`). `show(t)` posts it the first time and changes it
-- after, at most four times a second unless `now` is true. `done()`
-- takes it away. `systemapps` and `pkg` both show one.
function packages.banner()
  local ok, notify = pcall(use, "/Kosmos/Libraries/notify.lua")
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
  local id, at = nil, 0
  local b = {}

  function b.show(t, now)
    if not ok or (not now and sys.ticks() - at < hz // 4) then return end
    at = sys.ticks()
    if not (id and notify.update(id, t)) then id = notify.post(t) end
  end

  function b.done()
    if ok and id then notify.remove(id) end
    id = nil
  end

  return b
end

--
-- **`pkg`, at the prompt** - and `install`, its short form: what is asked in
-- `words`, said through `say`, and whether all of it went. The window calls
-- the functions above; this is their text.
--
--   pkg                       every package and its state
--   pkg install NAME...       those and what they depend on; `all` for every one
--   pkg remove NAME...        refused while an installed package needs one
--   pkg update                every installed package with another version
--   ... --from ADDRESS:PORT   a server other than the boot's
--
--
-- `note`, when given, is told what only a report wants: `progress GOT OF`,
-- the bytes of the whole plan, at most a hundred times - how an icon fills
-- while its application comes in (P6) - and `failed NAME WORD` for each
-- package that did not go, its word `install`'s (`unreachable`, `damaged`,
-- `other-version`, `space`, `other`) or `skipped`, for one an update left
-- because what it depends on failed. The Packages window says a sentence
-- for each word (`docs/packages-redesign.md`, question 4).
--
-- **That line comes before the package's own sentence, never after**: the
-- window manager and Launch Failed show a report's last line before `done`
-- as what went wrong, and that is to stay this file's sentence.
--
-- **An update goes on past a failure** (question 5): every package that
-- does not depend on the one that failed is still updated, and the end
-- says which were not. An install stops, since what comes after a
-- dependency that failed could not work.
--
--
-- **What came in is said, once** (Diego, 3 December 2026: "there needs to
-- be a notification when apps are installed", "the installed needs to
-- notify the user that some thing has been installed"). One notification
-- for a run however many it brought - fifteen banners at once say less
-- than one with fifteen names - from every installer: `pkg` at a prompt or
-- for the Packages window, and `systemapps` at boot. `brought` holds the
-- packages and whether each was here before; a press opens the one folder
-- when there is one.
--
function packages.announce(brought, extra)
  -- A new Kosmos says its own, since it is not in use until a restart.
  for i = #brought, 1, -1 do
    if brought[i].p.name == "kosmos" then
      local p = table.remove(brought, i).p

      pcall(function()
        use("/Kosmos/Libraries/notify.lua").post{
          title = "Kosmos " .. p.version .. " is ready", body = "Restart to start it.",
          actions = { { "Details", "packages kosmos" } } }
      end)
    end
  end

  if #brought == 0 then return end

  local names, fresh = {}, false

  for _, b in ipairs(brought) do
    names[#names + 1] = b.p.title or b.p.name
    if not b.before then fresh = true end
  end

  local how = fresh and "installed" or "updated"
  local title = #brought == 1 and (names[1] .. " " .. how)
                or ("%d packages %s"):format(#brought, how)

  pcall(function()
    use("/Kosmos/Libraries/notify.lua").post{
      title = title,
      body = table.concat(names, ", ") .. (extra or "."),
      open = #brought == 1 and brought[1].p.into or nil }
  end)
end

function packages.command(words, say, note)
  local server, rest = packages.source(), {}
  local i = 1

  while i <= #words do
    if words[i] == "--from" then
      server, i = words[i + 1], i + 2
    else
      rest[#rest + 1], i = words[i]:lower(), i + 1
    end
  end

  local verb = rest[1] or "list"

  table.remove(rest, 1)

  -- Removing asks nothing of the server.
  if verb == "remove" then
    if #rest == 0 then say("which package? pkg remove <name>") return false end

    if table.concat(rest, " "):find("%f[%w]kosmos%f[%W]") then
      say("kosmos - you can't remove the system. `system back` returns to the version before")
      return false
    end

    local going, all = {}, true

    for _, name in ipairs(rest) do going[name] = true end

    for _, name in ipairs(rest) do
      local still = {}

      for _, other in ipairs(packages.needed_by(name)) do
        if not going[other] then still[#still + 1] = other end
      end

      if #still > 0 then
        say(("can't remove %s without %s - remove both with: pkg remove %s %s")
            :format(name, table.concat(still, ", "), name, table.concat(still, " ")))
        return false
      end
    end

    for _, name in ipairs(rest) do
      local ok, why = packages.remove(name)

      if ok then
        say(("%s - removed from %s"):format(name, why.into))
      else
        if note then note(("failed %s other"):format(name)) end
        say(("%s - not removed: %s"):format(name, tostring(why)))
        all = false
      end
    end

    return all
  end

  if not server then
    say("no package server - the boot gives none (opt/kosmos/packages); give one with --from <address:port>")
    return false
  end

  local list, by_name = packages.index(server)
  local offered = packages.offer(server)

  if offered then
    -- Its packages may be for other protocols, or not released yet.
    if not list then list, by_name = {}, {} end

    list[#list + 1], by_name.kosmos = offered, offered
  end

  if not list then
    say("the package server at " .. server .. " did not answer: " .. tostring(by_name))
    return false
  end

  if verb == "list" then
    say(("%d packages from %s"):format(#list, server))

    for _, p in ipairs(list) do
      local m = packages.installed(p.name)
      local state = p.kind == "bundle" and (#packages.missing(p, by_name) == 0 and "installed"
                                            or #packages.missing(p, by_name) .. " to install")
                    or not m and "not installed"
                    or packages.current(p) and "installed"
                    or ("%s installed, %s here"):format(m.version, p.version)
      local deps = p.depends ~= "" and ((p.kind == "bundle" and " - brings " or " - depends on ") .. p.depends) or ""

      say(("  %-10s %-16s %9s  %s%s - %s"):format(p.name, p.title, files.size(p.kind == "bundle" and packages.to_bring(p, by_name) or p.zip),
                                                state, deps, p.about))
    end

    return true
  end

  local names

  if verb == "update" then
    names = {}

    for _, p in ipairs(list) do
      if packages.installed(p.name) and not packages.current(p) then names[#names + 1] = p.name end
    end

    if #names == 0 then say("every installed package is up to date") return true end
  elseif verb == "install" then
    names = rest

    if names[1] == "all" then
      names = {}
      for _, p in ipairs(list) do names[#names + 1] = p.name end
    end

    if #names == 0 then say("which package? pkg install <name>") return false end
  else
    say("pkg: list, install, remove or update - not " .. verb)
    return false
  end

  local plan, why = packages.plan(names, by_name)

  if not plan then say(why) return false end

  if #plan == 0 then
    for _, n in ipairs(names) do if n == "essentials" then packages.essentials_in() end end

    say("everything in " .. table.concat(names, ", ") .. " is here")
    return true
  end

  local asked = {}

  for _, n in ipairs(names) do
    asked[n] = true

    if by_name[n].kind == "bundle" then
      for dep in by_name[n].depends:gmatch("%S+") do asked[dep] = true end
    end
  end

  for _, p in ipairs(plan) do
    if not asked[p.name] then say(("%s first: another package needs it"):format(p.name)) end
  end

  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
  local all = true
  local total, done, told = 0, 0, -1

  for _, p in ipairs(plan) do total = total + (p.zip or 0) end

  local function progress(got)
    if not note or total <= 0 then return end

    local per = math.min(100, (done + got) * 100 // total)

    if per ~= told then
      told = per
      note(("progress %d %d"):format(math.min(done + got, total), total))
    end
  end

  local failed, left, brought = {}, {}, {}

  for _, p in ipairs(plan) do
    local after = nil

    for _, dep in ipairs(words_of(p.depends)) do
      if failed[dep] then after = dep end
    end

    if after then
      -- An update's package whose dependency did not go: left as it is.
      failed[p.name] = true
      left[#left + 1] = p.name
      done = done + (p.zip or 0)
      if note then note(("failed %s skipped"):format(p.name)) end
      say(("%s - not updated: it needs %s, which failed"):format(p.name, after))
    else
      local before = packages.installed(p.name)
      local started = sys.ticks()
      local ok, err, word = packages.install(p, server, progress, verb == "update"
                                             and function() return not packages.current(p) end or nil)

      done = done + (p.zip or 0)

      if ok then
        if word ~= "another" then brought[#brought + 1] = { p = p, before = before } end
        say(("%s - %s%s in %s, %.1f s"):format(p.name,
            before and (before.version .. " -> ") or "", p.version, p.into or "the stick, for the next start",
            (sys.ticks() - started) / hz))
      else
        all = false
        if note then note(("failed %s %s"):format(p.name, word or "other")) end
        say(("%s - not installed: %s"):format(p.name, tostring(err)))

        if verb ~= "update" then break end

        failed[p.name] = true
        left[#left + 1] = p.name
      end
    end
  end

  if #left > 0 and #left < #plan then
    say("not updated: " .. table.concat(left, ", "))
  end

  if all and asked.essentials then packages.essentials_in() end

  return all, brought
end

return packages
