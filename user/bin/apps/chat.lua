-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon chat
-- kosmos: name Chat
-- kosmos: section Internet
-- kosmos: opens chat
--
-- Chat: IRC, in a window (`docs/irc.md`, C3 and C4; the drawing is
-- `docs/irc.html`).
--
--   chat                    every network `chatd` keeps, and what was said
--   chat <file>.chat        the same, on that conversation - what a press
--                           on one of its banners opens
--
-- **As the drawing has it**: the networks down the side, each with its
-- channels and private conversations under it and their unread counts; the
-- topic across the top; the conversation - each line's time, the name in a
-- colour of its own, the line, joins and parts folded into one dim line, a
-- mention marked, links underlined; the channel's people at the right by
-- rank; and the input line, with the nickname in use beside it.
--
-- **The window holds no connection.** `chatd` does, and keeps them when
-- the window closes (`docs/irc.md`, decision 5). The window starts it if it
-- is not running, hands it a code to pulse when something happens
-- (`win:watch_code`, `docs/pulses.md`), and on the pulse asks what
-- happened since the last it heard.
--
-- **The window never waits on `chatd`** (`docs/nowait.md` N3): every
-- question to it - and every file read, and a link handed to JetSki - is a
-- `win:ask`, run on the window's worker, its answer taken in the window's
-- loop. A `chatd` that is busy, or starting, or gone, costs the window
-- nothing: it goes on drawing what it has.
--
-- **What it already knows it draws at once**: the networks and
-- conversations `/Home/Chat` holds, and the last lines of the first one,
-- read from its history file before `chatd` says a word; and a line typed -
-- dim, the moment Return is pressed, and solid when the server sends it
-- back.
--
-- **C4** (`docs/irc.md`): several networks, a sheet to add one (Libera.Chat
-- and OFTC by name, or any server); banners for a mention or a private
-- message, which `chatd` posts and this window steers by saying which
-- conversation it shows (`looking`); links opened in JetSki through
-- `weblink.lua`; lines chosen and copied, and a paste of several lines
-- asked about first, since each would be a message.

local ui = use("/Kosmos/Libraries/ui.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local files = use("/Kosmos/Libraries/files.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local theme = ui.theme
local has_irc, irc = pcall(use, "/Kosmos/Kits/irc")

local W, H = 980, 600
local SIDE, PEOPLE = 220, 180
local TOPIC, INPUT = 40, 44
local HOME = "/Home/Chat"

-- A conversation keeps this many lines in memory; the file keeps all.
local KEEP = 2000
-- From the history file when a conversation is first shown.
local FROM_FILE = 200
-- `chatd` is told which conversation is shown at most this often.
local LOOK_EVERY_S = 20

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

--------------------------------------------------------------------------
-- A banner's press opens `<file>.chat` with Chat. One Chat is enough: if
-- one is open, it is told to show that conversation, and this one ends.
--------------------------------------------------------------------------

local opened = files.words(tostring(args or ""))[1]

if opened and fs.getattr("/Running/Chat") then
  local ok, told = pcall(fs.write, "/Running/Chat/show", opened)

  if ok and told then
    print("chat: the open Chat shows " .. opened)
    return
  end
end

--------------------------------------------------------------------------
-- What the worker runs (`win:ask`): source text, each with one argument.
--------------------------------------------------------------------------

-- A history file's lines, and a conversation's name as its file's, as
-- `chatd` writes them.
local HISTORY_KIT = [[
local function unescape(s)
  return (s:gsub("\\(.)", { ["\\"] = "\\", t = "\t", n = "\n", r = "\r" }))
end

local function file_name(name)
  local s = name:gsub("%%", "%%25"):gsub("/", "%%2F")

  if s:sub(1, 1) == "." then s = "%2E" .. s:sub(2) end

  return s
end

local function name_of_file(stem)
  return (stem:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function last_lines(path, keep)
  local text = fs.read(path)

  if type(text) ~= "string" then return {} end

  local all = {}

  for line in text:gmatch("[^\n]+") do
    local t, kind, who, words = line:match("^(%d+)\t([^\t]*)\t([^\t]*)\t(.*)$")

    if t then
      all[#all + 1] = { time = tonumber(t), kind = kind,
                        who = who ~= "" and unescape(who) or nil, text = unescape(words) }
    end
  end

  local out = {}

  for i = math.max(1, #all - keep + 1), #all do out[#out + 1] = all[i] end

  return out
end
]]

-- `/Home/Chat` as it is: each network's folder and its conversations'
-- files, and the last lines of the one to open on - `prefer`, or the first
-- channel there is.
local LISTING = HISTORY_KIT .. [[
local a = ...
local nets = {}

local function name(x) return type(x) == "table" and x.name or tostring(x) end

for _, entry in ipairs(fs.list(a.home) or {}) do
  local net = name(entry)
  local attrs = fs.getattr(a.home .. "/" .. net)

  if attrs and attrs.kind == "directory" then
    local convs = {}

    for _, f in ipairs(fs.list(a.home .. "/" .. net) or {}) do
      local stem = name(f):match("^(.*)%.chat$")

      if stem then convs[#convs + 1] = name_of_file(stem) end
    end

    table.sort(convs)
    nets[#nets + 1] = { name = net, convs = convs }
  end
end

table.sort(nets, function(x, y) return x.name:lower() < y.name:lower() end)

local pick = a.prefer

if not pick then
  for _, n in ipairs(nets) do
    for _, c in ipairs(n.convs) do
      if not pick and c:match("^[#&]") then pick = { net = n.name, name = c } end
    end
  end
end

local lines = pick and last_lines(a.home .. "/" .. pick.net .. "/" .. file_name(pick.name) .. ".chat",
                                  a.keep) or nil

return { nets = nets, pick = pick, lines = lines }
]]

local LOAD = HISTORY_KIT .. [[
local a = ...
return last_lines(a.home .. "/" .. a.net .. "/" .. file_name(a.name) .. ".chat", a.keep)
]]

-- One question to `chatd`.
local CHATD = [[
local a = ...
local ok, r = pcall(fs.send, "/Running/chatd", a.req, a.pass)

if ok and type(r) == "table" then return r end

return nil, ok and "chatd said nothing" or tostring(r)
]]

-- What a pulse asks: `chatd`'s status and every event after `after`, in
-- one job - and `chatd` started when it is not there, and a watch asked
-- for when the window has none.
local HEAR = [[
local a = ...

local function call(req, pass)
  local ok, r = pcall(fs.send, "/Running/chatd", req, pass)

  if ok and type(r) == "table" then return r end

  return nil, ok and "chatd said nothing" or tostring(r)
end

local status, why = call{ type = "status" }

if not (status and status.ok) then
  if a.launch then
    pcall(fs.send, "/Running/wm", { type = "launch", program = "chatd", wait = false })
  end

  return { gone = true, why = why, launched = a.launch or nil }
end

local out = { status = status, events = {} }
local after = a.after

-- chatd started again: its numbers start again.
if (status.newest or 0) < after then after, out.restarted = 0, true end

for _ = 1, 16 do
  local r = call{ type = "since", after = after }

  if not (r and r.ok) then break end

  for _, e in ipairs(r.events or {}) do
    out.events[#out.events + 1] = e
    after = e.seq
  end

  out.more = r.more
  if not r.more then break end
end

out.after = after

if a.watch then
  local w = call({ type = "watch", code = a.watch }, a.door)

  out.watched = (w and w.ok) or nil
end

return out
]]

-- A channel's people, every page of them.
local PEOPLE_ASK = [[
local a = ...
local list, from = {}, 1

while from do
  local ok, r = pcall(fs.send, "/Running/chatd", { type = "people", network = a.net,
                                                   channel = a.name, from = from })

  if not (ok and type(r) == "table" and r.ok) then break end

  for _, p in ipairs(r.people or {}) do list[#list + 1] = p end

  from = r.next
end

return list
]]

--------------------------------------------------------------------------
-- What the window knows: networks and conversations by name, whether
-- `chatd` said them or `/Home/Chat` holds them.
--------------------------------------------------------------------------

local net_order = {}         -- network names, in order
local net_info = {}          -- name -> what `status` said of it
local net_convs = {}         -- name -> { conversation, ... } in order
local convs = {}             -- key -> conversation
local by_id = {}             -- chatd's number -> conversation
local by_n = {}              -- the sidebar's number -> conversation
local next_n = 0
local orphans = {}           -- chatd's number -> events before its name was known
local after = 0              -- the newest event heard
local chosen = nil           -- the conversation shown
local due = true             -- a pulse came: ask what happened
local hearing, hear_again = false, false
local watching, launched, answering = false, false, false
local said_note = ""         -- a word at the foot of the conversation
local looked_at, looked_key = 0, nil

-- Names as the servers fold them, near enough for one window: RFC 1459's
-- capitals of `{}|^` too.
local FOLD = { ["["] = "{", ["]"] = "}", ["\\"] = "|", ["~"] = "^" }

local function fold(name) return (tostring(name):lower():gsub("[%[%]\\~]", FOLD)) end

local function key_of(net, name) return net .. "\0" .. fold(name) end

local function kind_of(net, name)
  if name == net then return "server" end
  return name:match("^[#&]") and "channel" or "private"
end

local function know_net(net)
  if not net_convs[net] then
    net_convs[net] = {}
    net_order[#net_order + 1] = net
  end
end

local function know_conv(net, name, kind)
  local key = key_of(net, name)
  local c = convs[key]

  if not c then
    know_net(net)
    next_n = next_n + 1
    c = { key = key, n = next_n, net = net, name = name, kind = kind or kind_of(net, name),
          unread = 0, mentions = 0, lines = {} }
    convs[key] = c
    by_n[next_n] = c
    table.insert(net_convs[net], c)
  end

  return c
end

local function strip(text)
  if has_irc and text then
    local ok, plain = pcall(irc.strip, text)

    if ok then return plain end
  end

  return text
end

local function add_line(c, l)
  local list = c.lines

  list[#list + 1] = l

  if #list > KEEP then table.remove(list, 1) end
end

-- Lines from the file go before what this window heard since it opened; a
-- line in both is kept once.
local function merge_file(c, from_file)
  local have, out = {}, {}

  for _, l in ipairs(c.lines) do
    have[("%d|%s|%s|%s"):format(l.time or 0, l.kind, l.who or "", l.text or "")] = true
  end

  for _, l in ipairs(from_file or {}) do
    if not have[("%d|%s|%s|%s"):format(l.time or 0, l.kind, l.who or "", l.text or "")] then
      out[#out + 1] = l
    end
  end

  for _, l in ipairs(c.lines) do out[#out + 1] = l end

  c.lines = out
end

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

local show                    -- below: a conversation chosen by its name or its file

local win, err = ui.window{ title = "Chat", w = W, h = H, x = 100, y = 70,
  properties = {
    -- `Peer/#kosmos`, or a history file's path: that conversation shown.
    -- What a second Chat, opened by a banner, hands this one.
    show = { get = function() return chosen and (chosen.net .. "/" .. chosen.name) or "" end,
             set = function(v) show(v) end },
  } }

if not win then
  print("chat: " .. tostring(err))
  return
end

local function ask(req, done, pass)
  return win:ask(CHATD, { req = req, pass = pass }, function(r, why)
    if done then done(r, why) end
  end, "chatd " .. tostring(req.type))
end

--------------------------------------------------------------------------
-- The views.
--------------------------------------------------------------------------

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H, follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
end

local side                    -- made below, its items from what is known

local topic = ui.view{ x = SIDE, y = 0, w = W - SIDE, h = TOPIC,
                       follow = { "left", "right", "top" } }
local log = ui.view{ x = SIDE, y = TOPIC, w = W - SIDE - PEOPLE, h = H - TOPIC - INPUT,
                     follow = { "left", "right", "top", "bottom" } }
local crowd = ui.view{ x = W - PEOPLE, y = TOPIC, w = PEOPLE, h = H - TOPIC - INPUT,
                       follow = { "right", "top", "bottom" } }
local bar = ui.view{ x = SIDE, y = H - INPUT, w = W - SIDE, h = INPUT,
                     follow = { "left", "right", "bottom" } }
local input = ui.field{ x = SIDE + 110, y = H - INPUT + (INPUT - 28) // 2, w = W - SIDE - 126,
                        text = "", hint = "Message", name = "Message",
                        follow = { "left", "right", "bottom" } }

-- The input line takes Tab, for a name: Control with Tab still moves on.
input.takes_tab = true

log.focusable = true
log.scroll = 0               -- rows up from the newest
log.rows = {}                -- where each drawn row is, for a press
log.links = {}               -- where each drawn link is
log.pick = nil               -- { a = line, b = line }: the lines chosen

-- What a script reads by the conversation's name (`automate.lua`): its
-- last lines, a dim one marked `~`, a mention `!`.
log.control, log.name = "conversation", "Conversation"

-- A name's colour: the same name always the same, from a few that read on
-- the window's ground.
local NAME_INKS = { 0x2a55c9, 0x2f8a55, 0xa4570e, 0x8e3fb0, 0xb23b2e, 0x1f7f8c, 0x6b6b12, 0x9b3b6b }

local function ink_of(name)
  local h = 0

  for i = 1, #(name or "") do h = (h * 31 + name:byte(i)) % 65536 end

  return NAME_INKS[h % #NAME_INKS + 1]
end

-- `offset` read once a paint: `clock.offset` reads Preferences' file.
local function hhmm(t, offset)
  if not t or t == 0 then return "" end

  local at = clock.at(t, offset)

  return ("%02d:%02d"):format(at.hour, at.min)
end

local QUIET = { join = true, part = true, quit = true, nick = true }

-- What a line says, for the row: who, and the words.
local function words_of(l)
  local text = strip(tostring(l.text or ""))

  if l.kind == "action" then return nil, "* " .. tostring(l.who) .. " " .. text end
  if l.kind == "topic" then return nil, tostring(l.who) .. " set the topic: " .. text end
  if l.kind == "kick" then return nil, tostring(l.who) .. " was removed " .. text end
  if l.kind == "mode" then return nil, tostring(l.who) .. " sets " .. text end
  if l.kind == "info" or l.kind == "error" or l.kind == "notice" and not l.who then
    return nil, text
  end
  if l.kind == "notice" then return "-" .. tostring(l.who) .. "-", text end

  return l.who, text
end

-- Joins, parts, quits and nickname changes in a row, as one quiet line.
-- A folded line remembers the first it stands for (`src`), so a choice of
-- lines can hold on to it across paints.
local function folded(list)
  local out, run = {}, nil

  local function close_run()
    if not run then return end

    local parts = {}

    if run.join > 0 then parts[#parts + 1] = ("%d joined"):format(run.join) end
    if run.left > 0 then parts[#parts + 1] = ("%d left"):format(run.left) end
    if run.nick > 0 then parts[#parts + 1] = ("%d changed name"):format(run.nick) end

    local l = run.first
    local text

    if run.count == 1 then
      local what = l.kind == "join" and "joined" or l.kind == "nick" and ("is now " .. tostring(l.text))
                   or "left"

      text = tostring(l.who) .. " " .. what
    else
      text = table.concat(parts, ", ")
    end

    out[#out + 1] = { time = l.time, kind = "quiet", text = text, src = l }
    run = nil
  end

  for _, l in ipairs(list) do
    if QUIET[l.kind] then
      run = run or { join = 0, left = 0, nick = 0, count = 0, first = l }
      run.count = run.count + 1

      if l.kind == "join" then run.join = run.join + 1
      elseif l.kind == "nick" then run.nick = run.nick + 1
      else run.left = run.left + 1 end
    else
      close_run()
      out[#out + 1] = l
    end
  end

  close_run()
  return out
end

-- The links a line holds, whole, as they are pressed.
local URL = "https?://[%w%-%._~:/%?#%[%]@!%$&'%(%)%*%+,;=%%]+"

local function trimmed_url(u)
  return (u:gsub("[%.,;:!%?%)'\"]+$", ""))
end

local function links_in(text)
  local out = {}

  for u in tostring(text or ""):gmatch(URL) do out[#out + 1] = trimmed_url(u) end

  return out
end

local ROLE = "text"
local TIME_W, NAME_W = 52, 110

-- The rows a line takes at this width: each a string, wrapped.
local function rows_of(l, room)
  local who, text = words_of(l)

  if l.wrapped and l.wrapped_at == room then return l.wrapped, who end

  local w = ui.wrapped(text, room, ROLE)

  if #w == 0 then w = { "" } end

  l.wrapped, l.wrapped_at = w, room
  return w, who
end

local function same(x, l) return x == l or x == l.src end

-- The folded list's positions of the lines chosen, low to high, or nil.
local function picked_range(list)
  local p = log.pick

  if not p then return nil end

  local ia, ib

  for i, l in ipairs(list) do
    if same(p.a, l) then ia = i end
    if same(p.b, l) then ib = i end
  end

  if not ia or not ib then return nil end

  return math.min(ia, ib), math.max(ia, ib)
end

function log:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  self.rows, self.links = {}, {}

  local c = chosen

  if not c then
    g:text(24, 24, #net_order == 0 and "No networks yet: add one with Add… in the sidebar"
           or "Choose a conversation", theme.text_dim, nil, "ui")
    return
  end

  local list = folded(c.lines)
  local lh = gfx.height(ROLE) + 2
  local room = self.w - TIME_W - NAME_W - 24
  local y = self.h - 8
  local skip = self.scroll
  local offset = clock.offset()
  local lo, hi = picked_range(list)
  local link_ink = theme.accent or 0xff1f6feb

  for i = #list, 1, -1 do
    local l = list[i]
    local rows, who = rows_of(l, room)
    local quiet = l.kind == "quiet" or l.kind == "info"
    local ink = (l.pending or quiet) and theme.text_dim
                or (l.kind == "error" and theme.bad) or theme.text
    local urls = (not quiet) and links_in(l.text) or {}

    for r = #rows, 1, -1 do
      if skip > 0 then
        skip = skip - 1
      else
        y = y - lh

        if y < -lh then return end

        self.rows[#self.rows + 1] = { y = y, h = lh, line = l }

        if lo and i >= lo and i <= hi then
          g:fill(0, y - 1, self.w, lh, theme.mix(theme.window, theme.ring or theme.accent, 60))
        elseif l.mention then
          g:fill(0, y - 1, self.w, lh, theme.mix(theme.window, theme.accent, 36))
        end

        if r == 1 then
          g:text(10, y, hhmm(l.time, offset), theme.text_dim, nil, "ui")

          if who then
            g:text(TIME_W, y, ui.fitted(who, NAME_W - 8, ROLE),
                   l.pending and theme.text_dim or ink_of(who), nil, ROLE)
          end
        end

        local x0 = TIME_W + NAME_W

        g:text(x0, y, rows[r], ink, nil, ROLE)

        -- Each link on the row in the accent, underlined, and where it is
        -- kept for a press. A link wrapped onto two rows is the whole of
        -- it on both: the row's piece is looked up among the line's.
        if #urls > 0 then
          local at = 1

          while true do
            local s, e = rows[r]:find(URL, at)

            if not s then break end

            local piece = trimmed_url(rows[r]:sub(s, e))
            local whole = nil

            for _, u in ipairs(urls) do
              if u:sub(1, #piece) == piece then whole = u break end
            end

            local lx = x0 + gfx.measure(rows[r]:sub(1, s - 1), ROLE)
            local lw = gfx.measure(piece, ROLE)

            g:text(lx, y, piece, link_ink, nil, ROLE)
            g:fill(lx, y + lh - 3, lw, 1, link_ink)
            self.links[#self.links + 1] = { x = lx, y = y, w = lw, h = lh, url = whole or piece }
            at = e + 1
          end
        end
      end
    end
  end
end

-- The conversation's last lines, for a script (`automate.lua`): `~` dim,
-- not yet sent back by the server; `!` a mention.
function log:read()
  local c = chosen

  if not c then return "" end

  local out = {}
  local list = folded(c.lines)

  for i = math.max(1, #list - 11), #list do
    local l = list[i]
    local who, text = words_of(l)

    out[#out + 1] = ("%s%s%s%s"):format(l.pending and "~" or " ", l.mention and "!" or " ",
                                        who and (who .. ": ") or "", text)
  end

  return table.concat(out, "\n")
end

function log:wheel(n)
  -- A turn up (positive) goes back in time.
  self.scroll = math.max(0, self.scroll + n * ui.WHEEL_ROWS)
  win.dirty = true
  return true
end

local look_here               -- below

-- A press on a link opens it; on a line, chooses it - with Shift, every
-- line from the last one chosen.
function log:mouse(action, x, y, mods)
  if action ~= "press" then return true end

  look_here(false)

  for _, k in ipairs(self.links) do
    if x >= k.x and x < k.x + k.w and y >= k.y - 1 and y < k.y + k.h then
      win:ask_with("/Kosmos/Libraries/weblink.lua", "open", k.url, function(ok, why)
        if ok then
          print("chat: opened " .. k.url)
        else
          said_note = "Not opened: " .. tostring(why)
        end
      end)
      return true
    end
  end

  local hit = nil

  for _, r in ipairs(self.rows) do
    if y >= r.y - 1 and y < r.y - 1 + r.h then hit = r.line end
  end

  if not hit then
    self.pick = nil
  else
    local line = hit.src or hit

    if self.pick and mods and (mods & ui.SHIFT) ~= 0 then
      self.pick.b = line
    else
      self.pick = { a = line, b = line }
    end
  end

  win.dirty = true
  return true
end

-- A line as text, as it is copied: its time, who, and the words.
local function line_text(l, offset)
  local who, text = words_of(l)
  local t = hhmm(l.time, offset)

  return (t ~= "" and ("[" .. t .. "] ") or "") .. (who and ("<" .. who .. "> ") or "") .. text
end

-- Copy and Select All, the window's edits handed to the conversation.
function log:edit(kind)
  local c = chosen

  if not c then return false end

  local list = folded(c.lines)

  if kind == "selectall" then
    if #list == 0 then return false end

    self.pick = { a = list[1].src or list[1], b = list[#list].src or list[#list] }
    win.dirty = true
    return true
  end

  if kind == "copy" then
    local lo, hi = picked_range(list)

    if not lo then return false end

    local out, offset = {}, clock.offset()

    for i = lo, hi do out[#out + 1] = line_text(list[i], offset) end

    local taken, left = wmproto.copy(table.concat(out, "\n"))

    if not taken then return false end

    print(("chat: copied %d line(s)%s"):format(hi - lo + 1,
                                               (left or 0) > 0 and (", " .. left .. " bytes past what the clipboard holds") or ""))
    return true
  end

  return false
end

function topic:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, self.h - 1, self.w, 1, theme.line_soft)

  local c = chosen

  if not c then return end

  local name = c.kind == "server" and c.net or c.name
  local y = (self.h - gfx.height("title")) // 2

  g:text(16, y, name, theme.text, nil, "title")

  local x = 16 + gfx.measure(name, "title") + 14
  local about = strip(c.topic or "")

  if c.kind == "server" then
    local n = net_info[c.net]

    about = n and (n.state .. (n.why and (": " .. n.why) or "")
                   .. (n.plain and " - without TLS: what is said here can be read on the way" or ""))
            or "chatd has not said how this network is"
  end

  g:text(x, (self.h - gfx.height("ui")) // 2, ui.fitted(about, self.w - x - 16, "ui"),
         theme.text_dim, nil, "ui")
end

local function crowd_groups(list)
  local ops, rest = {}, {}

  for _, p in ipairs(list) do
    if p[2] == "@" or p[2] == "~" or p[2] == "&" then ops[#ops + 1] = p else rest[#rest + 1] = p end
  end

  return ops, rest
end

function crowd:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(0, 0, 1, self.h, theme.line_soft)

  local list = chosen and chosen.people

  if not list then return end

  local lh = gfx.height("ui") + 4
  local y = 10
  local ops, rest = crowd_groups(list)

  local function group(title, members)
    if #members == 0 then return end

    g:text(12, y, title, theme.text_dim, nil, "ui")
    y = y + lh

    for _, p in ipairs(members) do
      if y > self.h - lh then return end

      g:text(12, y, p[2] or "", theme.text_dim, nil, "ui")
      g:text(26, y, ui.fitted(p[1], self.w - 34, "ui"), p[3] and theme.text_dim or theme.text, nil, "ui")
      y = y + lh
    end

    y = y + 6
  end

  group("Operators", ops)
  group("People", rest)
  g:text(12, self.h - lh, ("%d %s"):format(#list, #list == 1 and "person" or "people"),
         theme.text_dim, nil, "ui")
end

function bar:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, self.w, 1, theme.line_soft)

  local n = chosen and net_info[chosen.net]
  local nick = n and n.nick or ""

  g:text(16, (self.h - gfx.height("ui")) // 2, ui.fitted(said_note ~= "" and said_note or nick, 90, "ui"),
         said_note ~= "" and theme.bad or theme.text_dim, nil, "ui")
end

--------------------------------------------------------------------------
-- The sidebar, from what is known.
--------------------------------------------------------------------------

local function sidebar_items()
  local items = { { heading = true, name = "NETWORKS", id = "#networks", action = "Add…" } }

  for _, net in ipairs(net_order) do
    local n = net_info[net]
    local server = know_conv(net, net, "server")
    local state = n and n.state or "not running"

    items[#items + 1] = { id = "c" .. server.n, name = net,
                          dot = state == "connected" and "live"
                                or ((state == "disconnected" or not n) and "none" or "warn"),
                          note = state ~= "connected" and (state:sub(1, 1):upper() .. state:sub(2)) or nil,
                          lock = (n and n.signed_in == nil and n.account and n.state == "connected")
                                 or nil }

    for _, c in ipairs(net_convs[net]) do
      if c.kind ~= "server" then
        items[#items + 1] = { id = "c" .. c.n, name = c.name, indent = true,
                              note = (c.unread or 0) > 0 and tostring(c.unread) or nil,
                              accent = (c.mentions or 0) > 0 or nil }
      end
    end

    items[#items + 1] = { gap = true }
  end

  return items
end

local function refresh_side()
  if not side then return end

  side.items = sidebar_items()
  if chosen then side.selected = "c" .. chosen.n end
  win.dirty = true
end

local function refresh_people(c)
  if not c or c.kind ~= "channel" or not net_info[c.net] then return end

  win:ask(PEOPLE_ASK, { net = c.net, name = c.name }, function(list)
    if type(list) == "table" then
      c.people = list
      win.dirty = true
    end
  end, "people")
end

-- `chatd` told which conversation is shown, when it is chosen and, at most
-- every twenty seconds, when the person types or clicks in it: what
-- holds back a banner for what is in front of somebody already.
look_here = function(force)
  local c = chosen

  if not c or not net_info[c.net] then return end

  local now = sys.ticks()

  if not force and looked_key == c.key and now - looked_at < LOOK_EVERY_S * counter_hz then return end

  looked_at, looked_key = now, c.key
  ask{ type = "looking", network = c.net, target = c.name }
end

local function mark_read(c)
  if (c.unread or 0) > 0 or (c.mentions or 0) > 0 then
    c.unread, c.mentions = 0, 0
    if net_info[c.net] then ask{ type = "read", network = c.net, target = c.name } end
    refresh_side()
  end
end

local function load_history(c)
  if c.loaded then return end

  c.loaded = true
  win:ask(LOAD, { home = HOME, net = c.net, name = c.name, keep = FROM_FILE }, function(list)
    if type(list) ~= "table" then return end

    merge_file(c, list)
    print(("chat: %s %s, %d line(s) from its file"):format(c.net, c.name, #list))
    win.dirty = true
  end, "history")
end

local function choose(c)
  if not c then return end

  chosen = c
  log.scroll, log.pick = 0, nil
  load_history(c)
  refresh_people(c)
  mark_read(c)
  refresh_side()
  look_here(true)
  print(("chat: showing %s %s"):format(c.net, c.name))
  win.dirty = true
end

-- A conversation by `Net/#name`, or by its history file's path.
show = function(v)
  v = tostring(v or "")

  local net, name
  local rest = v:match("^" .. HOME:gsub("%p", "%%%0") .. "/(.+)$")

  if rest then
    local stem

    net, stem = rest:match("^([^/]+)/(.+)%.chat$")
    name = stem and (stem:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
  else
    net, name = v:match("^([^/]+)/(.+)$")
  end

  if not net or not name or name == "" then error("not a conversation: " .. v) end

  choose(know_conv(net, name))

  -- Brought forward, as a banner's press means it.
  if win.handle then
    pcall(fs.send, "/Running/wm", { type = "raise", window = win.handle })
  end
end

--------------------------------------------------------------------------
-- What chatd says: its status, and what happened since.
--------------------------------------------------------------------------

local function take_status(s)
  local seen = {}

  for _, n in ipairs(s.networks or {}) do
    know_net(n.name)
    net_info[n.name] = n
    seen[n.name] = true

    for _, row in ipairs(n.convs or {}) do
      local c = know_conv(n.name, row.name, row.kind)

      c.id = row.id
      by_id[row.id] = c

      -- The one shown is read again by `mark_read`, after.
      c.unread, c.mentions = row.unread or 0, row.mentions or 0

      c.topic, c.joined = row.topic, row.joined

      for _, ev in ipairs(orphans[row.id] or {}) do add_line(c, ev) end
      orphans[row.id] = nil
    end
  end

  -- A network chatd no longer has is only its files now.
  for net in pairs(net_info) do
    if not seen[net] then net_info[net] = nil end
  end
end

-- A line typed shows at once, dim; the server's copy makes it solid.
local function settle_pending(c, ev)
  for _, l in ipairs(c.lines) do
    if l.pending and l.text == ev.text and l.kind == ev.kind then
      l.pending = nil
      l.time = ev.time
      return true
    end
  end
end

local function take_events(list)
  local refresh_crowd = false

  for _, ev in ipairs(list) do
    local c = by_id[ev.conv]
    local l = { time = ev.time, kind = ev.kind, who = ev.who, text = ev.text,
                mine = ev.mine, mention = ev.mention }

    if not c then
      -- Made after the status this job asked for: kept until the next
      -- one names it.
      orphans[ev.conv] = orphans[ev.conv] or {}
      table.insert(orphans[ev.conv], l)
      due = true
    elseif not (ev.mine and settle_pending(c, ev)) then
      add_line(c, l)
    end

    if c and c == chosen and (QUIET[ev.kind] or ev.kind == "kick" or ev.kind == "mode") then
      refresh_crowd = true
    end
  end

  if refresh_crowd then refresh_people(chosen) end
end

local function first_conversation()
  for _, net in ipairs(net_order) do
    for _, c in ipairs(net_convs[net]) do
      if c.kind == "channel" then return c end
    end
  end

  for _, net in ipairs(net_order) do
    if net_convs[net][1] then return net_convs[net][1] end
  end
end

local function heard(r, why)
  hearing = false

  if type(r) ~= "table" then
    print("chat: chatd not asked: " .. tostring(why))
  elseif r.gone then
    -- chatd gone: its watch went with it, and a new one is asked for when
    -- it is back.
    if watching then print("chat: chatd is not answering: " .. tostring(r.why)) end

    watching, answering = false, false
    net_info = {}

    if r.launched then
      launched = true
      print("chat: chatd started")
    end
  else
    take_status(r.status)
    after = r.after or after

    -- Answering now: a watch is asked for on the next look.
    if not answering then
      answering = true
      if not r.watched then due = true end
    end

    if r.watched then
      watching = true
      print("chat: chatd tells this window when something happens")
    end

    take_events(r.events or {})

    if r.more then due = true end
    if chosen then mark_read(chosen) end
    if not chosen then choose(first_conversation()) end
    if chosen and not chosen.people then refresh_people(chosen) end
  end

  refresh_side()

  if hear_again then
    hear_again = false
    due = true
  end
end

local function hear()
  if hearing then
    hear_again = true
    return
  end

  hearing = true

  local code, door

  -- A watch only of a chatd that answers: a code asked of the window
  -- manager each second while it is starting would be a call for nothing.
  if not watching and answering then
    code, door = win:watch_code(function() due = true end)

    if not code then code, door = nil, nil end
  end

  win:ask(HEAR, { after = after, launch = not launched, watch = code, door = door },
          function(r, why)
            if door then pcall(sys.release, door) end
            if code and not (type(r) == "table" and r.watched) then win:drop_code(code) end

            heard(r, why)
          end, "hear")
end

--------------------------------------------------------------------------
-- The input line: Return sends, Up and Down recall, Tab completes a name,
-- and a paste of several lines asks first.
--------------------------------------------------------------------------

local sent, recall = {}, nil
local sheet = nil

local function close_sheet()
  local s = sheet

  sheet = nil
  if s then s:close() end
  win:focus_on(input)
end

local function put_buttons(s, sw, sh, list_)
  local x = sw - 18

  for _, b in ipairs(list_) do
    local w = math.max(82, gfx.measure(b[1]) + 32)

    x = x - w

    local button = ui.button{ x = x, y = sh - 48, w = w, text = b[1], go = b[3] }

    button.on_click = b[2]
    s:put(button)
    x = x - 10
  end
end

local function send_line(text)
  local c = chosen

  if text == "" or not c then return end

  sent[#sent + 1] = text
  if #sent > 100 then table.remove(sent, 1) end
  recall = nil

  -- What is said, shown now, dim, until the server's copy arrives: a line
  -- of it a line of the paste.
  local is_command = text:sub(1, 1) == "/" and text:sub(1, 2) ~= "//"
  local me = text:match("^/me%s+(.+)$")
  local n = net_info[c.net]
  local now = (clock.now() or {}).epoch

  if c.kind ~= "server" and (not is_command or me) then
    local words = me or (text:sub(1, 2) == "//" and text:sub(2) or text)

    for line in words:gmatch("[^\r\n]+") do
      add_line(c, { time = now, kind = me and "action" or "message", who = n and n.nick,
                    text = line, mine = true, pending = true })
    end
  end

  look_here(false)
  ask({ type = "input", network = c.net, target = c.name, text = text }, function(r, why)
    if not (r and r.ok) then
      said_note = tostring(r and r.why or why)
      add_line(c, { time = (clock.now() or {}).epoch, kind = "error",
                    text = "Not sent: " .. said_note })
    else
      said_note = ""
    end

    win.dirty = true
  end)

  log.scroll = 0
  win.dirty = true
end

local function submit(self, text)
  self:set_text("")
  send_line(text)
end

input.on_enter = submit
input.on_submit = submit

-- Several lines pasted: each would be a message, so the window asks.
local function ask_paste(text)
  local lines = {}

  for line in text:gmatch("[^\r\n]+") do lines[#lines + 1] = line end

  local SW, SH = 440, 170

  sheet = ui.sheet{ title = ("Send %d lines?"):format(#lines), w = SW, h = SH }
  sheet:put(ui.label{ x = 18, y = 50, w = SW - 36, role = "ui", color = "text_dim",
                      text = "Each line is sent as a message of its own." })
  sheet:put(ui.label{ x = 18, y = 76, w = SW - 36, role = "ui",
                      text = ui.fitted(lines[1] or "", SW - 36, "ui") })
  put_buttons(sheet, SW, SH, {
    { ("Send %d Lines"):format(#lines), function()
        close_sheet()

        -- A first line that starts with `/` is words, not a command.
        if text:sub(1, 1) == "/" then text = "/" .. text end

        send_line(text)
      end, true },
    { "Cancel", function() close_sheet() end },
  })
  win:add(sheet)
  print(("chat: a paste of %d lines, asked about"):format(#lines))
end

local field_edit = input.edit

function input:edit(kind)
  if kind == "paste" then
    local text = wmproto.paste()

    if text and text:find("[\r\n]") then
      local count = 0

      for _ in text:gmatch("[^\r\n]+") do count = count + 1 end

      if count > 1 then
        ask_paste(text)
        return true
      end
    end
  end

  return field_edit(self, kind)
end

local field_key = input.key

function input:key(c)
  local k, mods = keys.parts(c)

  look_here(false)

  if k == 9 and (mods & keys.CTRL) == 0 then
    -- The last word, completed from the channel's people.
    local list = chosen and chosen.people or {}
    local before, word = self.text:match("^(.-)(%S*)$")

    if word == "" then return true end

    for _, p in ipairs(list) do
      if p[1]:lower():sub(1, #word) == word:lower() then
        self:set_text(before .. p[1] .. (before == "" and ": " or " "))
        win.dirty = true
        return true
      end
    end

    return true
  end

  if k == keys.UP and mods == 0 and #sent > 0 then
    recall = math.max(1, (recall or (#sent + 1)) - 1)
    self:set_text(sent[recall])
    return true
  end

  if k == keys.DOWN and mods == 0 and recall then
    recall = recall + 1

    if recall > #sent then
      recall = nil
      self:set_text("")
    else
      self:set_text(sent[recall])
    end

    return true
  end

  return field_key(self, c)
end

--------------------------------------------------------------------------
-- A network added: Libera.Chat or OFTC by name, or any server.
--------------------------------------------------------------------------

local KNOWN = { libera = { "Libera", "irc.libera.chat", 6697 }, oftc = { "OFTC", "irc.oftc.net", 6697 } }

local function add_network_sheet()
  if sheet then return end

  local SW, SH = 460, 400
  local fields = {}
  local y = 52

  sheet = ui.sheet{ title = "Add a Network", w = SW, h = SH }

  local function row(label, child)
    sheet:put(ui.label{ x = 18, y = y + 5, w = 130, text = label, color = "text_dim", role = "ui" })
    child.x, child.y = 150, y
    sheet:put(child)
    y = y + 38
    return child
  end

  local function fill(which)
    local k = KNOWN[which]

    if not k then return end

    fields.name:set_text(k[1])
    fields.host:set_text(k[2])
    fields.port:set_text(tostring(k[3]))
    fields.tls.checked = true
    win.dirty = true
  end

  fields.which = row("Network", ui.dropdown{ w = 200, name = "Network",
                                             choices = { { "libera", "Libera.Chat" }, { "oftc", "OFTC" },
                                                         { "other", "Another server" } },
                                             value = "other" })
  fields.which.on_change = function(_, value) fill(value) end
  fields.name = row("Name", ui.field{ w = SW - 168, name = "Name", hint = "Libera" })
  fields.host = row("Address", ui.field{ w = SW - 168, name = "Address", hint = "irc.libera.chat" })
  fields.port = row("Port", ui.field{ w = 90, name = "Port", text = "6697" })
  fields.nick = row("Nickname", ui.field{ w = SW - 168, name = "Nickname", hint = "dan" })
  fields.channels = row("Channels", ui.field{ w = SW - 168, name = "Channels", hint = "#kosmos" })
  fields.tls = ui.checkbox{ x = 150, y = y + 4, text = "Encrypted (TLS)", checked = true }
  sheet:put(fields.tls)

  put_buttons(sheet, SW, SH, {
    { "Add", function()
        local name, host = fields.name.text, fields.host.text
        local nick = fields.nick.text
        local chans = {}

        for ch in fields.channels.text:gmatch("[^%s,]+") do chans[#chans + 1] = ch end

        local net = { name = name, host = host, port = tonumber(fields.port.text) or 6697,
                      tls = fields.tls.checked and true or false, nick = nick, user = nick,
                      realname = nick, channels = chans }

        ask({ type = "add", network = net }, function(r, why)
          if r and r.ok then
            close_sheet()
            print("chat: network " .. name .. " added")
            know_net(name)
            choose(know_conv(name, name, "server"))
            due = true
          else
            said_note = "Not added: " .. tostring(r and r.why or why)
            print("chat: network not added: " .. tostring(r and r.why or why))
            win.dirty = true
          end
        end)
      end, true },
    { "Cancel", function() close_sheet() end },
  })
  win:add(sheet)
  win:focus_on(fields.name)
end

--------------------------------------------------------------------------
-- A person double-clicked: a private conversation with them.
--------------------------------------------------------------------------

local last_press = nil

function crowd:mouse(action, x, y)
  if action ~= "press" then return false end

  local c = chosen
  local list = c and c.people

  if not list then return true end

  look_here(false)

  -- Rows as `draw` lays them: a heading, the operators, a gap, a heading,
  -- the rest.
  local lh = gfx.height("ui") + 4
  local ops, rest = crowd_groups(list)
  local order, ry = {}, 10

  local function group(members)
    if #members == 0 then return end

    ry = ry + lh

    for _, p in ipairs(members) do
      order[#order + 1] = { p = p, y = ry }
      ry = ry + lh
    end

    ry = ry + 6
  end

  group(ops)
  group(rest)

  local hit

  for _, o in ipairs(order) do
    if y >= o.y and y < o.y + lh then hit = o.p end
  end

  if not hit then return true end

  local now = sys.ticks()

  if last_press and last_press.nick == hit[1] and now - last_press.at <= ui.double_click_ticks() then
    -- Made here if chatd has none yet: chatd makes its own when the first
    -- line goes, and the two are one by name.
    choose(know_conv(c.net, hit[1], "private"))
    last_press = nil
  else
    last_press = { nick = hit[1], at = now }
  end

  return true
end

--------------------------------------------------------------------------
-- Together.
--------------------------------------------------------------------------

side = ui.sidebar{ x = 0, y = 8, w = SIDE - 1, h = H - 16, items = {},
                   follow = { "left", "top", "bottom" },
                   on_select = function(_, id)
                     local n = tonumber(tostring(id):match("^c(%d+)$"))

                     if n and by_n[n] then choose(by_n[n]) end
                   end,
                   on_action = function() add_network_sheet() end }

-- What a script reads by the sidebar's name: a row a conversation, its
-- unread count after it and `!` for a mention.
side.control, side.name = "conversations", "Conversations"

function side:read()
  local out = {}

  for _, net in ipairs(net_order) do
    local n = net_info[net]

    out[#out + 1] = net .. " " .. (n and n.state or "not running")

    for _, c in ipairs(net_convs[net]) do
      if c.kind ~= "server" then
        out[#out + 1] = ("  %s/%s %d%s"):format(net, c.name, c.unread or 0,
                                               (c.mentions or 0) > 0 and " !" or "")
      end
    end
  end

  return table.concat(out, "\n")
end

function win:on_frame()
  self.poll_wait_ticks = 250

  if not due then
    -- Without a watch (chatd not yet running), a look a second; with one,
    -- a look every ten, which is what notices a chatd started again.
    local every = watching and 10 * counter_hz or counter_hz

    if self.looked and sys.ticks() - self.looked < every then return false end
  end

  self.looked = sys.ticks()
  due = false
  hear()
  return true
end

for _, v in ipairs({ side_ground, side, topic, log, crowd, bar, input }) do
  win:add(v)
end

-- **Every conversation opens on what its file kept, before chatd says a
-- word**: `/Home/Chat` listed and the first conversation's last lines read,
-- the first thing the worker does - and then chatd asked.
local prefer = nil

if opened then
  local net, stem = tostring(opened):match("^" .. HOME:gsub("%p", "%%%0") .. "/([^/]+)/(.+)%.chat$")

  if net then
    prefer = { net = net,
               name = (stem:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)) }
  end
end

win:ask(LISTING, { home = HOME, prefer = prefer, keep = FROM_FILE }, function(r, why)
  if type(r) ~= "table" then
    print("chat: " .. HOME .. " not read: " .. tostring(why))
    return
  end

  for _, n in ipairs(r.nets or {}) do
    know_net(n.name)
    for _, name in ipairs(n.convs) do know_conv(n.name, name) end
  end

  if r.pick and not chosen then
    local c = know_conv(r.pick.net, r.pick.name)

    c.loaded = true
    merge_file(c, r.lines)
    print(("chat: opened on %s %s, %d line(s) from its file"):format(c.net, c.name, #(r.lines or {})))
    choose(c)
  end

  refresh_side()
end, "listing")

hear()
win:focus_on(input)
print("chat: open")

win:run()

-- Gone: no window shows anything, so every banner may be said.
pcall(fs.send, "/Running/chatd", { type = "looking" })
