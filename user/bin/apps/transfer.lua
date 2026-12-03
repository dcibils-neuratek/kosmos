-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon transfer
-- kosmos: name Transfer
-- kosmos: section Internet
-- Transfer: files to and from other computers, by SFTP, FTPS and FTP
-- (`docs/transfer.md` T6, drawn in `docs/transfer.html`; agreed 2 December
-- 2026, every decision as recommended).
--
-- One window:
--
--   - **Two sides**: this computer on the left, the server on the right,
--     both ordinary folders. The server's is its place under `/Network`, the
--     same one Tracker shows, so nothing here speaks a protocol: the file
--     server (`smbfs`) is who connects, and this window asks it for paths.
--   - **Upload and Download** copy what is chosen on one side into the
--     folder the other shows; dragging between the sides does the same, and
--     a folder goes whole.
--   - **The copies**, underneath: each press is a copy job, `cp --job`
--     (`docs/transfer.md` T5), run one after another in a process of its
--     own, so closing the window does not stop them. Pause and Stop end one
--     between two pieces with its `.part` kept, and Resume goes on from
--     there. A name already there is asked about - Replace, Keep Both or
--     Skip, and the same for the rest - while the copies after it go on.
--   - **Connect to Server**: an address as a person types it - `sftp://`,
--     `ftps://`, `ftp://`, or just a name, which is SFTP. The server answers
--     before anything is sent: a key new to this computer is shown by its
--     fingerprint and kept once accepted, in the file `ssh` keeps
--     (`knownhosts.lua`); a key that changed refuses the server, with no
--     button to connect anyway; an FTP server that refuses TLS is said to,
--     before the password is typed (decision 5).
--   - **Saved servers** are the hosts Remote Terminal keeps
--     (`remotehosts.lua`, one file each in `/Home/Settings/Hosts`): a host
--     saved here is one there, and the other way round. Which protocol a
--     host is used with here is this window's own, kept by
--     the settings kit as "transfer"; a host it has never been told about is
--     SFTP. No password is kept anywhere.
--
-- **Nothing waits in a paint or a click.** Every listing, probe, sign-in
-- and question to `/Network` is asked on the window's worker (`win:ask`,
-- `docs/nowait.md`), so a server that stops answering leaves this window
-- drawing and taking clicks, with "Opening…" where its rows will be. What
-- is read here directly is the copy jobs' state in `/Temporary`, which is
-- memory, as Tracker reads its own.
--
-- **What it stands on**: `files.lua` for listings and names, `clock.lua`
-- for dates, `remotehosts.lua` and `knownhosts.lua`, the copy job, and
-- `fs.share_*` (init's door to smbfs). No keyring door and no network
-- capability: everything it reaches is a path.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local remotehosts = use("/Kosmos/Libraries/remotehosts.lua")
local knownhosts = use("/Kosmos/Libraries/knownhosts.lua")

local L = ui.layout
local W, H = 1040, L.head + 700
local SIDE = 14
local GAP = 12
local PANE_W = (W - 2 * SIDE - GAP) // 2
local PANE_Y = L.head + 10
local PANE_H = 420
local COPIES_Y = PANE_Y + PANE_H + 12
local JOBS = "/Temporary/transfer"
-- Which protocol each saved host goes by, kept through the settings kit
-- (`prefs.lua`), under "transfer".
local prefs = use("/Kosmos/Libraries/prefs.lua")
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local TICK = (sys.info() or {}).tick_hz or 250
local PORTS = { sftp = 22, ftp = 21, ftps = 990 }
local WORDS = { sftp = "SFTP", ftp = "FTP", ftps = "FTPS" }

local win, err = ui.window{ title = "Transfer", w = W, h = H, x = 100, y = 50, header = true }

if not win then
  print("transfer: " .. tostring(err))
  return
end

local function say(...) print("transfer: " .. string.format(...)) end

--------------------------------------------------------------------------
-- What is asked on the worker. Each is text, run there with `...` as its
-- one argument, in a program's world (`ui.lua`, `window:ask`).
--------------------------------------------------------------------------

-- A folder's files, as Tracker lists them.
local LIST = [[
local path = ...
local files = use("/Kosmos/Libraries/files.lua")
return files.entries(path)
]]

-- A probe or a sign-in, and how it went: the file server is asked, then
-- its status read until the server has answered one way or the other. The
-- worker may wait; the window does not.
local CONNECT = [[
local a = ...
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local tick = (sys.info() or {}).tick_hz or 250
local ok, no

if a.connect then
  ok, no = fs.share_connect(a.address, "", a.user, a.password, false, a.key)
else
  ok, no = fs.share_probe(a.address)
end

if not ok then return nil, tostring(no) end

local t, st, why, sealing = sys.ticks(), "none", "", nil

while sys.ticks() - t < 30 * hz do
  for _, s in ipairs(fs.share_status() or {}) do
    if s.address == a.address then st, why, sealing = s.state, s.why or "", s.sealing end
  end

  local waiting = st == "asking" or st == "none" or (a.connect and st == "answered")

  if not waiting then break end
  sys.sleep(math.max(1, tick // 10))
end

local out = { state = st, why = why, sealing = sealing }

if st == "answered" or st == "connected" then
  local k = fs.share_key(a.address)

  if k then
    out.algorithm, out.key, out.fingerprint, out.home = k.algorithm, k.key, k.fingerprint, k.home
  end
end

-- Its place under /Network: the name it was typed by, or that name told
-- apart by its protocol or its address when another has it (smbfs's
-- `server_label`).
if st == "connected" then
  for _, n in ipairs(fs.list("/Network") or {}) do
    if n == a.host or n == a.host .. " (" .. a.word .. ")"
       or n == a.host .. " (" .. a.bare .. ")" then
      out.label = n
      break
    end
  end
end

return out
]]

local DISCONNECT = [[
local address = ...
return fs.share_disconnect(address)
]]

local MKDIR = [[
local path = ...
return fs.send(path, { type = "mkdir" })
]]

-- Both names' facts, for the question about a name already there.
local FACTS = [[
local a = ...
return { there = fs.getattr(a.to), coming = fs.getattr(a.from) }
]]

--------------------------------------------------------------------------
-- What the window knows.
--------------------------------------------------------------------------

local server = nil      -- the one connected: { scheme, host, port, user, address,
                        -- label, root, encrypted, name }
local sheet = nil       -- the sheet up, if any
local jobs = {}         -- the copies, in the order they were asked for
local job_seq = 0
local held = false      -- Pause All: no job is started until it is let go
local kit_clock = { now = 0, offset = clock.offset() }

local function hex(bytes)
  return (tostring(bytes or ""):gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

local function unhex(h)
  return (h:gsub("%x%x", function(two) return string.char(tonumber(two, 16)) end))
end

-- Which protocol each saved host is used with here.
local function saved()
  return (prefs.read("transfer"))
end

local function protocol_of(name)
  local p = saved().protocols

  return type(p) == "table" and WORDS[p[name]] and p[name] or "sftp"
end

local function remember_protocol(name, scheme)
  local p = saved()

  p.protocols = type(p.protocols) == "table" and p.protocols or {}
  p.protocols[name] = scheme
  prefs.write("transfer", p)
end

--
-- **An address as typed**: `sftp://diego@m700:2222`, `ftps://files.org`,
-- `ftp://anonymous@mirror`, `diego@m700` (SFTP). The scheme, the user,
-- the host and the port, or nil and why.
--
local function parse(text, user)
  text = tostring(text or ""):match("^%s*(.-)%s*$")

  local scheme, rest = text:match("^(%a+)://(.*)$")

  scheme = scheme and scheme:lower() or "sftp"
  rest = rest or text

  if not WORDS[scheme] then
    return nil, ("%s:// is not a protocol Transfer speaks: sftp://, ftps:// or ftp://"):format(scheme)
  end

  rest = rest:gsub("/+$", "")

  local h, why = remotehosts.parse(rest)

  if not h then return nil, why end

  -- `remotehosts` says 22 when no port was typed; the scheme decides here.
  if not rest:match(":%d+$") then h.port = PORTS[scheme] end

  h.scheme = scheme
  h.user = (h.user and h.user ~= "") and h.user or ((user and user ~= "") and user or nil)
  return h
end

-- The address smbfs is handed: the scheme, the host and a port when it is
-- not the scheme's own.
local function address_of(h)
  local where = h.address

  if where:find(":", 1, true) then where = "[" .. where .. "]" end
  if h.port ~= PORTS[h.scheme] then where = where .. ":" .. h.port end

  return h.scheme .. "://" .. where
end

-- What a server's key is kept under in `known_hosts`: SSH's as `ssh` keeps
-- it, `host:port`; a certificate's with its scheme in front, so `ssh` never
-- mistakes one for a host key.
local function known_name(h)
  if h.scheme == "sftp" then return knownhosts.name(h.address, h.port) end

  return "ftps://" .. knownhosts.name(h.address, h.port)
end

-- A kept key as a person reads it: SSH's as `ssh` prints it, a certificate's
-- as smbfs prints it - the hash itself, in base64.
local function kept_fingerprint(h, kept)
  if h.scheme == "sftp" then return knownhosts.fingerprint(kept) or "?" end

  local compress = use("/Kosmos/Kits/compress")

  return "SHA256:" .. (compress.base64(unhex(kept)):gsub("=+$", ""))
end

local function size_words(e)
  if e.kind == "directory" then return "" end
  return files.size(e.size or 0)
end

--------------------------------------------------------------------------
-- The header.
--------------------------------------------------------------------------

local servers_button = ui.iconbutton{ icon = "menu", name = "Saved Servers" }
local connect_button = ui.button{ text = "Connect\u{2026}", w = 104 }
local upload = ui.button{ text = "Upload", w = 84 }
local download = ui.button{ text = "Download", w = 96 }
local new_folder = ui.button{ text = "New Folder", w = 104 }
local disconnect = ui.button{ text = "Disconnect", w = 104 }
local header = ui.header{ x = 0, y = 0, w = W, title = "Transfer", sub = "Not connected",
                          sub_room = 300, left = { servers_button },
                          right = { connect_button, upload, download, new_folder, disconnect },
                          title_bar = true }

--------------------------------------------------------------------------
-- A side: a folder's files, its place above and what is chosen below.
--------------------------------------------------------------------------

local panes = {}

local function new_pane(spec)
  local p = { name = spec.name, root = spec.root, path = spec.path, entries = {},
              seq = 0, said = "", opening = false }

  p.view = ui.view{ x = spec.x, y = PANE_Y, w = PANE_W, h = PANE_H,
                    draw = function(self, g)
                      g:fill_round(0, 0, self.w, self.h, "sunken", L.card_r)
                    end }

  p.title = ui.label{ x = 12, y = 8, w = PANE_W - 120, text = spec.title, role = "label" }
  p.where = ui.label{ x = 12, y = 32, w = PANE_W - 120, text = "", color = "text_dim",
                      role = "ui" }
  p.up = ui.button{ x = PANE_W - 100, y = 12, w = 88, text = "Up", name = "Up " .. spec.name }
  p.list = ui.list{ x = 8, y = 60, w = PANE_W - 16, h = PANE_H - 60 - 30, many = true,
                    name = spec.name, key_of = function(e) return e.name end }
  p.foot = ui.label{ x = 12, y = PANE_H - 26, w = PANE_W - 24, text = "", color = "text_dim",
                     role = "ui" }

  -- A row: the name, and its size and date on the right.
  function p.list:draw_item(g, e, x, y, room, on)
    local fg = on and "text_on" or "text"
    local when = e.when or ""
    local size = size_words(e)
    local right = 210

    g:text(x + 4, y, ui.fitted((e.kind == "directory" and "\u{25B8} " or "  ") .. e.name,
                              room - right - 12, "text"), fg)
    g:text(x + room - right, y, ui.fitted(size, 80, "ui"), on and "text_on" or "text_dim",
           nil, "ui")
    g:text(x + room - right + 90, y, ui.fitted(when, 120, "ui"), on and "text_on" or "text_dim",
           nil, "ui")
  end

  p.view:add(p.title)
  p.view:add(p.where)
  p.view:add(p.up)
  p.view:add(p.list)
  p.view:add(p.foot)
  panes[#panes + 1] = p
  return p
end

local here = new_pane{ name = "This computer", title = "This computer", x = SIDE,
                       root = "/", path = "/Home" }
local there = new_pane{ name = "Server", title = "Not connected", x = SIDE + PANE_W + GAP,
                        root = nil, path = nil }

local function other(p) return p == here and there or here end

-- The words under a side: what is chosen, and for the server whether what
-- crosses is encrypted.
local function foot_of(p)
  if p.said ~= "" then
    p.foot.text, p.foot.color = p.said, "bad"
    return
  end

  local chosen, bytes = p.list:chosen_items(), 0

  for _, e in ipairs(chosen) do
    if e.kind ~= "directory" then bytes = bytes + (e.size or 0) end
  end

  local words = #chosen > 0
                and ("%d of %d chosen \u{00B7} %s"):format(#chosen, #p.entries, files.size(bytes))
                or ("%d items"):format(#p.entries)

  if p == there and server then
    words = (server.encrypted and "Encrypted" or "Not encrypted") .. " \u{00B7} " .. words
  end

  p.foot.text = words
  p.foot.color = (p == there and server and not server.encrypted) and (ui.warning_colours())
                 or "text_dim"
end

-- A path as the side says it: the server's from its own top.
local function shown_path(p)
  if not p.path then return "" end
  if p == there and server then
    local inside = p.path:sub(#server.root + 1)

    return server.name .. (inside ~= "" and inside or "/")
  end

  return p.path
end

local function show(p, path, after)
  p.seq = p.seq + 1

  local seq = p.seq

  p.path, p.opening, p.said = path, true, ""
  p.where.text = ui.fitted(shown_path(p), PANE_W - 132, "ui")
  p.foot.text, p.foot.color = "Opening\u{2026}", "text_dim"
  win.dirty = true

  win:ask(LIST, path, function(listed, why)
    if seq ~= p.seq then return end

    p.opening = false

    if not listed then
      p.entries, p.list.items = {}, {}
      p.said = tostring(why or "it could not be listed")
      say("%s: %s could not be listed: %s", p.name, path, p.said)
    else
      local now = (fs.read("/Devices/clock") or {}).epoch or 0

      for _, e in ipairs(listed) do
        local m = e.attrs and e.attrs.modified

        e.label = e.name
        e.when = math.type(m) == "integer" and clock.relative(m, now, kit_clock.offset) or nil
        e.attrs = nil       -- the row needs its size and date, nothing more
      end

      p.entries = listed
      p.list.items = listed
      p.list.choice:keep(listed)
      p.list.top = 1
      say("%s: %s, %d items", p.name, path, #listed)
    end

    foot_of(p)
    if after then after() end
  end, "list " .. tostring(path))
end

local function refresh(p)
  if p.path then show(p, p.path) end
end

for _, p in ipairs(panes) do
  p.list.on_open = function(_, e)
    if e and e.kind == "directory" then show(p, files.join(p.path, e.name)) end
  end

  p.list.on_chosen = function() foot_of(p) end
  p.list.on_select = function() foot_of(p) end

  p.up.on_click = function()
    if not p.path or p.path == p.root then return end

    local up = files.parent(p.path)

    if #up < #p.root then up = p.root end
    show(p, up)
  end
end

--------------------------------------------------------------------------
-- The copies.
--------------------------------------------------------------------------

local copies_title = ui.label{ x = SIDE, y = COPIES_Y + 4, w = 520, text = "Copies",
                               role = "label" }
local pause_all = ui.button{ x = W - SIDE - 220, y = COPIES_Y, w = 104, text = "Pause All" }
local clear_done = ui.button{ x = W - SIDE - 108, y = COPIES_Y, w = 108, text = "Clear Done" }
local job_list = ui.list{ x = SIDE, y = COPIES_Y + 36, w = W - 2 * SIDE,
                          h = H - COPIES_Y - 36 - 56, name = "Copies", row_h = 44,
                          key_of = function(j) return j.id end }
local job_pause = ui.button{ x = SIDE, y = H - 46, w = 84, text = "Pause" }
local job_resume = ui.button{ x = SIDE + 92, y = H - 46, w = 92, text = "Resume" }
local job_stop = ui.button{ x = SIDE + 192, y = H - 46, w = 76, text = "Stop" }
local job_remove = ui.button{ x = SIDE + 276, y = H - 46, w = 92, text = "Remove" }
local job_show = ui.button{ x = SIDE + 376, y = H - 46, w = 76, text = "Show" }

-- What a job's second line says.
local function job_words(j)
  local s = j.s or {}
  local done, total = s.bytes_done or 0, s.bytes or 0

  if j.state == "waiting" then return "waiting" end

  if j.state == "working" then
    local words = ("%s of %s"):format(files.size(done), files.size(total))

    if (s.rate or 0) > 0 then
      words = words .. (" \u{00B7} %s/s \u{00B7} %d s left"):format(files.size(s.rate),
                                                                    (total - done) // s.rate)
    end

    if s.asking and #s.asking > 0 then
      words = words .. (" \u{00B7} %d asked about"):format(#s.asking)
    end

    return words
  end

  if j.state == "paused" then return ("paused at %s"):format(files.size(done)) end

  if j.state == "stopped" then
    return ("stopped at %s%s"):format(files.size(done), j.why and (": " .. j.why) or "")
  end

  if j.state == "failed" then return "failed: " .. tostring(j.why or s.why or "it did not say") end

  local secs = j.took and (" in %.1f s"):format(j.took) or ""

  return ("done \u{00B7} %s%s"):format(files.size(total), secs)
end

function job_list:draw_row(g, j, x, y, w, h, on)
  local fg = on and "text_on" or "text"
  local dim = on and "text_on" or "text_dim"
  local s = j.s or {}
  local line = gfx.height("text")

  g:text(x + 8, y + 4, ui.fitted(j.title, w // 2, "text"), fg)
  g:text(x + 8 + w // 2, y + 4, ui.fitted(j.where, w // 2 - 16, "ui"), dim, nil, "ui")
  g:text(x + 8, y + 6 + line, ui.fitted(job_words(j), w - 240, "ui"),
         j.state == "failed" and "bad" or dim, nil, "ui")

  if j.state == "working" or j.state == "paused" or j.state == "stopped" then
    local bw, by = 200, y + h - 14
    local total = s.bytes or 0
    local fill = total > 0 and (bw * (s.bytes_done or 0) // total) or 0

    g:fill_round(x + w - bw - 12, by, bw, 6, "track", 3)
    if fill > 0 then g:fill_round(x + w - bw - 12, by, math.max(fill, 6), 6, "accent", 3) end
  end
end

local function copies_words()
  local done, left = 0, 0

  for _, j in ipairs(jobs) do
    local s = j.s or {}

    if j.state == "done" then
      done = done + 1
    else
      left = left + math.max(0, (s.bytes or 0) - (s.bytes_done or 0))
    end
  end

  if #jobs == 0 then return "Copies" end

  return ("Copies \u{00B7} %d of %d done%s%s"):format(done, #jobs,
         left > 0 and (" \u{00B7} %s left"):format(files.size(left)) or "",
         held and " \u{00B7} paused" or "")
end

local function jobs_changed()
  job_list.items = jobs
  copies_title.text = copies_words()
  pause_all.text = held and "Resume All" or "Pause All"
  win.dirty = true
end

-- The job file's companions let go of, for a job started again.
local function forget(file, which)
  if fs.getattr(file .. which) then fs.send(file .. which, { type = "delete" }) end
end

local function launch(j)
  forget(j.file, ".stop")
  forget(j.file, ".state")

  local ok, why = fs.send("/Running/wm", { type = "launch", program = "cp",
                                           args = "--job " .. files.quote(j.file) })

  if not ok then
    j.state, j.why = "failed", "cp could not be started: " .. tostring(why)
    say("%s could not start: %s", j.title, j.why)
    return
  end

  j.state, j.why, j.started, j.asked, j.pausing = "working", nil, sys.ticks(), 0, nil
  j.answered = {}
  say("%s started (%s)", j.title, j.file)
end

local function running()
  for _, j in ipairs(jobs) do
    if j.state == "working" then return j end
  end
end

-- The next waiting job, when none is running and nobody held them.
local function next_job()
  if held or running() then return end

  for _, j in ipairs(jobs) do
    if j.state == "waiting" then launch(j) return end
  end
end

-- A copy asked for: `copies` the `{ from, to }` list, `toward` the side
-- whose folder they go into.
local function add_job(copies, title, where, toward)
  job_seq = job_seq + 1
  files.make_folder(JOBS)

  local file = ("%s/%d-%d"):format(JOBS, job_seq, sys.ticks())
  local ok, why = fs.write(file, { copies = copies, answer = "ask" })

  if not ok then
    say("the job could not be written: %s", tostring(why))
    return
  end

  local j = { id = file, label = title, file = file, title = title, where = where,
              copies = copies, state = "waiting", toward = toward, answered = {} }

  jobs[#jobs + 1] = j
  say("%s queued: %d copies, %s", title, #copies, where)
  next_job()
  jobs_changed()
end

-- What is chosen on side `from`, into the folder side `to` shows.
local function copy_chosen(from, to)
  if not from.path or not to.path then return end

  local chosen = from.list:chosen_items()

  if #chosen == 0 then return end

  local copies, names = {}, {}

  for _, e in ipairs(chosen) do
    copies[#copies + 1] = { from = files.join(from.path, e.name), to = files.join(to.path, e.name) }
    names[#names + 1] = e.name
  end

  local title = #names == 1 and names[1] or (#names == 2 and (names[1] .. ", " .. names[2]))
                or (("%s and %d more"):format(names[1], #names - 1))
  local where = from == there and ("from %s to %s"):format(server and server.name or "the server",
                                                             to.path)
                or ("to %s, %s"):format(server and server.name or "the server", shown_path(to))

  add_job(copies, title, where, to)
end

upload.on_click = function() copy_chosen(here, there) end
download.on_click = function() copy_chosen(there, here) end

-- Dragging the chosen rows to the other side, or files from Tracker.
for _, p in ipairs(panes) do
  p.list.drag = function(_, items)
    local paths = {}

    for _, e in ipairs(items) do paths[#paths + 1] = files.join(p.path, e.name) end

    return "files", table.concat(paths, "\n"), (#paths == 1 and items[1].name
                                                 or (#paths .. " items"))
  end

  p.list.drop = function(_, kind, payload)
    if kind ~= "files" or not p.path then return false end

    local copies, first, n = {}, nil, 0

    for path in tostring(payload):gmatch("[^\n]+") do
      local name = path:match("([^/]+)/*$")

      if name and files.parent(path) ~= p.path then
        copies[#copies + 1] = { from = path, to = files.join(p.path, name) }
        first, n = first or name, n + 1
      end
    end

    if n == 0 then return false end

    add_job(copies, n == 1 and first or (("%s and %d more"):format(first, n - 1)),
            p == there and ("to %s, %s"):format(server and server.name or "the server",
                                                shown_path(p))
            or ("to %s"):format(p.path), p)

    -- The window it came from is told it was taken (`ui.dropped`).
    ui.dropped(win, true, n)
    return true
  end
end

local function chosen_job() return job_list.items[job_list.selected] end

job_pause.on_click = function()
  local j = chosen_job()

  if j and j.state == "working" then
    j.pausing = "paused"
    fs.write(j.file .. ".stop", true)
    say("%s pausing", j.title)
  elseif j and j.state == "waiting" then
    j.state = "paused"
    jobs_changed()
  end
end

job_stop.on_click = function()
  local j = chosen_job()

  if j and j.state == "working" then
    j.pausing = "stopped"
    fs.write(j.file .. ".stop", true)
    say("%s stopping", j.title)
  elseif j and (j.state == "waiting" or j.state == "paused") then
    j.state = "stopped"
    jobs_changed()
  end
end

--
-- **Resume**: the job written again with only what is not yet done, so a
-- file that arrived is not asked about as "already there"; the one that
-- was cut goes on from its `.part` (`cp`'s own check of its last 64 KB).
--
job_resume.on_click = function()
  local j = chosen_job()

  if not j or (j.state ~= "paused" and j.state ~= "stopped" and j.state ~= "failed") then
    return
  end

  local rest = {}

  for _, it in ipairs((j.s and j.s.items) or {}) do
    if it.state ~= "done" and it.state ~= "skipped" then
      rest[#rest + 1] = { from = it.from, to = it.to }
    end
  end

  if #rest > 0 or not j.s then
    fs.write(j.file, { copies = #rest > 0 and rest or j.copies, answer = "ask" })
  end

  j.state = "waiting"
  say("%s resumed, %d left", j.title, #rest)
  next_job()
  jobs_changed()
end

job_remove.on_click = function()
  local j = chosen_job()

  if not j or j.state == "working" then return end

  for i, x in ipairs(jobs) do
    if x == j then table.remove(jobs, i) break end
  end

  jobs_changed()
end

job_show.on_click = function()
  local j = chosen_job()

  if not j or not j.copies[1] then return end

  fs.send("/Running/wm", { type = "launch", program = "tracker",
                           args = files.quote(files.parent(j.copies[1].to)) })
end

clear_done.on_click = function()
  local kept = {}

  for _, j in ipairs(jobs) do
    if j.state ~= "done" then kept[#kept + 1] = j end
  end

  jobs = kept
  jobs_changed()
end

pause_all.on_click = function()
  held = not held

  local j = running()

  if held and j then
    j.pausing = "paused"
    fs.write(j.file .. ".stop", true)
  end

  if not held then
    for _, x in ipairs(jobs) do
      if x.state == "paused" then x.state = "waiting" end
    end

    next_job()
  end

  say(held and "every copy paused" or "copies let go")
  jobs_changed()
end

--------------------------------------------------------------------------
-- Sheets.
--------------------------------------------------------------------------

local function close_sheet()
  local s = sheet

  sheet = nil
  if s then s:close() end
end

local function put_text(s, x, y, w, text, colour)
  for _, line in ipairs(ui.wrapped(text, w, "ui")) do
    s:put(ui.label{ x = x, y = y, w = w, text = line, color = colour or "text_dim", role = "ui" })
    y = y + gfx.height("ui") + 4
  end

  return y
end

-- A sheet's buttons along its foot, right to left: `{ text, fn, go }` each.
local function put_buttons(s, sw, sh, list)
  local x = sw - 18

  for _, b in ipairs(list) do
    local w = math.max(82, gfx.measure(b[1]) + 32)

    x = x - w

    local button = ui.button{ x = x, y = sh - 48, w = w, text = b[1], go = b[3] }

    button.on_click = b[2]
    s:put(button)
    x = x - 10
  end
end

local function message_sheet(title, text, buttons)
  close_sheet()

  local SW = 520
  local lines = #ui.wrapped(text, SW - 36, "ui")
  local SH = 120 + lines * (gfx.height("ui") + 4)

  sheet = ui.sheet{ title = title, w = SW, h = SH }
  put_text(sheet, 18, 48, SW - 36, text)
  put_buttons(sheet, SW, SH, buttons or { { "OK", function() close_sheet() end, true } })
  win:add(sheet)
end

--------------------------------------------------------------------------
-- Connecting.
--------------------------------------------------------------------------

local connect_sheet, sign_in    -- below

local function connected(h, got)
  local root = "/Network/" .. got.label
  local home = (got.home and got.home ~= "" and got.home ~= "/") and got.home or ""

  server = { scheme = h.scheme, host = h.address, port = h.port, user = h.user,
             address = address_of(h), label = got.label, root = root,
             encrypted = got.sealing == 1 or got.sealing == true,
             name = h.name or h.address }
  there.root = root
  there.title.text = server.name
  header.title = "Transfer \u{00B7} " .. server.name
  header.sub = ("%s%s \u{00B7} %s"):format(h.user and (h.user .. "@") or "", h.address,
                                         server.encrypted and WORDS[h.scheme]
                                         or (WORDS[h.scheme] .. ", not encrypted"))
  say("connected to %s as %s by %s, %s, in %s", server.address, tostring(h.user),
      WORDS[h.scheme], server.encrypted and "encrypted" or "not encrypted", root)

  if h.save then
    -- A saved host chosen and saved again is that host changed, its
    -- terminal's settings kept.
    local was = h.was and remotehosts.get(h.was) or {}
    local ok, why = remotehosts.save({ name = h.name, address = h.address, port = h.port,
                                       user = h.user or "", sign_in = was.sign_in or "password",
                                       command = was.command, colours = was.colours,
                                       backspace = was.backspace, keepalive = was.keepalive },
                                     h.was)

    if ok then remember_protocol(h.name, h.scheme) end
    say("server %s %s", tostring(h.name), ok and "saved" or ("not saved: " .. tostring(why)))
  end

  pcall(remotehosts.touch, { name = h.name, address = h.address, port = h.port,
                             user = h.user or "" })

  -- Its home, if it says one is there, else its top.
  show(there, root .. home, function()
    if there.said ~= "" and home ~= "" then show(there, root) end
  end)
end

-- Signed in with what the person typed, and the key accepted.
sign_in = function(h, password, key)
  there.foot.text, there.foot.color = "Signing in\u{2026}", "text_dim"
  win.dirty = true

  win:ask(CONNECT, { connect = true, address = address_of(h), user = h.user or "",
                     password = password or "", key = key, host = h.address,
                     word = h.scheme == "sftp" and "SFTP" or "FTP",
                     bare = address_of(h):match("://(.*)$") },
          function(got, why)
            if not got then
              message_sheet("Not connected", tostring(why))
              return
            end

            if got.state ~= "connected" or not got.label then
              say("%s was not signed into: %s %s", address_of(h), tostring(got.state),
                  tostring(got.why))
              message_sheet("Not connected to " .. (h.name or h.address),
                            got.why ~= "" and got.why or ("it said " .. tostring(got.state)))
              there.foot.text = ""
              return
            end

            connected(h, got)
          end, "sign in")
end

-- The server's key, new to this computer: shown, and kept if accepted.
local function new_key_sheet(h, got, password)
  close_sheet()

  local SW, SH = 560, 270

  sheet = ui.sheet{ title = "First connection to " .. (h.name or h.address), w = SW, h = SH }

  local y = put_text(sheet, 18, 48, SW - 36,
    ("%s answered, and its key is new to this computer. Compare it with the key the "
     .. "server shows; once connected, this computer remembers it and refuses the server "
     .. "if it ever changes."):format(h.address))

  sheet:put(ui.label{ x = 18, y = y + 8, w = SW - 36, role = "ui", color = "text_dim",
                      text = ("%s \u{00B7} %s"):format(WORDS[h.scheme], got.algorithm) })
  sheet:put(ui.label{ x = 18, y = y + 30, w = SW - 36, role = "ui", name = "Server key",
                      text = ui.fitted(got.fingerprint or "?", SW - 36, "ui") })
  say("the key of %s is new: %s", known_name(h), tostring(got.fingerprint))

  put_buttons(sheet, SW, SH, {
    { "Connect and Remember", function()
        local ok, why = knownhosts.remember(known_name(h), hex(got.key))

        say("the key of %s %s", known_name(h), ok and "kept" or ("not kept: " .. tostring(why)))
        close_sheet()
        sign_in(h, password, got.key)
      end, true },
    { "Cancel", function() close_sheet() end },
  })
  win:add(sheet)
end

-- The key changed: refused, and no button to connect anyway.
local function changed_key_sheet(h, got, kept)
  say("the key of %s HAS CHANGED: %s; refused", known_name(h), tostring(got.fingerprint))
  message_sheet((h.name or h.address) .. "'s key has changed",
    ("It was %s and is now %s. This computer did not connect.\n\nIf %s was set up again "
     .. "or given a new key, remove its line from %s and connect again. If not, someone "
     .. "may be standing between this computer and it."):format(kept_fingerprint(h, kept),
      tostring(got.fingerprint), h.name or h.address, knownhosts.FILE))
end

-- An FTP server that refused TLS: said before anything is sent.
local function plain_sheet(h, password)
  close_sheet()

  local SW, SH = 540, 230

  sheet = ui.sheet{ title = h.address .. " does not offer encryption", w = SW, h = SH }

  local y = put_text(sheet, 18, 48, SW - 36,
    "FTP \u{00B7} it refused AUTH TLS. The password and every file would cross the network "
    .. "as they are.", (ui.warning_colours()))

  put_text(sheet, 18, y + 8, SW - 36, "Use this only on a network you trust. The password "
           .. "is not remembered for a server like this.")
  say("%s offers no encryption", address_of(h))

  put_buttons(sheet, SW, SH, {
    { "Connect Without Encryption", function()
        close_sheet()
        sign_in(h, password, nil)
      end },
    { "Cancel", function() close_sheet() end, true },
  })
  win:add(sheet)
end

--
-- **The server asked first**, with nothing sent: its key, or that it
-- speaks no TLS. What follows depends on that, and on what this computer
-- kept.
--
local function probe(h, password)
  there.foot.text, there.foot.color = ("Asking %s\u{2026}"):format(h.address), "text_dim"
  win.dirty = true
  say("asking %s", address_of(h))

  win:ask(CONNECT, { address = address_of(h) }, function(got, why)
    if not got then
      message_sheet("Not connected", tostring(why))
      return
    end

    if got.state ~= "answered" then
      say("%s did not answer: %s %s", address_of(h), tostring(got.state), tostring(got.why))
      message_sheet((h.name or h.address) .. " did not answer",
                    got.why ~= "" and got.why or ("it said " .. tostring(got.state)))
      there.foot.text = ""
      return
    end

    if got.algorithm == "none" then
      local anonymous = (h.user or "anonymous") == "anonymous"

      if anonymous then sign_in(h, password, nil) else plain_sheet(h, password) end
      return
    end

    local kept = knownhosts.key(known_name(h))

    if not kept then
      new_key_sheet(h, got, password)
    elseif kept ~= hex(got.key) then
      changed_key_sheet(h, got, kept)
    else
      say("the key of %s is the one kept", known_name(h))
      sign_in(h, password, got.key)
    end
  end, "probe")
end

-- Connect to Server: the address, who, the password, and whether to save it.
connect_sheet = function(saved)
  close_sheet()

  local SW, SH = 520, 330

  sheet = ui.sheet{ title = "Connect to Server", w = SW, h = SH }

  local y = 48
  local function row(label, view)
    sheet:put(ui.label{ x = 18, y = y + 5, w = 110, text = label, color = "text_dim", role = "ui" })
    view.x, view.y = 130, y
    sheet:put(view)
    y = y + 40
    return view
  end

  local typed = saved and address_of{ scheme = saved.scheme or protocol_of(saved.name),
                                      address = saved.address, port = saved.port } or ""
  local address = row("Address", ui.field{ w = SW - 148, name = "Address", text = typed,
                                           hint = "sftp://, ftps:// or ftp://, and a name" })
  local user = row("User", ui.field{ w = SW - 148, name = "User",
                                     text = saved and saved.user or "", hint = "anonymous" })
  local password = row("Password", ui.field{ w = SW - 148, name = "Password", secret = true })
  local name = row("Name", ui.field{ w = SW - 148, name = "Name",
                                     text = saved and saved.name or "", hint = "M700" })
  local save = ui.checkbox{ x = 130, y = y, text = "Save this server", checked = saved == nil }
  local why = ui.label{ x = 18, y = y + 34, w = SW - 36, text = "", color = "bad", role = "ui" }

  sheet:put(save)
  sheet:put(why)

  put_buttons(sheet, SW, SH, {
    { "Connect", function()
        local h, no = parse(address.text, user.text)

        if not h then why.text = tostring(no) win.dirty = true return end

        h.name = (name.text or ""):match("^%s*(.-)%s*$")
        if h.name == "" then h.name = h.address end
        h.save = save.checked
        h.was = saved and saved.name ~= saved.address and remotehosts.get(saved.name)
                and saved.name or nil

        if h.save then
          local ok, bad = remotehosts.valid_name(h.name)

          if not ok then why.text = tostring(bad) win.dirty = true return end
        end

        local secret = password.text or ""

        password.text = ""

        -- Another server connected is let go of first: one at a time.
        if server and server.address ~= address_of(h) then
          win:ask(DISCONNECT, server.address, function() end, "disconnect")
        end

        close_sheet()
        probe(h, secret)
      end, true },
    { "Cancel", function() close_sheet() end },
  })
  win:add(sheet)
  win:focus_on(saved and password or address)
end

connect_button.on_click = function() connect_sheet(nil) end

disconnect.on_click = function()
  if not server then return end

  local was = server

  server = nil
  there.root, there.path, there.entries, there.list.items = nil, nil, {}, {}
  there.title.text, there.where.text, there.foot.text = "Not connected", "", ""
  header.title, header.sub = "Transfer", "Not connected"
  win:ask(DISCONNECT, was.address, function(ok, why)
    say("let go of %s%s", was.address, ok and "" or (": " .. tostring(why)))
  end, "disconnect")
  win.dirty = true
end

--------------------------------------------------------------------------
-- New Folder: on the side that has the keyboard, or the server's.
--------------------------------------------------------------------------

new_folder.on_click = function()
  local p = here.list.focused and here or (there.path and there or here)

  close_sheet()

  local SW, SH = 420, 170

  sheet = ui.sheet{ title = "New Folder in " .. shown_path(p), w = SW, h = SH }

  local field = ui.field{ x = 18, y = 52, w = SW - 36, name = "Folder name",
                          text = files.free_name(p == here and p.path or "/", "New Folder")
                                 or "New Folder" }

  sheet:put(field)
  put_buttons(sheet, SW, SH, {
    { "Make", function()
        local n = (field.text or ""):match("^%s*(.-)%s*$")

        if n == "" or n:find("/", 1, true) then return end

        close_sheet()
        win:ask(MKDIR, files.join(p.path, n), function(ok, why)
          say("folder %s %s", files.join(p.path, n), ok and "made" or ("not made: " .. tostring(why)))
          if not ok then p.said = tostring(why) foot_of(p) end
          refresh(p)
        end, "mkdir")
      end, true },
    { "Cancel", function() close_sheet() end },
  })
  win:add(sheet)
  win:focus_on(field)
end

--------------------------------------------------------------------------
-- A name already there: asked once, in a sheet, while the copies after it
-- go on.
--------------------------------------------------------------------------

local function facts_words(a)
  if not a then return "not there any more" end

  local now = (fs.read("/Devices/clock") or {}).epoch or 0
  local when = math.type(a.modified) == "integer" and clock.relative(a.modified, now,
                                                                      kit_clock.offset) or ""

  return ("%s  %s"):format(a.kind == "directory" and "folder" or files.size(a.size or 0), when)
end

local function overwrite_sheet(j, to)
  local s = j.s or {}
  local item

  for _, it in ipairs(s.items or {}) do
    if it.to == to then item = it break end
  end

  if not item then return end

  local others = -1

  for _, it in ipairs(s.items or {}) do
    if it.state == "waiting" or it.state == "asking" then others = others + 1 end
  end

  close_sheet()

  local SW, SH = 560, 250
  local name, dir = to:match("([^/]+)$"), files.parent(to)
  local this = ui.sheet{ title = "Transfer", w = SW, h = SH }

  sheet = this
  this:put(ui.label{ x = 18, y = 48, w = SW - 36, role = "label",
                     text = ui.fitted(("%s is already in %s"):format(name, dir), SW - 36, "label") })

  local there_words = ui.label{ x = 18, y = 84, w = SW - 36, role = "ui", text = "Already there: \u{2026}" }
  local coming_words = ui.label{ x = 18, y = 108, w = SW - 36, role = "ui", text = "Copying: \u{2026}" }
  local same = ui.checkbox{ x = 18, y = 144, text = ("Do the same for the other %d"):format(others),
                            hidden = others < 1 }

  this:put(there_words)
  this:put(coming_words)
  this:put(same)
  say("%s is there already: asked", to)

  win:ask(FACTS, { to = to, from = item.from }, function(f)
    if sheet ~= this or not f then return end

    there_words.text = "Already there: " .. facts_words(f.there)
    coming_words.text = "Copying: " .. facts_words(f.coming)
  end, "facts")

  local function answer(word)
    local answers = fs.read(j.file .. ".answers")

    answers = type(answers) == "table" and answers or {}

    if same.checked and not same.hidden then answers.rest = word else answers[to] = word end

    fs.write(j.file .. ".answers", answers)
    j.answered[to] = true

    if same.checked then
      for _, x in ipairs(s.asking or {}) do j.answered[x] = true end
      j.answered_rest = true
    end

    say("%s answered %s%s", to, word, same.checked and " for the rest" or "")
    close_sheet()
  end

  put_buttons(this, SW, SH, {
    { "Replace", function() answer("replace") end, true },
    { "Keep Both", function() answer("both") end },
    { "Skip", function() answer("skip") end },
  })
  win:add(this)
end

--------------------------------------------------------------------------
-- The jobs, looked at a few times a second while one runs.
--------------------------------------------------------------------------

local function watch_jobs()
  local j = running()

  if not j then return false end

  local now = sys.ticks()

  if now - j.asked < HZ // 5 then return false end

  j.asked = now

  local s = fs.read(j.file .. ".state")

  if type(s) ~= "table" then
    if now - j.started > HZ * 10 then
      j.state, j.why = "failed", "cp never started"
      next_job()
      jobs_changed()
      return true
    end

    return false
  end

  j.s = s

  if s.state ~= "working" then
    j.took = (now - j.started) / HZ

    if s.state == "stopped" then
      j.state = j.pausing or "stopped"
    else
      j.state, j.why = s.state, s.why
    end

    say("%s %s: %s of %s files, %s%s", j.title, j.state, tostring(s.files_done),
        tostring(s.files), files.size(s.bytes_done or 0), j.why and (" - " .. j.why) or "")

    if j.toward then refresh(j.toward) end

    next_job()
  elseif not sheet then
    for _, to in ipairs(s.asking or {}) do
      if not j.answered[to] and not j.answered_rest then
        overwrite_sheet(j, to)
        break
      end
    end
  end

  jobs_changed()
  return true
end

function win:on_frame()
  local changed = watch_jobs()

  -- Awake while a copy runs; asleep otherwise.
  win.poll_wait_ticks = running() and math.max(1, TICK // 5) or nil
  return changed
end

--------------------------------------------------------------------------
-- The saved servers, behind the button at the top left.
--------------------------------------------------------------------------

local function servers_items()
  local items = {}

  for _, h in ipairs(remotehosts.list() or {}) do
    local scheme = protocol_of(h.name)

    items[#items + 1] = { text = h.name, note = WORDS[scheme],
                          on_choose = function() connect_sheet(h) end }
  end

  if #items > 0 then items[#items + 1] = { separator = true } end

  items[#items + 1] = { text = "Connect to Server\u{2026}", on_choose = function() connect_sheet(nil) end }
  return items
end

servers_button.menu = servers_items
servers_button.on_click = function()
  win:open_menu(win.origin_x + servers_button.x, win.origin_y + L.head, servers_items())
end

--------------------------------------------------------------------------
-- What a script reads: where each side is, and how the copies stand.
--------------------------------------------------------------------------

local status = ui.view{ x = 0, y = 0, w = 1, h = 1 }

status.control = "status"
status.name = "Transfer status"

function status:read()
  local words = {}

  for _, j in ipairs(jobs) do
    words[#words + 1] = ("%s: %s"):format(j.title, j.state)
  end

  return ("server %s; here %s; there %s; copies %s"):format(
    server and server.address or "none", tostring(here.path), tostring(there.path),
    #words > 0 and table.concat(words, ", ") or "none")
end

--------------------------------------------------------------------------
-- Put together.
--------------------------------------------------------------------------

win:add(header)
win:add(here.view)
win:add(there.view)
win:add(copies_title)
win:add(pause_all)
win:add(clear_done)
win:add(job_list)
win:add(job_pause)
win:add(job_resume)
win:add(job_stop)
win:add(job_remove)
win:add(job_show)
win:add(status)

jobs_changed()
show(here, here.path)

-- An address handed in - `wm transfer ftp://mirror` - opens Connect with it.
local asked = tostring(args or ""):match("^%s*(.-)%s*$")

if asked ~= "" then
  local h = parse(asked)

  connect_sheet(h and { name = h.address, address = h.address, port = h.port,
                        user = h.user, scheme = h.scheme } or nil)
end

win:run()
