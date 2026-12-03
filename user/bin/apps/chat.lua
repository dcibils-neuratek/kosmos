-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon app
-- kosmos: name Chat
-- kosmos: section Internet
--
-- Chat: IRC, in a window (`docs/irc.md`, C3; the drawing is `docs/irc.html`).
--
--   chat                    every network `chatd` keeps, and what was said
--
-- **As the drawing has it**: the networks down the side, each with its
-- channels and private conversations under it and their unread counts; the
-- topic across the top; the conversation - each line's time, the name in a
-- colour of its own, the line, joins and parts folded into one dim line, a
-- mention marked; the channel's people at the right by rank; and the input
-- line, with the nickname in use beside it.
--
-- **The window holds no connection.** `chatd` does, and keeps them when
-- the window closes (`docs/irc.md`, decision 5). The window starts it if it
-- is not running, hands it a code to pulse when something happens
-- (`win:watch_code`, `docs/pulses.md`), and on the pulse asks what
-- happened since the last it heard - on its own frame, never in a paint.
-- `chatd` answers from memory, in microseconds; it is the one kind of call
-- this window makes, and it never waits on the network.
--
-- **What it already knows it draws at once**: the last lines of each
-- conversation from its history file when the window opens, and a line
-- typed - dim, the moment Return is pressed, and solid when the server
-- sends it back.

local ui = use("/Kosmos/Libraries/ui.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local theme = ui.theme
local keys = use("/Kosmos/Libraries/keys.lua")

local W, H = 980, 600
local SIDE, PEOPLE = 220, 180
local TOPIC, INPUT = 40, 44
local HOME = "/Home/Chat"

-- A conversation keeps this many lines in memory; the file keeps all.
local KEEP = 2000
-- From the history file when a conversation is first shown.
local FROM_FILE = 200

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local win, err = ui.window{ title = "Chat", w = W, h = H, x = 100, y = 70 }

if not win then
  print("chat: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- Asking chatd.
--
-- **Where `window:ask` goes** (`docs/nowait.md` N3): each `ask` below is a
-- call to `chatd` made on this window's own thread. `chatd` answers from
-- what it holds, so it is short - but it is still a wait on another
-- process, and when the window gets a worker of its own every call here
-- moves to it: `win:ask("/Running/chatd", req, function(reply) ... end)`.
--------------------------------------------------------------------------

local function ask(req, pass)
  -- WINDOW:ASK - this call moves to the window's worker when N3 lands.
  local ok, reply = pcall(fs.send, "/Running/chatd", req, pass)

  if ok and type(reply) == "table" then return reply end

  return nil, ok and "chatd said nothing" or tostring(reply)
end

local launched = false

local function start_chatd()
  if fs.getattr("/Running/chatd") or launched then return end

  launched = true
  fs.send("/Running/wm", { type = "launch", program = "chatd", wait = false })
  print("chat: chatd started")
end

--------------------------------------------------------------------------
-- What chatd keeps, as this window knows it.
--------------------------------------------------------------------------

local networks = {}          -- as `status` gave them, in order
local convs = {}             -- id -> { id, net, name, kind, unread, mentions, topic, joined }
local lines = {}             -- id -> { { time, kind, who, text, mine, mention, pending } }
local loaded = {}            -- id -> true once its history file was read
local people = {}            -- id -> { { nick, rank, away } }
local after = 0              -- the newest event heard
local chosen = nil           -- the conversation shown
local due = true             -- a pulse came: ask what happened
local watching = false
local said_note = ""         -- a word at the foot of the conversation

local function conv_named(net, name)
  local key = name:lower()

  for _, c in pairs(convs) do
    if c.net == net and c.name:lower() == key then return c end
  end
end

local function network_of(c)
  for _, n in ipairs(networks) do
    if n.name == c.net then return n end
  end
end

-- A conversation's name as its file's, as `chatd` writes it.
local function file_name(name)
  local s = name:gsub("%%", "%%25"):gsub("/", "%%2F")

  if s:sub(1, 1) == "." then s = "%2E" .. s:sub(2) end

  return s
end

local function unescape(s)
  return (s:gsub("\\(.)", { ["\\"] = "\\", t = "\t", n = "\n", r = "\r" }))
end

local function add_line(id, l)
  local list = lines[id] or {}

  lines[id] = list
  list[#list + 1] = l

  if #list > KEEP then table.remove(list, 1) end
end

-- The last lines of a conversation's history file: read once, when it is
-- first shown. A file, not a question to chatd.
local function load_history(c)
  if loaded[c.id] then return end

  loaded[c.id] = true

  local text = fs.read(HOME .. "/" .. c.net .. "/" .. file_name(c.name) .. ".chat")

  if type(text) ~= "string" then return end

  local from_file = {}

  for line in text:gmatch("[^\n]+") do
    local t, kind, who, words = line:match("^(%d+)\t([^\t]*)\t([^\t]*)\t(.*)$")

    if t then
      from_file[#from_file + 1] = { time = tonumber(t), kind = kind,
                                    who = who ~= "" and unescape(who) or nil,
                                    text = unescape(words) }
    end
  end

  -- What the file has goes before what this window heard since it opened;
  -- a line in both is kept once.
  local have, out = {}, {}

  for _, l in ipairs(lines[c.id] or {}) do
    have[("%d|%s|%s|%s"):format(l.time or 0, l.kind, l.who or "", l.text or "")] = true
  end

  for i = math.max(1, #from_file - FROM_FILE + 1), #from_file do
    local l = from_file[i]

    if not have[("%d|%s|%s|%s"):format(l.time, l.kind, l.who or "", l.text)] then
      out[#out + 1] = l
    end
  end

  for _, l in ipairs(lines[c.id] or {}) do out[#out + 1] = l end

  lines[c.id] = out
end

--------------------------------------------------------------------------
-- The views.
--------------------------------------------------------------------------

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H, follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
end

local side                    -- made below, its items from `status`

local topic = ui.view{ x = SIDE, y = 0, w = W - SIDE, h = TOPIC,
                       follow = { "left", "right", "top" } }
local log = ui.view{ x = SIDE, y = TOPIC, w = W - SIDE - PEOPLE, h = H - TOPIC - INPUT,
                     follow = { "left", "right", "top", "bottom" } }
local crowd = ui.view{ x = W - PEOPLE, y = TOPIC, w = PEOPLE, h = H - TOPIC - INPUT,
                       follow = { "right", "top", "bottom" } }
local bar = ui.view{ x = SIDE, y = H - INPUT, w = W - SIDE, h = INPUT,
                     follow = { "left", "right", "bottom" } }
local input = ui.field{ x = SIDE + 110, y = H - INPUT + (INPUT - 28) // 2, w = W - SIDE - 126,
                        text = "", hint = "Message", follow = { "left", "right", "bottom" } }

-- The input line takes Tab, for a name: Control with Tab still moves on.
input.takes_tab = true

log.focusable = true
log.scroll = 0               -- rows up from the newest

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
  if l.kind == "action" then return nil, "* " .. tostring(l.who) .. " " .. tostring(l.text or "") end
  if l.kind == "topic" then return nil, tostring(l.who) .. " set the topic: " .. tostring(l.text or "") end
  if l.kind == "kick" then return nil, tostring(l.who) .. " was removed " .. tostring(l.text or "") end
  if l.kind == "mode" then return nil, tostring(l.who) .. " sets " .. tostring(l.text or "") end
  if l.kind == "info" or l.kind == "error" or l.kind == "notice" and not l.who then
    return nil, tostring(l.text or "")
  end
  if l.kind == "notice" then return "-" .. tostring(l.who) .. "-", tostring(l.text or "") end

  return l.who, tostring(l.text or "")
end

-- Joins, parts, quits and nickname changes in a row, as one quiet line.
local function folded(list)
  local out, run = {}, nil

  local function close_run()
    if not run then return end

    local parts = {}

    if run.join > 0 then parts[#parts + 1] = ("%d joined"):format(run.join) end
    if run.left > 0 then parts[#parts + 1] = ("%d left"):format(run.left) end
    if run.nick > 0 then parts[#parts + 1] = ("%d changed name"):format(run.nick) end

    if run.count == 1 then
      local l = run.first
      local what = l.kind == "join" and "joined" or l.kind == "nick" and ("is now " .. tostring(l.text))
                   or "left"

      out[#out + 1] = { time = l.time, kind = "quiet", text = tostring(l.who) .. " " .. what }
    else
      out[#out + 1] = { time = run.first.time, kind = "quiet", text = table.concat(parts, ", ") }
    end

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

function log:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)

  local c = chosen and convs[chosen]

  if not c then
    g:text(24, 24, #networks == 0 and "No networks yet: chatd keeps them in /Home/Chat"
           or "Choose a conversation", theme.text_dim, nil, "ui")
    return
  end

  local list = folded(lines[c.id] or {})
  local lh = gfx.height(ROLE) + 2
  local room = self.w - TIME_W - NAME_W - 24
  local y = self.h - 8
  local skip = self.scroll
  local offset = clock.offset()

  for i = #list, 1, -1 do
    local l = list[i]
    local rows, who = rows_of(l, room)
    local quiet = l.kind == "quiet" or l.kind == "info"
    local ink = (l.pending or quiet) and theme.text_dim
                or (l.kind == "error" and theme.bad) or theme.text

    for r = #rows, 1, -1 do
      if skip > 0 then
        skip = skip - 1
      else
        y = y - lh

        if y < -lh then return end

        if l.mention then g:fill(0, y - 1, self.w, lh, theme.mix(theme.window, theme.accent, 36)) end

        if r == 1 then
          g:text(10, y, hhmm(l.time, offset), theme.text_dim, nil, "ui")

          if who then
            g:text(TIME_W, y, ui.fitted(who, NAME_W - 8, ROLE),
                   l.pending and theme.text_dim or ink_of(who), nil, ROLE)
          end
        end

        g:text(TIME_W + NAME_W, y, rows[r], ink, nil, ROLE)
      end
    end
  end
end

function log:wheel(n)
  -- A turn up (positive) goes back in time.
  self.scroll = math.max(0, self.scroll + n * ui.WHEEL_ROWS)
  win.dirty = true
  return true
end

function topic:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, self.h - 1, self.w, 1, theme.line_soft)

  local c = chosen and convs[chosen]

  if not c then return end

  local name = c.kind == "server" and c.net or c.name
  local y = (self.h - gfx.height("title")) // 2

  g:text(16, y, name, theme.text, nil, "title")

  local x = 16 + gfx.measure(name, "title") + 14
  local about = c.topic or ""

  if c.kind == "server" then
    local n = network_of(c)

    about = n and (n.state .. (n.why and (": " .. n.why) or "")) or ""
  end

  g:text(x, (self.h - gfx.height("ui")) // 2, ui.fitted(about, self.w - x - 16, "ui"),
         theme.text_dim, nil, "ui")
end

function crowd:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(0, 0, 1, self.h, theme.line_soft)

  local c = chosen and convs[chosen]
  local list = c and people[c.id]

  if not list then return end

  local lh = gfx.height("ui") + 4
  local y = 10
  local ops, rest = {}, {}

  for _, p in ipairs(list) do
    if p[2] == "@" or p[2] == "~" or p[2] == "&" then ops[#ops + 1] = p else rest[#rest + 1] = p end
  end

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

  local c = chosen and convs[chosen]
  local n = c and network_of(c)
  local nick = n and n.nick or ""

  g:text(16, (self.h - gfx.height("ui")) // 2, ui.fitted(said_note ~= "" and said_note or nick, 90, "ui"),
         said_note ~= "" and theme.bad or theme.text_dim, nil, "ui")
end

--------------------------------------------------------------------------
-- The sidebar, from what chatd keeps.
--------------------------------------------------------------------------

local function sidebar_items()
  local items = {}

  for _, n in ipairs(networks) do
    local server = nil

    for _, c in ipairs(n.convs or {}) do
      if c.kind == "server" then server = c end
    end

    items[#items + 1] = { id = server and ("c" .. server.id) or ("n" .. n.name), name = n.name,
                          dot = n.state == "connected" and "live"
                                or (n.state == "disconnected" and "none" or "warn"),
                          note = n.state ~= "connected" and (n.state:sub(1, 1):upper() .. n.state:sub(2)) or nil,
                          lock = n.signed_in == nil and nil or (not n.signed_in) or nil }

    for _, c in ipairs(n.convs or {}) do
      if c.kind ~= "server" then
        items[#items + 1] = { id = "c" .. c.id, name = c.name, indent = true,
                              note = (c.unread or 0) > 0 and tostring(c.unread) or nil,
                              accent = (c.mentions or 0) > 0 or nil }
      end
    end

    items[#items + 1] = { gap = true }
  end

  return items
end

local function refresh_people(c)
  if not c or c.kind ~= "channel" then return end

  local list, from = {}, 1

  while from do
    local r = ask{ type = "people", network = c.net, channel = c.name, from = from }

    if not (r and r.ok) then break end

    for _, p in ipairs(r.people or {}) do list[#list + 1] = p end

    from = r.next
  end

  people[c.id] = list
end

local function choose(id)
  local c = convs[id]

  if not c then return end

  chosen = id
  log.scroll = 0
  load_history(c)
  refresh_people(c)

  if (c.unread or 0) > 0 then
    ask{ type = "read", network = c.net, target = c.name }
    c.unread, c.mentions = 0, 0
  end

  if side then
    side.items = sidebar_items()
    side.selected = "c" .. id
  end

  print(("chat: showing %s %s"):format(c.net, c.name))
  win.dirty = true
end

--------------------------------------------------------------------------
-- What chatd says: its status, and what happened since.
--------------------------------------------------------------------------

local function take_status()
  local s = ask{ type = "status" }

  if not (s and s.ok) then return false end

  networks = s.networks or {}

  for _, n in ipairs(networks) do
    for _, c in ipairs(n.convs or {}) do
      local mine = convs[c.id] or {}

      mine.id, mine.net, mine.name, mine.kind = c.id, n.name, c.name, c.kind
      mine.unread, mine.mentions, mine.topic, mine.joined = c.unread, c.mentions, c.topic, c.joined
      convs[c.id] = mine
    end
  end

  if side then side.items = sidebar_items() end

  return true
end

-- A line typed shows at once, dim; the server's copy makes it solid.
local function settle_pending(id, ev)
  for _, l in ipairs(lines[id] or {}) do
    if l.pending and l.text == ev.text and (l.kind == ev.kind) then
      l.pending = nil
      l.time = ev.time
      return true
    end
  end
end

local function take_events()
  local more = true
  local refresh_crowd = false

  while more do
    local r = ask{ type = "since", after = after }

    if not (r and r.ok) then return end

    -- chatd started again: its numbers start again.
    if (r.newest or 0) < after then after = 0 end

    for _, ev in ipairs(r.events or {}) do
      after = math.max(after, ev.seq)

      if not convs[ev.conv] then take_status() end

      if not (ev.mine and settle_pending(ev.conv, ev)) then
        add_line(ev.conv, { time = ev.time, kind = ev.kind, who = ev.who, text = ev.text,
                            mine = ev.mine, mention = ev.mention })
      end

      if QUIET[ev.kind] or ev.kind == "kick" or ev.kind == "mode" then refresh_crowd = true end
    end

    more = r.more
  end

  if refresh_crowd and chosen then refresh_people(convs[chosen]) end
end

local function hear()
  if not take_status() then
    -- chatd gone: its watch went with it, and a new one is asked for when
    -- it is back.
    watching = false
    start_chatd()
    return false
  end

  if not watching then
    local code, door = win:watch_code(function() due = true end)

    if code then
      local r = ask({ type = "watch", code = code }, door)

      pcall(sys.release, door)
      watching = r and r.ok or false
      if not watching then win:drop_code(code) end
      if watching then print("chat: chatd tells this window when something happens") end
    end
  end

  take_events()

  if chosen and convs[chosen] and (convs[chosen].unread or 0) > 0 then
    ask{ type = "read", network = convs[chosen].net, target = convs[chosen].name }
    convs[chosen].unread, convs[chosen].mentions = 0, 0
    if side then side.items = sidebar_items() end
  end

  if not chosen then
    -- The first channel there is, or the first network's own lines.
    for _, n in ipairs(networks) do
      for _, c in ipairs(n.convs or {}) do
        if c.kind == "channel" and not chosen then choose(c.id) end
      end
    end

    for _, n in ipairs(networks) do
      if not chosen and n.convs and n.convs[1] then choose(n.convs[1].id) end
    end
  end

  return true
end

--------------------------------------------------------------------------
-- The input line: Return sends, Up and Down recall, Tab completes a name.
--------------------------------------------------------------------------

local sent, recall = {}, nil

local function send_line(text)
  local c = chosen and convs[chosen]

  if text == "" or not c then return end

  sent[#sent + 1] = text
  if #sent > 100 then table.remove(sent, 1) end
  recall = nil

  -- What is said, shown now, dim, until the server's copy arrives.
  local is_command = text:sub(1, 1) == "/" and text:sub(1, 2) ~= "//"
  local me = text:match("^/me%s+(.+)$")
  local n = network_of(c)

  if c.kind ~= "server" and (not is_command or me) then
    add_line(c.id, { time = (clock.now() or {}).epoch, kind = me and "action" or "message",
                     who = n and n.nick, text = me or (text:sub(1, 2) == "//" and text:sub(2) or text),
                     mine = true, pending = true })
  end

  local r, why = ask{ type = "input", network = c.net, target = c.name, text = text }

  if not (r and r.ok) then
    said_note = tostring(r and r.why or why)
    add_line(c.id, { time = (clock.now() or {}).epoch, kind = "error",
                     text = "Not sent: " .. tostring(r and r.why or why) })
  else
    said_note = ""
  end

  log.scroll = 0
  win.dirty = true
end

input.on_enter = function(self, text)
  self:set_text("")
  send_line(text)
end

local field_key = input.key

function input:key(c)
  local k, mods = keys.parts(c)

  if k == 9 and (mods & keys.CTRL) == 0 then
    -- The last word, completed from the channel's people.
    local cv = chosen and convs[chosen]
    local list = cv and people[cv.id] or {}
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
-- A person double-clicked: a private conversation with them.
--------------------------------------------------------------------------

local last_press = nil

function crowd:mouse(action, x, y)
  if action ~= "press" then return false end

  local c = chosen and convs[chosen]
  local list = c and people[c.id]

  if not list then return true end

  -- Rows as `draw` lays them: a heading, the operators, a gap, a heading,
  -- the rest.
  local lh = gfx.height("ui") + 4
  local ops, rest = {}, {}

  for _, p in ipairs(list) do
    if p[2] == "@" or p[2] == "~" or p[2] == "&" then ops[#ops + 1] = p else rest[#rest + 1] = p end
  end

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
    local existing = conv_named(c.net, hit[1])

    if existing then
      choose(existing.id)
    else
      -- None in chatd yet: one is made when the first line goes, and the
      -- window waits for it under the person's name.
      local id = "new:" .. c.net .. ":" .. hit[1]

      convs[id] = { id = id, net = c.net, name = hit[1], kind = "private", unread = 0, mentions = 0 }
      chosen = id
      lines[id] = lines[id] or {}
      win.dirty = true
    end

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

                     if n then choose(n) end
                   end }

function win:on_frame()
  self.poll_wait_ticks = 250

  -- A conversation opened with a person: once chatd has it, it is that one.
  if type(chosen) == "string" then
    local c = convs[chosen]
    local real = c and conv_named(c.net, c.name)

    if real and real.id ~= chosen then
      for _, l in ipairs(lines[chosen] or {}) do add_line(real.id, l) end
      lines[chosen], convs[chosen] = nil, nil
      choose(real.id)
    end
  end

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

-- Every conversation opens on what its file kept, before chatd says a word.
start_chatd()
hear()
win:focus_on(input)
print(("chat: open, %d network(s)"):format(#networks))

win:run()
