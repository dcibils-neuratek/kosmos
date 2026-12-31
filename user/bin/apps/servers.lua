-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon servers
-- kosmos: name Servers
-- kosmos: section System
-- kosmos: about Web, SSH, screen, files and chat, served from this machine
-- kosmos: needs processes sharing firewall
-- kosmos: place web | Web server | http site
-- kosmos: place ssh | SSH | remote terminal
-- kosmos: place telnet | Telnet | remote terminal
-- kosmos: place vnc | Screen sharing | vnc remote
-- kosmos: place chat | Chat server | irc people rooms
-- kosmos: place sharing | File sharing | smb folders network
-- kosmos: folders www read, Keys, Preferences/servers
-- Every network server this machine can run, in one window.
--
--   wm servers
--   wm servers:telnet        open on that server's page (ssh, vnc, web)
--   wm servers:sharing       File sharing: folders of /Home over SMB
--
-- **As `docs/servers.html` draws it**, and Diego's word on the drawing:
-- "The mockup looks great". His ask, 29 September: "a servers app that hold
-- all servers like web, telnet, vnc, etc like the preferences app but with
-- servers configuration so we can config and activate/deactivate network
-- servers" (`roadmap.md`, remote). Preferences' shape - a list on the left,
-- a page of cards on the right - with a server where it has a part.
--
-- **A manager rather than the servers**, as the Web Server window was, and
-- this takes its place. A server is a program of its own - `httpd`,
-- `telnetd` - which writes its state and its last lines under
-- `/Temporary/<name>` and does not know a window is watching; this starts
-- one through the desktop, ends one through it, and reads what it wrote.
-- Running is a process of that name existing, never what a file last said:
-- a server that was ended rather than asked writes nothing on the way out.
--
-- **A page a server, each named with the protocol it speaks** - as
-- `docs/servers-rework.html` draws it, and Diego's word on 1 December
-- 2026: "go with all as drawn, build it". Telnet and SSH had shared one
-- page and one name, *Command line*: "its confusing is all inside command
-- line", "Every server should have its configuration panel", "also it
-- should say what protocol it uses". So the list says Web, SSH, Telnet,
-- Screen sharing and File sharing, each with On or Off at its right
-- (`docs/uireview.md`), and every page begins its Set up with the protocol. **SSH's keys are on
-- SSH's page** - this machine's, and the keys let in - where they had been
-- on Preferences' Lock page: "the keys for the ssh server should be easy to
-- generate and confiture from the ssh server panel".
--
-- **Its settings are `/Home/Preferences/servers`**, a table a server; the
-- shell starts what is marked to start with the machine, at boot. The
-- screen is `vncd` (`roadmap.md` remote 7), which reads its password and
-- whether a viewer may use the keyboard and the pointer from there at each
-- connection - and which the window manager starts, not the shell, since
-- it is what lends it the desktop.

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = ui.theme
local L = ui.layout

-- 900 tall, because the SSH page is: its key, the keys let in and its
-- sessions (`roadmap.md`, the Servers rework). It was 600 while every page
-- was a few rows. A page taller than the window scrolls.
local W, H = 760, 900
local SIDE = 216
local prefs = use("/Kosmos/Libraries/prefs.lua")
local machinename = use("/Kosmos/Libraries/machinename.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local files = use("/Kosmos/Libraries/files.lua")

local win, err = ui.window{ title = "Servers", w = W, h = H, x = 140, y = 90,
                            header = true }

if not win then
  print("servers: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- The servers, and what each needs to be started.
--------------------------------------------------------------------------

--
-- **File sharing** (`docs/sharing.md` N12c, `docs/sharing.html`'s fifth
-- state): folders of `/Home` offered to the Mac's Finder and Windows over
-- SMB. Not a program this window starts: `smbd` is a server init starts at
-- every boot, idle, and this tells it what to share through its door
-- (`smbdproto.h`), which the namespace lends this window because the image
-- serves it and it says `kosmos: needs sharing`. So it is `door`, not
-- `program`, and running is what `smbd` says rather than a process existing.
--

-- Each server's defaults are what init, the window manager and `vncd` take
-- when nothing is kept: nothing starts with the machine until it is chosen.
local SERVERS = {
  { id = "web", name = "Web", icon = "network", program = "httpd",
    what = "HTTP", protocol = "HTTP/1.1, not encrypted", status = "/Temporary/httpd/status", log = "/Temporary/httpd/log",
    defaults = { port = 80, folder = "/Home/www", at_start = false },
    args = function(c) return ("%d %s"):format(c.port, files.quote(c.folder)) end,
    reach = function(a, c) return ("http://%s%s"):format(a, c.port == 80 and "" or (":" .. c.port)) end },
  { id = "ssh", name = "SSH", icon = "run", program = "sshd",
    what = "SSH",
    protocol = "SSH 2, encrypted; scp and sftp",
    status = "/Temporary/sshd/status", log = "/Temporary/sshd/log",
    defaults = { port = 22, at_start = false, keys_only = false },
    args = function(c) return tostring(c.port) .. (c.keys_only and " keys" or "") end,
    reach = function(a, c) return ("ssh %s%s"):format(a, c.port == 22 and "" or (" -p " .. c.port)) end },
  { id = "telnet", name = "Telnet", icon = "run", program = "telnetd",
    what = "Telnet",
    status = "/Temporary/telnetd/status", log = "/Temporary/telnetd/log",
    defaults = { port = 23, at_start = false },
    args = function(c) return tostring(c.port) end,
    reach = function(a, c) return ("telnet %s%s"):format(a, c.port == 23 and "" or (" " .. c.port)) end },
  { id = "vnc", name = "Screen sharing", icon = "display", program = "vncd",
    what = "VNC", protocol = "RFB 3.8", status = "/Temporary/vncd/status", log = "/Temporary/vncd/log",
    defaults = { port = 5900, at_start = false, password = "", control = false },
    args = function(c) return tostring(c.port) end,
    reach = function(a, c) return ("vnc://%s%s"):format(a, c.port == 5900 and "" or (":" .. c.port)) end },
  { id = "sharing", name = "File sharing", icon = "folder", door = true,
    what = "SMB", protocol = "SMB 2 and 3, signed",
    defaults = { port = 445, at_start = false, account = "",
                 shares = {} },
    reach = function(a) return ("smb://%s"):format(a) end },
  { id = "chat", name = "Chat", icon = "comment", program = "ircd",
    what = "IRC", protocol = "IRC over TLS 1.2, encrypted",
    status = "/Temporary/ircd/status", log = "/Temporary/ircd/log",
    defaults = { port = 6697, at_start = false, join = "password", people = {}, channels = {} },
    args = function(c) return tostring(c.port) end,
    reach = function(a, c) return ("%s:%d"):format(a, c.port) end },
}

local BY_ID = {}

for _, s in ipairs(SERVERS) do BY_ID[s.id] = s end

-- What is kept: each server's table, with its defaults under what is missing.
local saved = prefs.read("servers")

local function config(s)
  local c = type(saved[s.id]) == "table" and saved[s.id] or {}

  for k, v in pairs(s.defaults) do
    if c[k] == nil then c[k] = v end
  end

  saved[s.id] = c
  return c
end

local function keep()
  prefs.write("servers", saved)
end

--------------------------------------------------------------------------
-- Is it running, and where is this machine?
--------------------------------------------------------------------------

local netprogram = use("/Kosmos/Libraries/netprogram.lua")

-- What `smbd` last said, asked once a pass: its door answers at once.
local smbd_state = nil

local function sharing_state(fresh)
  if fresh or not smbd_state then
    smbd_state = fs.has_sharing() and fs.sharing_state() or nil
  end

  return smbd_state
end

local function running(s)
  if s.door then
    local st = sharing_state()
    return (st and st.state ~= "stopped") and true or nil
  end

  return s.program and netprogram.running(s.program) or nil
end

local function address()
  local net = fs.net_info("/Network")
  local a = net and net.address

  if ipv4.given(a) then return ipv4.text(a), net end

  return nil, net
end

local said = ""                     -- the last thing a verb said, for a moment

-- The first row of every page's Set up: which protocol it speaks.
local function protocol_row(s)
  return { label = "Protocol", value = s.what, note = s.protocol }
end


-- File sharing, started: the folders and then the account, as `smbd`
-- wants them - each refusal said as it comes.
local function start_sharing(c)
  if not fs.has_sharing() then
    said = "this window has no access to file sharing"
    return
  end

  if #c.shares == 0 then
    said = "share a folder of /Home first"
    return
  end

  if c.account == "" then
    said = "first, name the account visitors sign in with"
    return
  end

  local ok, why = fs.sharing_kept(c.account)

  if not ok then
    said = "give " .. c.account .. " a password first"
    return
  end

  ok, why = fs.sharing_shares(c.shares)

  if ok then
    ok, why = fs.sharing_start{ account = c.account, hostname = machinename.get(), port = c.port }
  end

  said = ok and "" or ("could not share: " .. tostring(why))
  sharing_state(true)
end

local function start(s)
  local c = config(s)

  if s.door then
    start_sharing(c)
    return
  end

  if running(s) then return end

  if s.id == "chat" then
    local missing = c.join == "password" and not c.password and "set a password first"
                    or c.join == "people" and #c.people == 0 and "add a person first"

    if missing then
      said = missing
      return
    end
  end

  if s.id == "web" then
    local attrs = fs.getattr(c.folder)

    if not attrs or attrs.kind ~= "directory" then
      said = c.folder .. " is not a folder here"
      return
    end
  end

  -- Through the desktop, as the Deskbar starts anything: then it is the
  -- desktop's child, and this window closing does not end it.
  local ok, why = fs.send("/Running/wm", { type = "launch", program = s.program,
                                           args = s.args(c) })

  said = ok and "" or ("could not start " .. s.name .. ": " .. tostring(why))
end

local switches = {}                 -- a server's switch, by its id

local function stop(s)
  if s.door then
    local ok, why = fs.sharing_stop()

    said = ok and "" or ("could not stop " .. s.name .. ": " .. tostring(why))
    sharing_state(true)
    return
  end

  if not running(s) then return end

  -- It closes its connections and ends, which the page then shows.
  win:ask_with("/Kosmos/Libraries/netprogram.lua", "stop", s.program, function(ok, why)
    said = ok and "" or ("could not stop " .. s.name .. ": " .. tostring(why))
    if not ok and switches[s.id] then switches[s.id].on = running(s) ~= nil end
    print(ok and "servers: stopped " .. s.name or "servers: " .. said)
    win.dirty = true
  end)
end

--------------------------------------------------------------------------
-- The window: the list on the left, a page of cards on the right.
--------------------------------------------------------------------------

local function wanted()
  local a = tostring(args or ""):match("^%s*(%S*)")

  return BY_ID[a] and a or "all"
end

local showing = wanted()

-- The three dots (`docs/dots.html`): their rows made below, with the pages.
local dots_items
local dots = ui.dots(function() return dots_items() end)

local header = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "",
                          right = { dots }, title_bar = true }

local cards = ui.cards{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head,
                        width = 500, scrolls = true }

local log = ui.list{ x = SIDE + L.page_side, y = H - 150, w = W - SIDE - 2 * L.page_side,
                     h = 150 - L.page_foot, items = {}, hidden = true,
                     follow = { "left", "right", "bottom" } }

log.selected = 0

local items = { { id = "all", name = "All servers", icon = "system" }, { gap = true } }
local items_shown = items           -- the sidebar's pages, for the three dots

for _, s in ipairs(SERVERS) do
  items[#items + 1] = { id = s.id, name = s.name, icon = s.icon }
end

-- Each server's On or Off at its right in the list, as it stands now.
local function side_states()
  for _, it in ipairs(items) do
    local sv = BY_ID[it.id]

    if sv then it.note = running(sv) and "On" or "Off" end
  end
end

local rebuild                       -- forward: the list calls it

-- **The list and its ground follow the bottom edge**, as Preferences' do:
-- without it a window made taller drew nothing below where it opened, and
-- what was on the screen there stayed in the window (Diego, 1 December
-- 2026: "the screen look distorted when resizing").

local side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2,
                         items = items, selected = showing,
                         follow = { "left", "top", "bottom" },
                         on_select = function(_, id)
                           showing, cards.scroll = id, 0
                           rebuild()
                         end }

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H,
                             follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Servers",
         theme.text, nil, "title")
end

-- The log under the cards moves with them, and is as tall as the window
-- leaves it, `LOG_MIN` at the least.
local LOG_MIN = 120

function cards:below() return log.hidden and 0 or L.between + LOG_MIN end

function cards:on_place()
  log.y = self.y + (self.content_h or 0) + L.between - self.scroll
  log.h = math.max(LOG_MIN, self.y + self.h - L.page_foot - log.y)
end

function win:on_resize() cards:place() end

win:add(side_ground)
win:add(side)
win:add(cards)
win:add(log)
win:add(header)

--------------------------------------------------------------------------
-- The pages.
--------------------------------------------------------------------------

-- The switch for a server, which starts and ends it.
local function run_switch(s)
  local sw = ui.switch{ on = running(s) ~= nil,
                        on_change = function(_, on)
                          if on then start(s) else stop(s) end
                        end }

  switches[s.id] = sw
  return sw
end

local function start_switch(s)
  local c = config(s)

  return ui.switch{ on = c.at_start == true,
                    on_change = function(_, on)
                      c.at_start = on
                      keep()
                    end }
end

-- A field that keeps a number or a folder when it is changed.
local function field(s, key, w, number)
  local c = config(s)

  return ui.field{ w = w, text = tostring(c[key]),
                   on_change = function(self, text)
                     local v = number and tonumber(text) or text:match("^%s*(.-)%s*$")

                     if v and v ~= "" and (not number or (v >= 1 and v <= 65535)) then
                       c[key] = v
                       keep()
                     end
                   end }
end

local function state_of(s)
  local id = running(s)
  local status = s.status and fs.read(s.status)

  status = type(status) == "table" and status or {}

  if s.door then
    local st = sharing_state()

    if not st then return "no file sharing access", status end
    if st.state == "stopped" then return "stopped", status end
    if st.state == "waiting" then
      return "waiting for the network", status
    end

    return ("sharing %d folder%s · %d connected"):format(st.shares, st.shares == 1 and "" or "s",
                                                       st.connections), status
  end

  if not s.program then return "not built yet", status end
  if not id then return "stopped", status end

  if s.id == "web" then
    return ("running · %d served, %d refused"):format(status.served or 0,
                                                     status.refused or 0), status
  end

  if s.id == "telnet" or s.id == "ssh" then
    local n = #(status.sessions or {})

    return ("running · %d session%s"):format(n, n == 1 and "" or "s"), status
  end

  if s.id == "chat" then
    local n, rooms = #(status.people or {}), status.rooms or 0

    return ("running · %d %s in %d room%s"):format(n, n == 1 and "person" or "people", rooms,
                                                   rooms == 1 and "" or "s"), status
  end

  if s.id == "vnc" then
    local n = #(status.viewers or {})

    return ("running · %d viewer%s"):format(n, n == 1 and "" or "s"), status
  end

  return "running", status
end

--
-- Who may connect to each server, which the firewall decides
-- (`docs/firewall.md`): asked on the window's worker, and changed in the
-- Firewall window.
--
local reach = {}                    -- a server's id -> the words, as last heard
local asking_reach = false

local ASK_REACH = [[local firewall = use("/Kosmos/Libraries/firewall.lua")
local st, why = firewall.look()
if not st then return nil, why end
local out = {}
for _, s in ipairs(firewall.SERVICES) do
  out[s.id] = firewall.REACH_WORDS["local"]
  for _, p in ipairs(st.programs) do
    if p.file == s.file then out[s.id] = firewall.REACH_WORDS[p.reach] end
  end
  if not st.on then out[s.id] = "Anyone: the firewall is off"
  elseif st.cut then out[s.id] = "Nobody: everything is disconnected"
  elseif not st.home then out[s.id] = "Nobody: this is a Public network" end
end
return out]]

local function ask_reach()
  if asking_reach then return end

  asking_reach = true
  win:ask(ASK_REACH, nil, function(got)
    asking_reach = false
    reach = got or {}
  end, "who may connect")
end

local function firewall_button(id)
  return ui.button{ text = "Change\u{2026}", name = "Who may connect", on_click = function()
    fs.send("/Running/wm", { type = "launch", program = "firewall",
                             args = "incoming" .. (id and " " .. id or "") })
  end }
end

local function page_all()
  local a, net = address()
  local rows = {}

  for _, s in ipairs(SERVERS) do
    local state = state_of(s)

    -- A server not built has its switch drawn disabled, saying so: a
    -- control that moves and does nothing is the thing this window must not
    -- have, and a disabled one does not move.
    rows[#rows + 1] = { label = s.name,
                        control = (s.program or s.door) and run_switch(s)
                                  or ui.switch{ disabled = true },
                        note = s.what .. " · " .. state
                               .. ((a and (s.program or s.door)) and (" · " .. s.reach(a, config(s))) or "") }
  end

  return {
    { name = "Servers", rows = rows },
    { name = "This machine", rows = {
        { label = "Address", value = a or "none yet",
          note = (net and net.addressed_by == "dhcp") and "DHCP"
                 or (net and net.addressed_by == "asking") and "Waiting for DHCP"
                 or "Manual" },
        { label = "Who may connect", note = "Set in Firewall, for each server",
          control = firewall_button() } } },
  }
end

local function page_web(s)
  return {
    { name = "", rows = {
        { label = "Running", note = state_of(s), control = run_switch(s) } } },
    { name = "Set up", rows = {
        protocol_row(s),
        { label = "Port", control = field(s, "port", 80, true) },
        { label = "Folder",
          control = field(s, "folder", 200, false) },
        { label = "Start with the machine", control = start_switch(s) } } },
  }
end

local panel = use("/Kosmos/Libraries/panel.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local sheet = nil                   -- the one sheet open, on any page

-- A session's line, as `telnetd` and `sshd` publish them: who, how they
-- signed in, what it is, and since when.
local clock = use("/Kosmos/Libraries/clock.lua")

local function session_rows(s, status)
  local rows = {}
  local now = (fs.read("/Devices/clock") or {}).epoch

  for _, who in ipairs(status.sessions or {}) do
    local from = tostring(who.from)
    local parts = {}

    if who.user then
      parts[#parts + 1] = tostring(who.user) .. (who.how == "key"
        and (", by the key " .. tostring(who.key or "")) or ", by the password")
    end

    if who.since and now then parts[#parts + 1] = "since " .. clock.relative(who.since, now) end

    if who.kind == "files" then
      parts[#parts + 1] = "files, by SFTP"
    elseif who.running then
      parts[#parts + 1] = "running " .. tostring(who.running)
    else
      parts[#parts + 1] = "in " .. tostring(who.cwd or "/Home")
    end

    rows[#rows + 1] = {
      label = from, note = table.concat(parts, " · "),
      control = ui.button{ text = "Disconnect", on_click = function()
        fs.send("/Running/" .. s.program, { type = "disconnect", from = from })
      end } }
  end

  if #rows == 0 then
    rows[1] = { label = "No sessions" }
  end

  return rows
end

--
-- **Telnet**: this machine's command line, not encrypted - the password
-- and everything after it readable on the way, which its page says.
--
local function page_telnet(s)
  local _, status = state_of(s)

  return {
    { name = "", rows = {
        { label = "Running", note = state_of(s), control = run_switch(s) } } },
    { name = "Set up", rows = {
        protocol_row(s),
        { label = "Port", control = field(s, "port", 80, true) },
        { label = "Not encrypted. Use SSH where you can." },
        { label = "Start with the machine", control = start_switch(s) } } },
    { name = "Sessions", rows = session_rows(s, status) },
  }
end

--
-- **SSH** (`docs/ssh.md` S6, `docs/servers-rework.html`): the server, and
-- its keys. The window manager holds the keyring's `ssh` door and answers
-- `ssh_state`, `ssh_allow`, `ssh_forbid` and `ssh_rekey`; a key pair for
-- another machine is made here, by the SSH Kit in this process, and its
-- private half saved where the person says and kept by nothing else.
--
local sshkit = use("/Kosmos/Kits/ssh")
local KEYS_FOLDER = "/Home/Keys"
local ssh_now = nil                 -- what `ssh_state` last said
local ssh_buttons = {}              -- for the display harness: name -> view

local function read_ssh(fresh)
  if fresh or not ssh_now then
    local r = fs.send("/Running/wm", { type = "ssh_state" })

    ssh_now = (type(r) == "table" and r.ok) and r or { error = type(r) == "table" and r.error or r }
  end

  return ssh_now
end

-- A sheet put up, and where its buttons are, for the display harness.
local function show_sheet(name)
  win:add(sheet)

  local p = sheet.panel

  for _, c in ipairs(p.children or {}) do
    if c.text and c.on_click then
      print(("servers: sheet %s button %s at %d,%d"):format(name, c.text,
            p.x + c.x + c.w // 2, p.y + c.y + c.h // 2))
    end
  end
end

local function said_and_rebuild(text)
  said = text
  print("servers: " .. text)
  read_ssh(true)
  rebuild()
end

-- *Make a new key*: asked first, since every machine that connected
-- before will refuse until its line for this one is taken out.
local function rekey_sheet()
  sheet = ui.sheet{ title = "Make a new key for this machine?", w = 420, h = 170,
                    on_close = function() sheet = nil end }
  sheet:put(ui.label{ x = 18, y = 58, w = 384,
                      text = "Machines that connected before will see that the key changed," })
  sheet:put(ui.label{ x = 18, y = 80, w = 384,
                      text = "and refuse to connect until you remove their line for this one." })
  sheet:put(ui.button{ x = 420 - 18 - 140, y = 120, w = 140, h = 26, text = "Make New Key",
                       on_click = function()
                         local r = fs.send("/Running/wm", { type = "ssh_rekey" })

                         sheet:close()
                         said_and_rebuild((type(r) == "table" and r.ok)
                           and ("a new key: " .. tostring(r.host))
                           or ("no new key: " .. tostring(type(r) == "table" and r.error or r)))
                       end })
  sheet:put(ui.button{ x = 420 - 18 - 140 - 104, y = 120, w = 96, h = 26, text = "Cancel",
                       on_click = function() sheet:close() end })
  show_sheet("rekey")
  print("servers: the new key sheet open")
end

-- *Add a key*: the line of an `id_ed25519.pub`, pasted, or read from a
-- `.pub` file chosen in the Open window.
local function let_in(line)
  local r = fs.send("/Running/wm", { type = "ssh_allow", line = line })

  said_and_rebuild((type(r) == "table" and r.ok) and ("let in: " .. tostring(r.name))
                   or ("not let in: " .. tostring(type(r) == "table" and r.error or r)))
end

local function add_sheet()
  local f

  sheet = ui.sheet{ title = "Add a key", w = 460, h = 200,
                    on_close = function() sheet = nil end }
  f = ui.field{ x = 18, y = 64, w = 424, h = 26, text = "", hint = "ssh-ed25519 AAAA... name",
                on_enter = function(_, text)
                  sheet:close()
                  let_in(text)
                end }
  sheet:put(f)
  sheet:put(ui.label{ x = 18, y = 100, w = 424,
                      text = "Paste ~/.ssh/id_ed25519.pub here, or choose the file" })
  sheet:put(ui.button{ x = 18, y = 144, w = 130, h = 26, text = "Choose File…",
                       on_click = function()
                         sheet:close()

                         local chooser = panel.open{ start = "/Home", title = "Add a key",
                           button = "Add",
                           endings = { "pub" },
                           on_choose = function(path)
                             local text = fs.read(path)

                             if type(text) ~= "string" then
                               said_and_rebuild("could not read " .. path)
                             else
                               let_in(text)
                             end
                           end }

                         if chooser then chooser:run() end
                       end })
  sheet:put(ui.button{ x = 460 - 18 - 96, y = 144, w = 96, h = 26, text = "Add",
                       on_click = function()
                         local text = f.text or ""

                         sheet:close()
                         let_in(text)
                       end })
  sheet:put(ui.button{ x = 460 - 18 - 96 - 104, y = 144, w = 96, h = 26, text = "Cancel",
                       on_click = function() sheet:close() end })
  show_sheet("add")
  win:focus_on(f)
  print("servers: the add key sheet open")
end

-- *Make a key for another machine*: a pair made here; its public half let
-- in at once, its private half saved to `/Home/Keys/<name>`, to be copied
-- to the other machine's `~/.ssh/`.
local function make_key(name)
  name = tostring(name or ""):match("^%s*(.-)%s*$")

  if name == "" or #name > 60 or name:find("[%s/\\:]") then
    said_and_rebuild("a key's name is one word of 60 characters at most")
    return
  end

  local path = KEYS_FOLDER .. "/" .. name

  if fs.getattr(path) then
    said_and_rebuild(path .. " is there already")
    return
  end

  local private, line, fingerprint = sshkit.keypair(name)

  if not private then
    said_and_rebuild("no key made: " .. tostring(line))
    return
  end

  files.make_folder(KEYS_FOLDER)

  local ok, why = fs.write(path, private)

  private = nil

  if not ok then
    said_and_rebuild("couldn't save the key: " .. tostring(why))
    return
  end

  fs.write(path .. ".pub", line)

  local r = fs.send("/Running/wm", { type = "ssh_allow", line = line, name = name })

  if not (type(r) == "table" and r.ok) then
    said_and_rebuild("saved to " .. path .. ", but not let in: "
                     .. tostring(type(r) == "table" and r.error or r))
    return
  end

  print(("servers: a key made for %s, %s, saved to %s"):format(name, fingerprint, path))
  said_and_rebuild(("saved to %s - on the other machine: ssh -i ~/.ssh/%s"):format(path, name))
end

local function make_sheet()
  local f

  sheet = ui.sheet{ title = "Make a key for another machine", w = 460, h = 230,
                    on_close = function() sheet = nil end }
  sheet:put(ui.label{ x = 18, y = 56, w = 424,
                      text = "Makes a key pair and lets its public half in. The private" })
  sheet:put(ui.label{ x = 18, y = 76, w = 424,
                      text = "half goes in " .. KEYS_FOLDER .. ". Copy it to the other machine." })
  f = ui.field{ x = 18, y = 112, w = 424, h = 26, text = "", hint = "its name: thinkpad",
                on_enter = function(_, text)
                  sheet:close()
                  make_key(text)
                end }
  sheet:put(f)
  sheet:put(ui.label{ x = 18, y = 146, w = 424,
                      text = "Then put the file in ~/.ssh/ there, and ssh -i ~/.ssh/<name>" })
  sheet:put(ui.button{ x = 460 - 18 - 120, y = 184, w = 120, h = 26, text = "Make Key",
                       on_click = function()
                         local text = f.text or ""

                         sheet:close()
                         make_key(text)
                       end })
  sheet:put(ui.button{ x = 460 - 18 - 120 - 104, y = 184, w = 96, h = 26, text = "Cancel",
                       on_click = function() sheet:close() end })
  show_sheet("make")
  win:focus_on(f)
  print("servers: the make key sheet open")
end

local function page_ssh(s)
  local c = config(s)
  local _, status = state_of(s)
  -- Asked each time the page is made, which is when a server's state
  -- changes - a session coming or going - so a key's *last used* is new.
  local r = read_ssh(true)
  local now = (fs.read("/Devices/clock") or {}).epoch

  ssh_buttons = {}

  local function button(name, text, fn)
    local b = ui.button{ text = text, on_click = fn }

    ssh_buttons[name] = b
    return b
  end

  local sign_in = ui.segments{ items = { "Key or password", "Key only" },
                               on = c.keys_only and 2 or 1,
                               on_change = function(_, i)
                                 c.keys_only = i == 2
                                 keep()
                                 said = running(s) and "from the next start of SSH" or ""
                                 print("servers: ssh sign in with "
                                       .. (c.keys_only and "a key only" or "a key or the password"))
                               end }

  ssh_buttons.sign_in = sign_in

  local host = r.host or status.fingerprint
  local keys = {}

  local function when(t)
    return (t and t > 0 and now) and clock.relative(t, now) or nil
  end

  for _, k in ipairs(r.keys or {}) do
    local name = tostring(k.name)
    local added, used = when(k.added), when(k.used)

    keys[#keys + 1] = {
      label = name,
      note = "Ed25519 · " .. tostring(k.fingerprint)
             .. (added and (" · added " .. added) or "")
             .. " · " .. (used and ("last used " .. used) or "never used"),
      control = button("remove " .. name, "Remove", function()
        local got = fs.send("/Running/wm", { type = "ssh_forbid", name = name })

        said_and_rebuild((type(got) == "table" and got.ok) and (name .. " is no longer let in")
                         or ("not removed: " .. tostring(type(got) == "table" and got.error or got)))
      end) }
  end

  if #keys == 0 then
    keys[1] = { label = "No keys", note = "Only the password signs in" }
  end

  keys[#keys + 1] = { label = "A key for another machine",
                      note = "Private key saved in " .. KEYS_FOLDER,
                      control = button("make", "Make Key…", make_sheet) }
  keys[#keys + 1] = { label = "A key from another machine",
                      note = "Paste or choose its .pub file",
                      control = button("add", "Add Key…", add_sheet) }

  return {
    { name = "", rows = {
        { label = "Running", note = state_of(s), control = run_switch(s) } } },
    { name = "Set up", rows = {
        protocol_row(s),
        { label = "Port", control = field(s, "port", 80, true) },
        { label = "Sign in with",
          note = "Set the password in Preferences, Lock",
          control = sign_in },
        { label = "Start with the machine", control = start_switch(s) } } },
    { name = "Host key", rows = {
        { label = "Ed25519", note = host and tostring(host) or tostring(r.error or "the keyring did not answer"),
          control = host and button("copy", "Copy", function()
            local ok = wmproto.copy(tostring(host))

            said = ok and "the fingerprint copied" or "not copied"
            rebuild()
          end) or nil },
        { label = "New host key",
          note = "Machines that connected before will warn",
          control = button("rekey", "New Key…", rekey_sheet) } } },
    { name = "Keys let in", rows = keys },
    { name = "Sessions", rows = session_rows(s, status) },
  }
end

-- The screen's password: kept as typed, emptied as well - an empty one is
-- the choice to have none - and eight characters at most, which is all
-- VNC's own authentication reads.
local function password_field(s)
  local c = config(s)

  return ui.field{ w = 120, text = tostring(c.password or ""), secret = true,
                   hint = "none",
                   on_change = function(_, text)
                     c.password = text:sub(1, 8)
                     keep()
                   end }
end

local function page_vnc(s)
  local _, status = state_of(s)
  local groups = {
    { name = "", rows = {
        { label = "Running", note = state_of(s), control = run_switch(s) } } },
    { name = "Set up", rows = {
        protocol_row(s),
        { label = "Port", control = field(s, "port", 80, true) },
        { label = "Allow control",
          control = ui.switch{ on = config(s).control == true,
                               on_change = function(_, on)
                                 config(s).control = on
                                 keep()
                               end } },
        { label = "Password",
          note = "Up to 8 characters",
          control = password_field(s) },
        { label = "Start with the machine", control = start_switch(s) } } },
  }

  local viewers = {}

  for _, who in ipairs(status.viewers or {}) do
    local from = tostring(who.from)

    viewers[#viewers + 1] = {
      label = from,
      note = ("%d-bit colour"):format(tonumber(who.bpp) or 32),
      control = ui.button{ text = "Disconnect", on_click = function()
        fs.send("/Running/vncd", { type = "disconnect", from = from })
      end } }
  end

  if #viewers == 0 then
    viewers[1] = { label = "No viewers" }
  end

  groups[#groups + 1] = { name = "Viewers", rows = viewers }
  return groups
end

--
-- **File sharing, as drawn** (`docs/sharing.html`): on or off, the address,
-- which folders of `/Home`, who may sign in, and how it is set up. Each
-- folder read only or read and write, as drawn - writing since smbd writes
-- (N14); encryption until libsmb2's server can ask a client to seal; This
-- network only and who is connected come with N12c-3.
--
local sharing_switch, share_button, password_button, account_field = nil, nil, nil, nil
local disconnects = {}

-- Whether the account has a password, asked of smbd once a name and kept:
-- a question that is not STATE waits for smbd's serving thread, up to a
-- tenth of a second, which is no thing to ask at every repaint.
local kept_for = nil

local function password_kept(name)
  if name == "" or not fs.has_sharing() then return false end

  if not kept_for or kept_for.name ~= name then
    kept_for = { name = name, kept = fs.sharing_kept(name) and true or false }
  end

  return kept_for.kept
end

-- The folders, sent again when sharing is on: smbd takes them one at a time
-- and a change while serving takes effect from the next connection.
local function shares_changed(s)
  keep()

  if running(s) then
    local ok, why = fs.sharing_shares(config(s).shares)

    said = ok and "" or ("the folders: " .. tostring(why))
  end
end

-- A folder chosen in the Open window's folder mode: its last name, made
-- unique, is the share's name - "Music", then "Music 2".
local function share_folder(s, path)
  local c = config(s)

  if path ~= "/Home" and path:sub(1, 6) ~= "/Home/" then
    said = path .. " is not in /Home"
    return
  end

  for _, sh in ipairs(c.shares) do
    if sh.path == path then
      said = ("you already share %s as %s"):format(path, sh.name)
      return
    end
  end

  local base = path:match("([^/]+)$") or "Home"
  local name, n = base, 1
  local taken = function(x)
    for _, sh in ipairs(c.shares) do
      if sh.name:lower() == x:lower() then return true end
    end
    return false
  end

  while taken(name) do
    n = n + 1
    name = base .. " " .. n
  end

  c.shares[#c.shares + 1] = { name = name, path = path }
  shares_changed(s)
  print(("servers: sharing %s as %s"):format(path, name))
end

-- The password, typed once into a sheet and sent: smbd keeps its NT hash,
-- and nothing here keeps anything.
local function change_password(s)
  local c = config(s)

  if c.account == "" then
    said = "name the account first"
    rebuild()
    return
  end

  sheet = ui.sheet{ title = "A password for " .. c.account, w = 380, h = 190,
                    on_close = function() sheet = nil end }

  local field
  local function set()
    local ok, why = fs.sharing_account(c.account, field.text or "")

    field.text = ""

    if not ok then
      said = tostring(why)
    else
      said = ""
      print("servers: " .. c.account .. "'s password kept")
    end

    kept_for = nil
    sheet:close()
    rebuild()
  end

  field = ui.field{ x = 18, y = 64, w = 344, h = 26, text = "", secret = true,
                    hint = "password", on_enter = set }

  sheet:put(field)
  sheet:put(ui.button{ x = 380 - 18 - 96, y = 140, w = 96, h = 26, text = "Set",
                       on_click = set })
  sheet:put(ui.button{ x = 380 - 18 - 96 - 104, y = 140, w = 96, h = 26, text = "Cancel",
                       on_click = function() field.text = ""; sheet:close() end })
  win:add(sheet)
  win:focus_on(field)
  print("servers: the password sheet open")
end

-- The account's name, kept as it is typed: a name without spaces or the
-- characters a path uses, shorter than smbd's 64.
local function account_field_of(c)
  account_field = ui.field{ w = 160, text = c.account,
                            on_change = function(_, text)
                              local v = text:match("^%s*(.-)%s*$")

                              if #v < 64 and not v:find("[%s\\/:]") then
                                c.account = v
                                keep()
                              end
                            end }
  return account_field
end

local function page_sharing(s)
  local c = config(s)
  local a = address()
  local state = state_of(s)
  local kept = password_kept(c.account)

  sharing_switch = run_switch(s)

  local folders = {}

  for i, sh in ipairs(c.shares) do
    local size = fs.getattr(sh.path)

    -- Read only or read and write, as drawn, and Remove beside them.
    folders[#folders + 1] = {
      label = sh.name,
      note = sh.path .. (size and "" or " · not there now"),
      control = ui.dropdown{ name = sh.name .. " access",
                             choices = { { "read", "Read only" }, { "write", "Read and write" },
                                         { "remove", "Remove" } },
                             value = sh.write and "write" or "read",
                             on_change = function(_, v)
                               if v == "remove" then
                                 table.remove(c.shares, i)
                               else
                                 sh.write = v == "write" or nil
                               end

                               shares_changed(s)
                               rebuild()
                             end } }
  end

  -- The folder window runs as the Open window always does, until it is
  -- closed - this window waits behind it.
  share_button = ui.button{ text = "Share Folder…", on_click = function()
    local chooser = panel.folder{ start = "/Home", title = "Share a folder of /Home",
                                  button = "Share",
                                  on_choose = function(path)
                                    share_folder(s, path)
                                    rebuild()
                                  end }

    if chooser then chooser:run() end
  end }

  folders[#folders + 1] = { label = #c.shares == 0 and "None" or "",
                            control = share_button }

  password_button = ui.button{ text = "Change…", on_click = function() change_password(s) end }

  -- Who is connected, as smbd says it at once; Disconnect ends one.
  local who = {}

  disconnects = {}

  for _, v in ipairs((running(s) and fs.sharing_connections()) or {}) do
    local mins = v.for_ms // 60000

    who[#who + 1] = {
      label = v.address,
      note = ("As %s%s · for %s"):format(v.account ~= "" and v.account or "nobody yet",
                                         v.share ~= "" and (" · in " .. v.share) or "",
                                         mins > 0 and (mins .. " min") or ((v.for_ms // 1000) .. " s")),
      control = ui.button{ text = "Disconnect", on_click = function()
        local ok, why = fs.sharing_disconnect(v.id)

        said = ok and "" or ("could not disconnect: " .. tostring(why))
        sharing_state(true)
        rebuild()
      end } }
    disconnects[#disconnects + 1] = { who = v, button = who[#who].control }
  end

  if #who == 0 then
    who[1] = { label = "No visitors" }
  end

  return {
    { name = "", rows = {
        -- As drawn: the state, then where it is reached and its name -
        -- what Finder and Windows are told - in the one line there is.
        { label = "File sharing", control = sharing_switch,
          note = state .. (a and (" · " .. s.reach(a) .. " · seen as " .. machinename.get()) or "") } } },
    { name = "Shared folders", rows = folders },
    { name = "Connected now", rows = who },
    { name = "Access", rows = {
        { label = "Account",
          control = account_field_of(c) },
        { label = "Password", control = password_button,
          note = kept and "Set" or "Not set" },
        { label = "Guests", value = "Off" } } },
    { name = "Set up", rows = {
        protocol_row(s),
        { label = "Name on the network",
          control = ui.field{ w = 160, text = machinename.get(),
                              on_change = function(_, text) machinename.set(text) end } },
        { label = "Start with the machine", control = start_switch(s) } } },
  }
end

--
-- **Chat** (`docs/irc.md` S3, `docs/chatserver.html`): `ircd`, who may join
-- it, the rooms that always exist and the invitation. A password is hashed
-- on the window's worker, and only the hash is kept.
--
local HASH = [[local crypto = use("/Kosmos/Kits/crypto")
local salt = crypto.random(16)
local hash, why = crypto.stretch((...).password, salt)
if not hash then return nil, why end
return { hash = hash, salt = (salt:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) }]]

local invitation = use("/Kosmos/Libraries/invitation.lua")

local function hashed(password, done)
  win:ask(HASH, { password = password }, function(kept, why)
    said = kept and "" or ("not kept: " .. tostring(why))
    if kept then done(kept) end
    keep()
    rebuild()
  end, "a password")
end

-- A sheet of rows with Cancel and `verb`, whose `done` says why not or nil.
local function rows_sheet(title, sub, verb, remove, build, done)
  local s = ui.sheet{ title = title, sub = sub, w = 420, h = 260,
                      on_close = function() sheet = nil end }

  sheet = s

  local f = build(s)
  local buttons = { { verb, function()
    local why = done(f)

    if why then return s:trouble(why) end

    s:close()
    keep()
    rebuild()
  end, true }, { "Cancel", function() s:close() end } }

  if remove then
    buttons[#buttons + 1] = { "Remove", function()
      remove()
      s:close()
      keep()
      rebuild()
    end }
  end

  s:foot(buttons)
  win:add(s)
  win:focus_on(f.first)
end

local function trimmed(text) return tostring(text or ""):match("^%s*(.-)%s*$") end

local function join_password_sheet(c)
  rows_sheet("Password for Chat", "Everybody who joins types this one.", "Set", nil, function(s)
    local f = {}
    f.first = s:row("Password", ui.field{ w = 200, name = "Password", secret = true })
    return f
  end, function(f)
    if #f.first.text < 8 then return "use at least 8 characters" end

    hashed(f.first.text, function(kept) c.password = kept end)
  end)
end

local function person_sheet(c, at)
  local who = c.people[at] or {}

  rows_sheet(at and who.name or "Add Person", "They sign in with this name and password.",
             at and "Save" or "Add", at and function() table.remove(c.people, at) end, function(s)
    local f = {}
    f.first = s:row("Name", ui.field{ w = 200, name = "Name", text = who.name or "" })
    f.password = s:row("Password", ui.field{ w = 200, name = "Password", secret = true,
                                             hint = at and "Kept" or "" })
    f.operator = s:row("Runs the server", ui.switch{ name = "Runs the server", on = who.operator == true },
                       "May put people out of any room")
    return f
  end, function(f)
    local name, password = trimmed(f.first.text), f.password.text

    if #name > 30 or not name:match("^[%a%[%]\\`_^{|}][%w%[%]\\`_^{|}%-]*$") then
      return "a name is letters and numbers, starting with a letter"
    end

    for i, other in ipairs(c.people) do
      if i ~= at and other.name:lower() == name:lower() then
        return ("%s is already in the list"):format(name)
      end
    end

    if password == "" and not at then return "give them a password" end
    if password ~= "" and #password < 8 then return "use at least 8 characters" end

    local function put(kept)
      who.name, who.operator = name, f.operator.on or nil
      if kept then who.salt, who.hash = kept.salt, kept.hash end
      if not at then c.people[#c.people + 1] = who end
    end

    if password ~= "" then hashed(password, put) else put() end
  end)
end

local function room_sheet(c, at)
  local room = c.channels[at] or {}

  rows_sheet(at and room.name or "Add Room", "It is here whenever the server runs.",
             at and "Save" or "Add", at and function() table.remove(c.channels, at) end, function(s)
    local f = {}
    f.first = s:row("Name", ui.field{ w = 200, name = "Room", hint = "#office", text = room.name or "" })
    f.topic = s:row("Topic", ui.field{ w = 200, name = "Topic", text = room.topic or "" })
    f.run_by = s:row("Run by", ui.field{ w = 200, name = "Run by",
                                         text = table.concat(room.operators or {}, ", ") },
                     "Names from the People list")
    return f
  end, function(f)
    local name = "#" .. trimmed(f.first.text):gsub("^#", "")

    if #name < 2 or #name > 50 or name:find("[%s,%c]") then return "a room's name is one word" end

    for i, other in ipairs(c.channels) do
      if i ~= at and other.name:lower() == name:lower() then
        return ("%s is already in the list"):format(name)
      end
    end

    room.name, room.topic, room.operators = name, trimmed(f.topic.text), {}
    for who in f.run_by.text:gmatch("[^%s,]+") do room.operators[#room.operators + 1] = who end
    if not at then c.channels[#c.channels + 1] = room end
  end)
end

local function edit(what, open)
  return ui.button{ text = "Edit…", name = "Edit " .. what, on_click = open }
end

local JOINS = { "network", "password", "people" }

local function page_chat(s)
  local c = config(s)
  local state, status = state_of(s)
  local a = address()
  local name = c.network or machinename.get()
  local printed = running(s) and status.fingerprint
  local on = 2

  for i, id in ipairs(JOINS) do if c.join == id then on = i end end

  local function copy(text, words)
    said = wmproto.copy(text) and words or "not copied"
    rebuild()
  end

  local join = { { label = "Join with", control = ui.segments{ name = "Join with",
    items = { "Anyone", "Password", "People listed" }, on = on,
    on_change = function(_, i)
      c.join = JOINS[i]
      keep()
      rebuild()
    end } } }

  if c.join == "password" then
    join[2] = { label = "Password", note = c.password and "Set. Tell it to people yourself" or "Not set",
                control = ui.button{ text = "Change…", name = "Password",
                                     on_click = function() join_password_sheet(c) end } }
  elseif c.join == "people" then
    for i, who in ipairs(c.people) do
      join[#join + 1] = { label = who.name, note = who.operator and "Runs the server" or nil,
                          control = edit(who.name, function() person_sheet(c, i) end) }
    end

    join[#join + 1] = { label = "", note = "Each signs in with their own name and password",
                        control = ui.button{ text = "Add Person…",
                                             on_click = function() person_sheet(c) end } }
  end

  local here, now = {}, (fs.read("/Devices/clock") or {}).epoch

  for _, who in ipairs(running(s) and status.people or {}) do
    here[#here + 1] = {
      label = who.nick,
      note = ((who.from == "127.0.0.1" or who.from == a) and "This computer" or who.from)
             .. ((who.since and now) and " · since " .. clock.relative(who.since, now) or ""),
      control = ui.button{ text = "Disconnect", name = "Disconnect " .. who.nick, on_click = function()
        fs.send("/Running/ircd", { type = "disconnect", from = who.from, nick = who.nick })
      end } }
  end

  if #here == 0 then here[1] = { label = "Nobody" } end

  local rooms, listed = {}, {}

  for i, room in ipairs(c.channels) do
    local n = printed and (status.inside or {})[room.name]
    local count = n and (n == 0 and "nobody now" or n == 1 and "1 person" or n .. " people")
    local topic = room.topic ~= "" and room.topic or nil

    listed[i] = room.name
    rooms[i] = { label = room.name, note = topic and count and topic .. " · " .. count or topic or count,
                 control = edit(room.name, function() room_sheet(c, i) end) }
  end

  rooms[#rooms + 1] = { label = "Anyone may make a room", note = "Rooms listed here always exist",
                        control = ui.button{ text = "Add Room…", on_click = function() room_sheet(c) end } }

  return {
    { name = "", rows = {
        { label = "Running", note = state .. (a and " · " .. s.reach(a, c) or ""), control = run_switch(s) },
        { label = "Invite someone", note = printed and "One line they paste into Chat"
                                           or "Turn the server on first",
          control = ui.button{ text = "Copy Invitation", go = true,
                               disabled = not (printed and a) or nil,
                               on_click = function()
                                 local line = invitation.make{ host = a, port = c.port, name = name,
                                                               certificate = printed, rooms = listed,
                                                               people = c.join == "people" }

                                 copy(line, "invitation copied")
                                 print("servers: invitation " .. line)
                               end } } } },
    { name = "Who may join", rows = join },
    { name = "Here now", rows = here },
    { name = "Rooms", rows = rooms },
    { name = "Set up", rows = {
        protocol_row(s),
        { label = "Name", note = "What people see in Chat",
          control = ui.field{ w = 160, name = "Name", text = name, on_change = function(_, text)
            text = trimmed(text):sub(1, 40):gsub("[/%c]", "")
            c.network = text ~= "" and text or nil
            keep()
          end } },
        { label = "Port", control = field(s, "port", 80, true) },
        { label = "Start with the machine", control = start_switch(s) },
        { label = "Certificate",
          note = printed and (printed:gsub("....", "%0 ")) or "Shown while it runs",
          control = printed and ui.button{ text = "Copy", name = "Copy Certificate", on_click = function()
            copy(printed, "certificate copied")
          end } or nil } } },
  }
end

local PAGES = { all = page_all, web = page_web, telnet = page_telnet, ssh = page_ssh,
                vnc = page_vnc,
                sharing = page_sharing, chat = page_chat }

local shown_cards, shown_log = nil, nil

-- The log of the page's server, when it keeps one; true when it changed.
local function refresh_log(s)
  if not (s and s.log) then return false end

  local lines = fs.read(s.log)

  lines = (type(lines) == "table" and #lines > 0) and lines or { "Nothing logged" }

  local key = #lines .. "|" .. tostring(lines[#lines])

  if key == shown_log then return false end

  shown_log = key
  log.items = lines
  log.top = math.max(1, #lines - 8)
  log.selected = 0
  return true
end

rebuild = function()
  switches = {}
  side_states()

  local s = BY_ID[showing]

  header.title = s and s.name or "All servers"
  header.sub = said
  log.hidden = not (s and s.log)    -- before the page, which `place` measures with it

  local groups = PAGES[showing](s)

  for _, group in ipairs(groups) do
    if s and group.name == "Set up" then
      group.rows[#group.rows + 1] = { label = "Who may connect", note = reach[s.id] or "Asking the firewall",
                                      control = firewall_button(s.id) }
    end
  end

  cards:set(groups)

  -- File sharing's page, for the display harness: what it says and where
  -- its switch and its two buttons are, in the window.
  if showing == "sharing" and sharing_switch then
    local at = function(v)
      return ("%d,%d"):format(cards.x + v.x + v.w // 2, cards.y + v.y + v.h // 2)
    end

    print(("servers: file sharing - %s; its switch at %s, %s; share at %s; password at %s; "
           .. "name at %s"):format(
          state_of(s), at(sharing_switch), sharing_switch.disabled and "disabled" or "enabled",
          at(share_button), at(password_button), at(account_field)))

    for _, d in ipairs(disconnects) do
      print(("servers: connected %s as %s in %s; disconnect at %s"):format(
            d.who.address, d.who.account, d.who.share ~= "" and d.who.share or "nothing",
            at(d.button)))
    end
  end

  -- SSH's page, for the display harness: its key, how many are let in,
  -- and where each of its buttons is.
  if showing == "ssh" then
    local r = read_ssh()

    print(("servers: ssh - host %s, %d key%s let in"):format(tostring(r.host),
          #(r.keys or {}), #(r.keys or {}) == 1 and "" or "s"))

    for _, k in ipairs(r.keys or {}) do
      print(("servers: ssh key %s added %d used %d"):format(tostring(k.name),
            tonumber(k.added) or 0, tonumber(k.used) or 0))
    end

    for name, v in pairs(ssh_buttons) do
      print(("servers: ssh button %s at %d,%d"):format(name, cards.x + v.x + v.w // 2,
            cards.y + v.y + v.h // 2))
    end
  end

  shown_log = nil
  refresh_log(s)
  shown_cards = nil
end

--------------------------------------------------------------------------
-- Twice a second: whether each runs, and what it wrote down. **The cards
-- are made again only when a server's state changed**, so a field being
-- typed in keeps its place when nothing but the log moved.
--------------------------------------------------------------------------

local last = 0

local function states()
  local out = {}

  for _, sv in ipairs(SERVERS) do
    out[#out + 1] = sv.id .. "=" .. state_of(sv)
  end

  return table.concat(out, "|")
end

function win:on_frame()
  local now = sys.ticks()
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  self.poll_wait_ticks = 125

  if now - last < hz // 2 then return false end

  last = now

  sharing_state(true)
  ask_reach()

  -- **And who is connected, on File sharing's page**: a visitor is listed
  -- the moment it signs in, before it has opened a share, and the count in
  -- the state above does not change when it then opens one - so without
  -- this its row said "nothing" until something else moved (testing.md
  -- 18.1001). Its minutes are left out, or the page would be made again
  -- every second.
  local visitors = ""

  if showing == "sharing" and running(BY_ID.sharing) then
    local seen = {}

    for _, v in ipairs(fs.sharing_connections() or {}) do
      seen[#seen + 1] = ("%s/%s/%s/%s"):format(v.id, v.address, v.account, v.share)
    end

    visitors = "|" .. table.concat(seen, ",")
  end

  -- **And when each key was last used, on SSH's page**: the keyring
  -- stamps a key as its session signs in, and the page made as the
  -- session count changed can have read the keys a moment before - so a
  -- key used once said "never" until something else moved (`testing.md`
  -- 18.1105). Asked on this clock, while that page is showing.
  if showing == "ssh" and running(BY_ID.ssh) then
    local seen = {}

    for _, k in ipairs(read_ssh(true).keys or {}) do
      seen[#seen + 1] = ("%s/%s"):format(tostring(k.name), tostring(k.used))
    end

    visitors = visitors .. "|" .. table.concat(seen, ",")
  end

  if showing == "chat" and running(BY_ID.chat) then
    local _, status = state_of(BY_ID.chat)

    for _, who in ipairs(status.people or {}) do
      visitors = visitors .. "|" .. tostring(who.nick) .. tostring(who.since)
    end

    for _, room in ipairs(config(BY_ID.chat).channels) do
      visitors = visitors .. "|" .. tostring((status.inside or {})[room.name])
    end

    visitors = visitors .. "|" .. tostring(status.fingerprint)
  end

  local state = states() .. said .. visitors .. "|" .. tostring(reach[showing])
  local changed = false

  if state ~= shown_cards then
    rebuild()
    shown_cards = state
    print("servers: " .. states())
    changed = true
  end

  return refresh_log(BY_ID[showing]) or changed
end

rebuild()

--
-- **The three dots**: the server shown - started or stopped, and whether
-- it starts with the machine, dimmed on All servers - and every page, the
-- one shown ticked, as the sidebar.
--
function dots_items()
  local sv = BY_ID[showing]
  local on = sv and running(sv) ~= nil
  local items = {
    { heading = true, text = "Server" },
    { text = sv and ((on and "Stop " or "Start ") .. sv.name) or "Start or Stop",
      disabled = (not sv) or nil, on_choose = function()
        if on then stop(sv) else start(sv) end
        rebuild()
      end },
    { text = "Start with the Machine", mark = sv and config(sv).at_start == true or false,
      disabled = (not sv) or nil, on_choose = function()
        local c = config(sv)

        c.at_start = not c.at_start
        keep()
        rebuild()
      end },
    { heading = true, text = "Show" },
  }

  for _, it in ipairs(items_shown) do
    if it.id then
      items[#items + 1] = { text = it.name, line = it.icon, mark = (showing == it.id),
                            on_choose = function()
                              showing, cards.scroll = it.id, 0
                              side.selected = it.id
                              rebuild()
                            end }
    end
  end

  items[#items + 1] = ui.shortcuts_foot()
  return items
end

win:run()
