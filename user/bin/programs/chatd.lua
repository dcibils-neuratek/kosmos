-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network keyring-irc
-- chatd: Chat's half that runs without the window (`docs/irc.md`, C2).
--
--   chatd                 every network in /Home/Chat, kept connected
--   chatd &               the same, in the background - as Chat starts it
--
-- **What maild is for Mail.** The window starts it the first time Chat
-- opens, and it keeps going when the window closes, so connections stay up
-- and what is said is kept while nobody looks.
--
-- **Each network is a coroutine**, stepped when its connection has news,
-- and one loop waits on every connection at once (`fs.poll`), answering
-- `/Running/chatd` between. **The waits are all here**: looking a name up,
-- TLS, registration, SASL, a reconnect's pause. The window never makes one
-- (`docs/nowait.md`).
--
-- A network is a file, `/Home/Chat/<name>/network`, holding a table:
--
--   { name = "Kosmos", host = "irc.example.org", port = 6697, tls = true,
--     nick = "dan", nicks = { "dan_", "dan__" },   tried when one is taken
--     user = "dan", realname = "Dan",
--     account = "dan",                 SASL PLAIN's name, when it signs in
--     channels = { "#kosmos" },        joined, and joined again
--     sign_in = "account",             "none", "server" (IRC's PASS) or
--                                      "account" (SASL); as the drawing's
--                                      Sign in (`docs/irc.html`)
--     at_login = true,                 connected when Kosmos starts
--     certificate = "/Home/ca.der",    an authority of its own, a test's
--     tls_name = "irc.example.org" }   the name its certificate is for
--
-- **The account's password is the keyring's**, through Chat's `irc` door
-- (`fs.irc_password(service, account)`, service `irc://<host>:<port>`,
-- `KEY_KIND_IRC`), read for the sign-in and not kept. Where the door was
-- not handed - a `chatd` started by something that did not hold it - a
-- password handed by `{ type = "password" }` is held in this process's
-- memory for the run and nowhere else, never a file, and the log says so.
--
-- **The IRC Kit does every byte** (`use("/Kosmos/Kits/irc")`): the
-- connection's bytes go in, lines come out as tables; what goes back is
-- written by it, so nothing a person types can put CR LF on the wire.
--
-- **What it answers** at `/Running/chatd`, in tables (an application's own
-- name, which `CLAUDE.md` lets take tables):
--
--   { type = "status" }                    networks and their conversations
--   { type = "since", after = n }          what happened after event n, a
--                                          message's worth at a time
--   { type = "people", network =, channel =, from = n }   a channel's people
--   { type = "input", network =, target =, text = }       a line typed:
--                                          a message, or a command
--                                          (/join /part /msg /me /nick
--                                          /topic /away /quit, any other
--                                          sent as it is)
--   { type = "join" | "part", network =, channel = }
--   { type = "read", network =, target = } its unread count back to nought
--   { type = "connect" | "disconnect", network = }
--   { type = "add", network = { ... } }    a network written and started
--   { type = "password", network =, secret =, account =, server = }
--                                          kept in the keyring, and signed
--                                          in with; `account` names it;
--                                          `server`, the server's password
--                                          (PASS) rather than an account's
--   { type = "forget", network = }         the password forgotten
--   { type = "remove", network = }         the network ended and its file
--                                          removed; its history is kept
--   { type = "looking", network =, target = }   the conversation a window
--                                          shows, said when it is chosen
--                                          and when the person types or
--                                          clicks there; none, nothing
--   { type = "watch", code = }             a pulse of `code` to the
--                                          endpoint passed with it when
--                                          something happens; `unwatch`
--
-- **Told, not looked for** (`docs/pulses.md`): when lines arrive, every
-- watcher is pulsed - at most once each 50 ms - with the newest event's
-- number, and asks `since` on its own loop. `chatd` never waits on anyone.
--
-- **Banners** (`docs/irc.md` C4): a line that names the person, or a
-- private message, is said through `/Notifications` - its press opens the
-- conversation's history file, which Chat opens on that conversation -
-- unless a window said in the last minute that it is showing that very
-- conversation (`looking`). A window cannot know whether it is in front;
-- a person typing or clicking in it a minute ago is what stands for that.
-- One banner a conversation each ten seconds; Do Not Disturb holds them
-- as it holds the rest.
--
-- **History** is a file a conversation, `/Home/Chat/<network>/<name>.chat`,
-- a line a message - its time, its kind, who, the text, between tabs -
-- appended every half second, or at once for a line that mentions the
-- person. What people say is never printed to the log: the log says what
-- the connection does.

local irc = use("/Kosmos/Kits/irc")
local netstream = use("/Kosmos/Libraries/netstream.lua")
local files = use("/Kosmos/Libraries/files.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local notify = use("/Kosmos/Libraries/notify.lua")

local HOME = "/Home/Chat"

-- The capabilities asked for, where offered (`docs/irc.md`, the table).
local WANT = { "cap-notify", "sasl", "server-time", "message-tags", "batch",
               "echo-message", "away-notify", "account-notify", "extended-join",
               "multi-prefix", "chghost", "setname", "invite-notify",
               "standard-replies", "draft/chathistory" }

-- How long without a word before asking (PING), and before giving up.
local QUIET_ASK_S, QUIET_GIVE_UP_S = 90, 180
-- Registration has this long to finish.
local REGISTER_S = 60
-- A reconnect's pause: doubled each failure, from and up to these.
local RETRY_FIRST_S, RETRY_MOST_S = 5, 300
-- What is kept in memory, every conversation together; the files keep all.
local KEEP_EVENTS = 4000
-- History is written in batches this far apart.
local FLUSH_S = 0.5
-- A watcher is pulsed at most this often.
local PULSE_S = 0.05
-- What one reply may carry, roughly, under a message's 2048 bytes.
local REPLY_BUDGET = 1500
-- Pacing what this machine sends: a burst of five, then one a second.
local SEND_COST_S, SEND_AHEAD_S = 1, 5
-- A window's word that it shows a conversation holds this long.
local LOOKING_S = 60
-- One banner a conversation, at most this often.
local BANNER_S = 10

local hz = (sys.info() or {}).tick_hz or 250
local counter_hz = netstream.counter()
local function ticks_in(s) return math.floor(s * counter_hz) end

-- The time, as seconds since 1970, from the clock once and the counter after.
local epoch0, ticks0 = 0, sys.ticks()

do
  local dev = fs.read("/Devices/clock")

  if type(dev) == "table" and dev.epoch then epoch0 = dev.epoch end
end

local function now_epoch() return epoch0 + (sys.ticks() - ticks0) // counter_hz end

local function note(n, text)
  print(("chatd: %s: %s"):format(n and n.name or "-", text))
end

local networks = {}            -- in the order they were read
local by_name = {}             -- folded name -> network
local watchers = {}            -- endpoint capability -> { code, last }
local passwords = {}           -- network name -> password, where there is no keyring door
local looking = nil            -- { net, key, at }: what a window said it shows

--------------------------------------------------------------------------
-- Events: everything a window draws, numbered.
--------------------------------------------------------------------------

local events, seq = {}, 0
local next_conv_id = 0
local pulse_due = false

local function after_event()
  pulse_due = true
end

--------------------------------------------------------------------------
-- History files.
--------------------------------------------------------------------------

local hist_region = nil
local pending_files = {}       -- path -> { lines }, waiting for the flush
local file_sizes = {}          -- path -> bytes, as far as this run knows
local last_flush = sys.ticks()

-- A conversation's name as a file's: `/` and `%` written as %2F and %25,
-- and a leading dot kept from hiding it.
local function file_name(name)
  local s = name:gsub("%%", "%%25"):gsub("/", "%%2F")

  if s:sub(1, 1) == "." then s = "%2E" .. s:sub(2) end

  return s
end

local function escape_field(s)
  return (tostring(s or ""):gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"):gsub("\r", "\\r"))
end

local function flush_history()
  last_flush = sys.ticks()

  for path, lines in pairs(pending_files) do
    local text = table.concat(lines)

    pending_files[path] = nil

    if not hist_region or hist_region.size < #text then
      if hist_region then regions.free(hist_region) end
      hist_region = regions.unmapped(math.max(65536, #text))
    end

    if hist_region then
      if not file_sizes[path] then
        local a = fs.getattr(path)

        file_sizes[path] = a and a.size or 0
      end

      local ok = sys.region_write(hist_region.cap, 0, text)
      local put, why

      if ok then put, why = fs.write_from_at(path, hist_region.cap, file_sizes[path], #text, true) end

      if put == #text then
        file_sizes[path] = file_sizes[path] + #text
      else
        print("chatd: history not kept in " .. path .. ": " .. tostring(why))
        file_sizes[path] = nil
      end
    end
  end
end

local banner                  -- below, after `fold`

local function keep_line(n, conv, ev)
  local path = n.dir .. "/" .. file_name(conv.name) .. ".chat"
  local line = ("%d\t%s\t%s\t%s\n"):format(ev.time, ev.kind, escape_field(ev.who),
                                           escape_field(ev.text))

  pending_files[path] = pending_files[path] or {}
  table.insert(pending_files[path], line)

  if ev.mention then flush_history() end
end

--------------------------------------------------------------------------
-- Conversations.
--------------------------------------------------------------------------

local function fold(n, name) return irc.fold(name, n.casemapping or "rfc1459") end

local function is_channel(n, name)
  local first = name:sub(1, 1)

  return first ~= "" and (n.chantypes or "#&"):find(first, 1, true) ~= nil
end

local function conv_of(n, name, kind)
  local key = fold(n, name)
  local c = n.convs[key]

  if not c then
    next_conv_id = next_conv_id + 1
    c = { id = next_conv_id, name = name,
          kind = kind or (is_channel(n, name) and "channel" or "private"),
          unread = 0, mentions = 0, people = {}, count = 0, joined = false }
    n.convs[key] = c
    n.order[#n.order + 1] = key
  end

  return c
end

local function server_conv(n) return conv_of(n, n.name, "server") end

-- Does `text` say the person's nickname, as a word of its own?
local function mentions(n, text)
  if not n.me or n.me == "" then return false end

  local t, me = fold(n, text), fold(n, n.me)
  local at = 1

  while true do
    local s, e = t:find(me, at, true)

    if not s then return false end

    local before, after = t:sub(s - 1, s - 1), t:sub(e + 1, e + 1)

    if not before:match("[%w_%-%[%]\\`^{}|]") and not after:match("[%w_%-%[%]\\`^{}|]") then
      return true
    end

    at = e + 1
  end
end

-- The conversation's history file, which is also what a banner opens.
local function history_path(n, conv)
  return n.dir .. "/" .. file_name(conv.name) .. ".chat"
end

-- A mention or a private message, said in a banner - unless a window is
-- showing that conversation to somebody (`looking`), or one was said for
-- it a moment ago.
banner = function(n, conv, ev)
  local now = sys.ticks()

  if looking and looking.net == n and looking.key == fold(n, conv.name)
     and now - looking.at < ticks_in(LOOKING_S) then
    return
  end

  if conv.bannered and now - conv.bannered < ticks_in(BANNER_S) then return end

  conv.bannered = now

  local title = conv.kind == "private" and tostring(ev.who)
                or ("%s in %s"):format(tostring(ev.who), conv.name)
  local text = ev.text or ""

  if ev.kind == "action" then text = "* " .. tostring(ev.who) .. " " .. text end

  -- mIRC's codes are for drawing; a banner shows the words.
  local ok, plain = pcall(irc.strip, text)

  local id, why = notify.post{ title = title, body = ok and plain or text,
                               open = history_path(n, conv) }

  if not id then note(n, "no banner: " .. tostring(why)) end
end

--------------------------------------------------------------------------
-- What was missed (`docs/irc.md` C6), by IRCv3's draft/chathistory.
--
-- Each channel remembers when its last line was said, and the lines said
-- in that second; joining it again asks the server for what came after
-- (`CHATHISTORY AFTER`). After a restart that time is read from the end of
-- the conversation's history file. The server's times are finer than a
-- second and the file's are not, so the lines of the last second are what
-- keeps one already kept from coming twice. What arrives is kept and
-- counted as unread, and says no banner: a dozen banners for a channel
-- that talked overnight would be noise.
--------------------------------------------------------------------------

local TAIL = 8192               -- of a history file, read for its last time
local tail_region = nil

local function seen_line(conv, time, key)
  if not conv.last_seen or time > conv.last_seen then
    conv.last_seen, conv.seen_lines = time, {}
  end

  if time == conv.last_seen then conv.seen_lines[key] = true end
end

-- When the last line kept of `conv` was said: what this run heard, or
-- the history file's last lines.
local function last_kept(n, conv)
  if conv.last_seen then return conv.last_seen end

  local path = n.dir .. "/" .. file_name(conv.name) .. ".chat"
  local a = fs.getattr(path)

  if not a or not a.size or a.size == 0 then return nil end

  tail_region = tail_region or regions.unmapped(TAIL)

  if not tail_region then return nil end

  local want = math.min(a.size, TAIL)
  local got = fs.read_into(path, tail_region.cap, a.size - want, want)

  if type(got) ~= "number" or got <= 0 then return nil end

  -- The first line may be cut; its time is then too small, and `seen_line`
  -- keeps the largest.
  for line in sys.region_read(tail_region.cap, 0, got):gmatch("[^\n]+") do
    local t, kind, rest = line:match("^(%d+)\t([^\t]*)\t(.*)$")

    if t and (kind == "message" or kind == "action" or kind == "notice") then
      seen_line(conv, tonumber(t), kind .. "\t" .. rest)
    end
  end

  return conv.last_seen
end

-- Seconds since 1970 as IRCv3 writes a time.
local function iso_time(t)
  local days, secs = t // 86400, t % 86400
  local z = days + 719468
  local era = (z >= 0 and z or z - 146096) // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local d = doy - (153 * mp + 2) // 5 + 1
  local m = mp < 10 and mp + 3 or mp - 9
  local y = yoe + era * 400 + (m <= 2 and 1 or 0)

  return ("%04d-%02d-%02dT%02d:%02d:%02d.000Z"):format(y, m, d, secs // 3600,
                                                      secs % 3600 // 60, secs % 60)
end

-- An event: kept in memory, appended to its conversation's file, and the
-- watchers told. `mine` is a line this machine sent.
local function event(n, conv, kind, who, text, opts)
  opts = opts or {}

  local time = opts.time or now_epoch()
  local said_kind = kind == "message" or kind == "action" or kind == "notice"

  -- A line the server plays back that this machine kept already is not
  -- kept twice (`missed`, below).
  if said_kind and conv.kind == "channel" then
    local key = ("%s\t%s\t%s"):format(kind, escape_field(who), escape_field(text))

    if opts.replayed and conv.last_seen
       and (time < conv.last_seen or (time == conv.last_seen and conv.seen_lines[key])) then
      return nil
    end

    seen_line(conv, time, key)
  end

  seq = seq + 1

  local ev = { seq = seq, net = n.name, conv = conv.id, kind = kind, who = who,
               text = text, time = time, mine = opts.mine or nil }

  if opts.replayed then
    n.replayed = (n.replayed or 0) + 1
    ev.replayed = true            -- said before: `autod` fires on none of these
  end

  if not opts.mine and (kind == "message" or kind == "action" or kind == "notice")
     and conv.kind ~= "server" then
    if conv.kind == "private" or mentions(n, text or "") then
      ev.mention = true
      conv.mentions = conv.mentions + 1
    end

    conv.unread = conv.unread + 1
  end

  events[#events + 1] = ev

  if #events > KEEP_EVENTS then table.remove(events, 1) end

  -- A notice is a service talking (NickServ's "this nickname is
  -- registered"), and not somebody wanting the person: no banner.
  if ev.mention and kind ~= "notice" and not opts.no_banner then banner(n, conv, ev) end

  conv.count = conv.count + 1

  if not opts.quiet_file then keep_line(n, conv, ev) end

  after_event()
  return ev
end

--------------------------------------------------------------------------
-- The time a line carries (server-time), as seconds since 1970.
--------------------------------------------------------------------------

local function days_from_civil(y, m, d)
  y = (m <= 2) and (y - 1) or y

  local era = (y >= 0 and y or y - 399) // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy

  return era * 146097 + doe - 719468
end

local function time_of(msg)
  local t = msg.tags and msg.tags.time

  if not t then return nil end

  local y, mo, d, h, mi, s = t:match("^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+):(%d+)")

  if not y then return nil end

  return days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
         + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

--------------------------------------------------------------------------
-- A connection: the stream, the IRC Kit's reader, and what waits to go.
--------------------------------------------------------------------------

local S = {}
S.__index = S

local function anchors_of(n)
  if not n.config.certificate then return nil end

  local der = fs.read(n.config.certificate)

  return type(der) == "string" and { der } or nil
end

local function open_session(n)
  local c = n.config
  local stream, why = netstream.open{ host = c.host, port = c.port or 6697, tls = c.tls ~= false,
                                      name = c.tls_name, anchors = anchors_of(n) }

  if not stream then return nil, why end

  return setmetatable({ stream = stream, reader = irc.reader(), out = {}, pending = "",
                        heard = sys.ticks(), started = sys.ticks(), asked = nil,
                        flood = irc.flood(ticks_in(SEND_COST_S), ticks_in(SEND_AHEAD_S)) }, S)
end

-- A line to send, as the IRC Kit wrote it; `urgent` goes past the pacing
-- (PONG, and what registration needs).
function S:send(line, urgent)
  if not line then return end

  if not urgent then
    self.out[#self.out + 1] = { line }
    return
  end

  -- After the urgent lines already waiting, in the order they were given.
  local at = 1

  while self.out[at] and self.out[at][2] do at = at + 1 end

  table.insert(self.out, at, { line, true })
end

function S:fail(why)
  if self.broken then return end

  self.broken = why or "closed"
  pcall(function() self.stream:close() end)
  pcall(function() self.stream.conn:close() end)
end

-- What waits to go, as the pacing allows; what arrived, read. The messages
-- that arrived are returned for the network to act on. `only_send`: what
-- waits sent and nothing read - for a caller that would not act on what
-- came. A second step after the lines just read, to send what they asked
-- for, used to read too and drop what it read: a server that answered
-- fast lost its answer, and Chat's CAP ACK from a server on this machine
-- was never seen, so registration timed out (x86-irc-window, 3 December
-- 2026).
function S:step(only_send)
  if self.broken then return {} end

  local now = sys.ticks()

  while #self.out > 0 do
    local item = self.out[1]

    if not item[2] and self.flood:take(now) ~= 0 then break end

    table.remove(self.out, 1)
    self.pending = self.pending .. item[1]
  end

  if #self.pending > 0 then
    local n = self.stream:write(self.pending) or 0

    self.pending = self.pending:sub(n + 1)
  end

  self.stream:flush()

  if only_send then return {} end

  local got = {}

  for _ = 1, 64 do
    local bytes = self.stream:read()

    if not bytes or bytes == "" then break end

    self.heard = sys.ticks()

    local msgs, refused, why = self.reader:feed(bytes)

    if refused > 0 then print(("chatd: %d line(s) from the server refused: %s"):format(refused, why)) end

    for _, m in ipairs(msgs) do got[#got + 1] = m end
  end

  local over, why = self.stream:done()

  if over then self:fail(why or "the server closed the connection") end

  return got
end

--------------------------------------------------------------------------
-- A network: what the server says, acted on.
--------------------------------------------------------------------------

-- A command's parameters, the trailing nils left out: `JOIN #a` with no
-- key is two words, not three.
local function words(...)
  local t = table.pack(...)
  local last = t.n

  while last > 0 and t[last] == nil do last = last - 1 end

  return table.unpack(t, 1, last)
end

local function send(n, ...)
  local s = n.session

  if not s or s.broken then return nil, "not connected" end

  local line, why = irc.line(words(...))

  if not line then return nil, why end

  s:send(line)
  return true
end

local function send_now(n, ...)
  local s = n.session

  if not s or s.broken then return end

  s:send((irc.line(words(...))), true)
end

local function set_state(n, state, why)
  if n.state == state and n.why == why then return end

  n.state, n.why = state, why
  after_event()
end

local function service_of(n)
  return ("irc://%s:%d"):format(n.config.host, n.config.port or 6697)
end

local function password_of(n)
  local c = n.config

  if passwords[n.name] then return passwords[n.name] end

  if fs.irc_password and c.account then
    local p = fs.irc_password(service_of(n), c.account)

    if p then return p end
  end

  return nil
end

-- The server's own password (IRC's PASS), kept in the keyring under the
-- account name `*`, which no IRC account can have.
local SERVER_ACCOUNT = "*"

local function server_password_of(n)
  if passwords[n.name .. "\0server"] then return passwords[n.name .. "\0server"] end
  if fs.irc_password then return fs.irc_password(service_of(n), SERVER_ACCOUNT) end
  return nil
end

local function end_caps(n)
  if n.cap_ended then return end

  n.cap_ended = true
  send_now(n, "CAP", "END")
end

local function try_nick(n)
  local c = n.config
  local list = { c.nick }

  for _, x in ipairs(c.nicks or {}) do list[#list + 1] = x end

  n.nick_try = (n.nick_try or 0) + 1

  local nick = list[n.nick_try] or (c.nick .. tostring(n.nick_try))

  n.me = nick
  send_now(n, "NICK", nick)
end

local function register(n)
  local c = n.config

  n.caps, n.offered, n.cap_ended, n.nick_try, n.registered = {}, {}, false, 0, false
  -- A new connection is signed in to nothing yet: what the last one was
  -- said is not this one's (the window drew a lock that was not there).
  n.sasl_state, n.signed_in, n.account = nil, false, nil
  n.caps_asked = false
  n.batches = {}
  send_now(n, "CAP", "LS", "302")

  -- PASS comes before NICK and USER, or the server has already decided.
  if c.sign_in == "server" then
    local pass = server_password_of(n)

    if pass then send_now(n, "PASS", pass) end
  end

  try_nick(n)
  send_now(n, "USER", c.user or c.nick, "0", "*", c.realname or c.nick)
end

-- After CAP LS: ask for what is wanted and offered.
local function request_caps(n)
  local ask = {}

  for _, name in ipairs(WANT) do
    if n.offered[name] ~= nil then
      if name ~= "sasl" or (n.config.sign_in == "account" and n.config.account and password_of(n)) then
        ask[#ask + 1] = name
      end
    end
  end

  n.caps_asked = true
  n.asked_sasl = false

  for _, name in ipairs(ask) do
    if name == "sasl" then n.asked_sasl = true end
  end

  if #ask == 0 then end_caps(n) return end

  send_now(n, "CAP", "REQ", table.concat(ask, " "))
end

local function sasl_start(n)
  local offered = n.offered.sasl

  if type(offered) == "string" and not ("," .. offered .. ","):find(",PLAIN,", 1, true) then
    note(n, "the server offers no SASL PLAIN; not signing in")
    end_caps(n)
    return
  end

  n.sasl_state = "asked"
  send_now(n, "AUTHENTICATE", "PLAIN")
end

local function joined_list(n)
  local out = {}

  for _, key in ipairs(n.order) do
    local c = n.convs[key]

    if c.kind == "channel" and c.wanted then out[#out + 1] = c.name end
  end

  return out
end

-- The channels kept in the network's file, as joined and left.
local function keep_channels(n)
  n.config.channels = joined_list(n)
  fs.write(n.dir .. "/network", n.config)
end

local function welcome(n)
  n.registered = true
  n.retry_s = RETRY_FIRST_S
  set_state(n, "connected")
  note(n, "registered as " .. tostring(n.me))
  event(n, server_conv(n), "info", nil, "Connected as " .. tostring(n.me))

  for _, name in ipairs(n.config.channels or {}) do
    local c = conv_of(n, name, "channel")

    c.wanted = true
    send(n, "JOIN", name, c.key)
  end
end

local function person_key(n, nick) return fold(n, nick) end

-- A name from NAMES, its rank symbols taken off the front.
local function split_rank(n, word)
  local symbols = n.prefix_symbols or "@+"
  local i = 1

  while i <= #word and symbols:find(word:sub(i, i), 1, true) do i = i + 1 end

  return word:sub(i), word:sub(1, i - 1)
end

local function add_person(n, c, nick, ranks)
  c.people[person_key(n, nick)] = { nick = nick, ranks = ranks or "" }
end

local function drop_person(n, c, nick)
  c.people[person_key(n, nick)] = nil
end

local handlers = {}

handlers["PING"] = function(n, m)
  send_now(n, "PONG", m.params[1] or "")
end

handlers["PONG"] = function(n)
  if n.session then n.session.asked = nil end
end

handlers["CAP"] = function(n, m)
  local sub = (m.params[2] or ""):upper()

  if sub == "LS" then
    -- `CAP * LS * :...` says more lines follow.
    local more = m.params[3] == "*" and #m.params >= 4
    local list = m.params[#m.params] or ""

    for k, v in pairs(irc.caps(list)) do n.offered[k] = v end

    if not more and not n.registered then request_caps(n) end
  elseif sub == "ACK" then
    for k in pairs(irc.caps(m.params[#m.params] or "")) do
      if k:sub(1, 1) == "-" then n.caps[k:sub(2)] = nil else n.caps[k] = true end
    end

    if n.caps.sasl and not n.registered and not n.sasl_state then
      sasl_start(n)
    elseif not n.registered then
      end_caps(n)
    end
  elseif sub == "NAK" then
    -- None of them, then; registration goes on without.
    if not n.registered then end_caps(n) end
  elseif sub == "NEW" then
    for k, v in pairs(irc.caps(m.params[#m.params] or "")) do n.offered[k] = v end
  elseif sub == "DEL" then
    for k in pairs(irc.caps(m.params[#m.params] or "")) do n.offered[k], n.caps[k] = nil, nil end
  end
end

handlers["AUTHENTICATE"] = function(n, m)
  if n.sasl_state ~= "asked" or m.params[1] ~= "+" then return end

  local password = password_of(n)

  if not password then
    send_now(n, "AUTHENTICATE", "*")
    return
  end

  local lines, why = irc.sasl_plain(n.config.account, password)

  -- The password is not kept past the sign-in it was read for.
  password = nil

  if not lines then
    note(n, "SASL: " .. tostring(why))
    send_now(n, "AUTHENTICATE", "*")
    return
  end

  n.sasl_state = "sent"

  for _, l in ipairs(lines) do n.session:send(l, true) end
end

-- 900 logged in, 903 done; 902, 904, 905, 906, 907, 908 not.
handlers["900"] = function(n, m) n.account = m.params[3] end

handlers["903"] = function(n)
  n.sasl_state = "done"
  n.signed_in = true
  note(n, "signed in to account " .. tostring(n.account or n.config.account))
  end_caps(n)
end

local function sasl_failed(n, m)
  n.sasl_state = "failed"
  n.signed_in = false
  note(n, "SASL refused: " .. tostring(m.params[#m.params]))
  event(n, server_conv(n), "error", nil, "Not signed in: " .. tostring(m.params[#m.params]))
  end_caps(n)
end

for _, code in ipairs{ "902", "904", "905", "906", "907", "908" } do handlers[code] = sasl_failed end

handlers["001"] = function(n, m)
  n.me = m.params[1] or n.me
  welcome(n)
end

handlers["005"] = function(n, m)
  for i = 2, #m.params - 1 do
    local k, v, removed = irc.isupport(m.params[i])

    if k then
      n.isupport[k] = (not removed) and v or nil

      if k == "CASEMAPPING" then n.casemapping = v end
      if k == "CHANTYPES" then n.chantypes = v end
      if k == "NICKLEN" then n.nicklen = tonumber(v) end

      if k == "PREFIX" then
        local modes, symbols = irc.prefix(v)

        if modes then n.prefix_modes, n.prefix_symbols = modes, symbols end
      end
    end
  end
end

-- A nickname taken or refused, while registering: the next.
local function nick_refused(n, m)
  if n.registered then
    event(n, server_conv(n), "error", nil, m.params[#m.params] or "nickname refused")
    return
  end

  try_nick(n)
end

handlers["433"] = nick_refused
handlers["432"] = nick_refused

handlers["JOIN"] = function(n, m)
  local name = m.params[1]

  if not name then return end

  local c = conv_of(n, name, "channel")

  if fold(n, m.nick or "") == fold(n, n.me or "") then
    c.joined, c.wanted, c.people = true, true, {}
    keep_channels(n)

    -- What was said while this machine was away (C6).
    local since = n.caps["draft/chathistory"] and last_kept(n, c)

    if since then send(n, "CHATHISTORY", "AFTER", c.name, "timestamp=" .. iso_time(since), "100") end
  end

  add_person(n, c, m.nick)
  event(n, c, "join", m.nick, nil, { time = time_of(m) })
end

handlers["PART"] = function(n, m)
  local c = n.convs[fold(n, m.params[1] or "")]

  if not c then return end

  drop_person(n, c, m.nick)

  if fold(n, m.nick or "") == fold(n, n.me or "") then
    c.joined, c.people = false, {}
  end

  event(n, c, "part", m.nick, m.params[2], { time = time_of(m) })
end

handlers["KICK"] = function(n, m)
  local c = n.convs[fold(n, m.params[1] or "")]

  if not c then return end

  local who = m.params[2] or ""

  drop_person(n, c, who)

  if fold(n, who) == fold(n, n.me or "") then c.joined, c.people = false, {} end

  event(n, c, "kick", who, ("%s by %s"):format(m.params[3] or "", m.nick or "?"), { time = time_of(m) })
end

handlers["QUIT"] = function(n, m)
  local key = person_key(n, m.nick or "")

  for _, k in ipairs(n.order) do
    local c = n.convs[k]

    if c.people[key] then
      c.people[key] = nil
      event(n, c, "quit", m.nick, m.params[1], { time = time_of(m) })
    end
  end
end

handlers["NICK"] = function(n, m)
  local old, new = m.nick or "", m.params[1] or ""
  local key = person_key(n, old)

  if fold(n, old) == fold(n, n.me or "") then
    n.me = new
    event(n, server_conv(n), "nick", old, new)
  end

  for _, k in ipairs(n.order) do
    local c = n.convs[k]
    local p = c.people[key]

    if p then
      c.people[key] = nil
      add_person(n, c, new, p.ranks)
      event(n, c, "nick", old, new, { time = time_of(m) })
    end
  end
end

local function topic_of(n, c, text, by, at)
  c.topic, c.topic_by, c.topic_at = text, by, at
end

handlers["TOPIC"] = function(n, m)
  local c = conv_of(n, m.params[1] or "", "channel")

  topic_of(n, c, m.params[2] or "", m.nick, time_of(m) or now_epoch())
  event(n, c, "topic", m.nick, m.params[2], { time = time_of(m) })
end

handlers["331"] = function(n, m)
  local c = conv_of(n, m.params[2] or "", "channel")

  topic_of(n, c, "", nil, nil)
  after_event()
end

handlers["332"] = function(n, m)
  local c = conv_of(n, m.params[2] or "", "channel")

  c.topic = m.params[3] or ""
  after_event()
end

handlers["333"] = function(n, m)
  local c = conv_of(n, m.params[2] or "", "channel")

  c.topic_by = irc.source(m.params[3] or "")
  c.topic_at = tonumber(m.params[4])
  after_event()
end

-- Away, as the server says it took it: 306 set, 305 back. What the window's
-- Conversation menu marks.
handlers["305"] = function(n)
  n.away = nil
  after_event()
end

handlers["306"] = function(n)
  n.away = true
  after_event()
end

-- NAMES: `353 me = #chan :@ana +bo dan`, then 366 at the end.
handlers["353"] = function(n, m)
  local c = conv_of(n, m.params[3] or "", "channel")

  if not c.naming then c.naming, c.people = true, {} end

  for word in (m.params[4] or ""):gmatch("%S+") do
    local nick, ranks = split_rank(n, word)

    -- userhost-in-names is not asked for, but a server may send it anyway.
    nick = irc.source(nick)
    add_person(n, c, nick, ranks)
  end
end

handlers["366"] = function(n, m)
  local c = conv_of(n, m.params[2] or "", "channel")

  c.naming = nil
  after_event()
end

-- Ranks given and taken: `MODE #chan +ov ana dan`.
handlers["MODE"] = function(n, m)
  local target = m.params[1] or ""

  if not is_channel(n, target) then return end

  local c = n.convs[fold(n, target)]

  if not c then return end

  local modes, symbols = n.prefix_modes or "ov", n.prefix_symbols or "@+"
  local adding, arg = true, 3
  -- CHANMODES' first three kinds take a parameter (the third only when set).
  local a, b, cc = (n.isupport.CHANMODES or "beI,k,l,"):match("^([^,]*),([^,]*),([^,]*)")

  for ch in (m.params[2] or ""):gmatch(".") do
    if ch == "+" then
      adding = true
    elseif ch == "-" then
      adding = false
    else
      local at = modes:find(ch, 1, true)

      if at then
        local who = m.params[arg]
        local p = who and c.people[person_key(n, who)]

        arg = arg + 1

        if p then
          local sym = symbols:sub(at, at)

          p.ranks = p.ranks:gsub("%" .. sym, "")
          if adding then p.ranks = p.ranks .. sym end
        end
      elseif (a or ""):find(ch, 1, true) or (b or ""):find(ch, 1, true)
             or (adding and (cc or ""):find(ch, 1, true)) then
        arg = arg + 1              -- a mode with a parameter, not a rank
      end
    end
  end

  event(n, c, "mode", m.nick, table.concat(m.params, " ", 2), { time = time_of(m) })
end

handlers["AWAY"] = function(n, m)
  local key = person_key(n, m.nick or "")

  for _, k in ipairs(n.order) do
    local p = n.convs[k].people[key]

    if p then p.away = m.params[1] ~= nil or nil end
  end

  after_event()
end

-- A message or a notice: to a channel, to this person, or the server's.
local function said(n, m, kind)
  local target, text = m.params[1] or "", m.params[2] or ""
  local from = m.nick or m.source or ""
  local mine = fold(n, from) == fold(n, n.me or "")
  local where

  if m.source == nil or (not m.user and not m.host and from:find(".", 1, true)) then
    where = server_conv(n)                          -- the server's own
  elseif is_channel(n, target) then
    where = conv_of(n, target, "channel")
  elseif mine then
    where = conv_of(n, target, "private")           -- an echo of ours
  else
    where = conv_of(n, from, "private")
  end

  local cmd, arg = irc.ctcp(text)
  local batch = m.tags and m.tags.batch
  local replayed = batch ~= nil and n.batches ~= nil and n.batches[batch] == "chathistory"

  if cmd then
    if cmd == "ACTION" and kind == "message" then
      event(n, where, "action", from, arg, { time = time_of(m), mine = mine,
                                             replayed = replayed, no_banner = replayed })
    elseif cmd == "PING" and kind == "message" and not mine then
      -- Only PING is answered; nothing else says what this machine is.
      send(n, "NOTICE", from, "\1PING " .. arg .. "\1")
    end

    return
  end

  event(n, where, kind, from, text, { time = time_of(m), mine = mine,
                                      replayed = replayed, no_banner = replayed })
end

-- A batch opened and closed (IRCv3 batch): only chathistory's is told
-- apart, so its lines are kept as missed ones (C6).
handlers["BATCH"] = function(n, m)
  local ref = m.params[1] or ""
  local id = ref:sub(2)

  n.batches = n.batches or {}

  if ref:sub(1, 1) == "+" then
    n.batches[id] = m.params[2]

    if m.params[2] == "chathistory" then
      n.replayed, n.replay_of = 0, m.params[3]
    end
  elseif ref:sub(1, 1) == "-" then
    if n.batches[id] == "chathistory" then
      note(n, ("missed in %s, played back: %d"):format(tostring(n.replay_of or "?"), n.replayed or 0))
    end

    n.batches[id] = nil
  end
end

handlers["PRIVMSG"] = function(n, m) said(n, m, "message") end
handlers["NOTICE"] = function(n, m) said(n, m, "notice") end

handlers["ERROR"] = function(n, m)
  note(n, "the server said: " .. tostring(m.params[1]))
  if n.session then n.session:fail("the server said: " .. tostring(m.params[1])) end
end

-- What else the server says goes to its own conversation, in words.
local QUIET_NUMERICS = { ["002"] = true, ["003"] = true, ["004"] = true, ["005"] = true,
                         ["250"] = true, ["251"] = true, ["252"] = true, ["253"] = true,
                         ["254"] = true, ["255"] = true, ["265"] = true, ["266"] = true }

local function dispatch(n, m)
  local h = handlers[m.command]

  if h then
    h(n, m)
  elseif m.command:match("^%d%d%d$") and not QUIET_NUMERICS[m.command] then
    local text = table.concat(m.params, " ", 2)

    event(n, server_conv(n), m.command:sub(1, 1) == "4" and "error" or "info", nil, text)
  end
end

--------------------------------------------------------------------------
-- A network, from its first connection to its last.
--------------------------------------------------------------------------

local function pause(n, seconds)
  local until_ = sys.ticks() + ticks_in(seconds)

  while sys.ticks() < until_ and not n.wake do coroutine.yield() end

  n.wake = false
end

local function run_network(n)
  n.retry_s = n.retry_s or RETRY_FIRST_S

  while not n.stopped do
    set_state(n, "connecting")
    note(n, ("connecting to %s:%d%s"):format(n.config.host, n.config.port or 6697,
                                             n.config.tls == false and ", without TLS" or ""))

    local s, why = open_session(n)

    -- A sign-in asked for before this connection began is this
    -- connection's: it reads the password as it registers. Left set, it
    -- ended the new connection on its first pass, before a byte had gone,
    -- and the pause after that one was the doubled one.
    n.reconnect = false

    if s then
      n.session = s
      for _, c in pairs(n.convs) do c.joined = false end
      register(n)

      while not s.broken and not n.stopped do
        local quiet = sys.ticks() - s.heard

        if not n.registered and sys.ticks() - s.started > ticks_in(REGISTER_S) then
          s:fail("registration did not finish in " .. REGISTER_S .. " seconds")
        elseif quiet > ticks_in(QUIET_GIVE_UP_S) then
          s:fail(("nothing from the server for %d seconds"):format(QUIET_GIVE_UP_S))
        elseif quiet > ticks_in(QUIET_ASK_S) and not s.asked and n.registered then
          s.asked = sys.ticks()
          send_now(n, "PING", "chatd")
        end

        if n.reconnect then
          n.reconnect = false
          send_now(n, "QUIT", "Reconnecting")
          s:step(true)
          s:fail("signing in again")
        end

        coroutine.yield()
      end

      why = s.broken
      n.session = nil
    end

    if n.stopped then break end

    note(n, "connection lost: " .. tostring(why))
    set_state(n, "reconnecting", tostring(why))
    event(n, server_conv(n), "error", nil, "Disconnected: " .. tostring(why))

    if n.registered or n.fresh then
      n.retry_s = RETRY_FIRST_S
      n.registered, n.fresh = false, false
    end

    -- Signing in again is this machine's own doing: straight back, whether
    -- or not the connection it ended had finished registering.
    if why == "signing in again" then n.retry_s = 0 end

    pause(n, n.retry_s)
    n.retry_s = math.min(math.max(n.retry_s * 2, RETRY_FIRST_S), RETRY_MOST_S)
  end

  set_state(n, "disconnected")
end

--------------------------------------------------------------------------
-- The networks, from /Home/Chat.
--------------------------------------------------------------------------

local function str(v, most)
  if type(v) ~= "string" or v == "" or #v > (most or 255) then return nil end
  if v:find("[%z\r\n]") then return nil end
  return v
end

-- A network's table, checked field by field: only what is known, and of
-- the right type.
local function clean(t)
  if type(t) ~= "table" then return nil, "a network is a table" end

  local c = { name = str(t.name, 64), host = str(t.host), nick = str(t.nick, 64),
              user = str(t.user, 64), realname = str(t.realname), account = str(t.account, 128),
              certificate = str(t.certificate), tls_name = str(t.tls_name),
              port = math.tointeger(t.port) or 6697, tls = t.tls ~= false,
              sign_in = (t.sign_in == "none" or t.sign_in == "server") and t.sign_in
                        or (t.account and "account" or "none"),
              at_login = t.at_login == true,
              nicks = {}, channels = {} }

  if not c.name or c.name:find("/", 1, true) or c.name:sub(1, 1) == "." then
    return nil, "a network needs a name, with no / in it"
  end

  if not c.host then return nil, "a network needs a host" end
  if not c.nick or c.nick:find(" ", 1, true) then return nil, "a network needs a nickname" end
  if c.port < 1 or c.port > 65535 then return nil, "a port is 1 to 65535" end

  for _, x in ipairs(type(t.nicks) == "table" and t.nicks or {}) do
    if str(x, 64) and not x:find(" ", 1, true) then c.nicks[#c.nicks + 1] = x end
  end

  for _, x in ipairs(type(t.channels) == "table" and t.channels or {}) do
    if str(x, 200) and not x:find("[ ,\7]") then c.channels[#c.channels + 1] = x end
  end

  return c
end

local function start_network(config)
  local n = { name = config.name, config = config, dir = HOME .. "/" .. config.name,
              convs = {}, order = {}, isupport = {}, state = "waiting", fresh = true }

  n.co = coroutine.create(function() return run_network(n) end)
  server_conv(n)

  for _, ch in ipairs(config.channels) do conv_of(n, ch, "channel").wanted = true end

  return n
end

local function network_named(name)
  return name and by_name[irc.fold(tostring(name), "ascii")] or nil
end

local function add_network(n)
  local old = network_named(n.name)

  if old then
    old.stopped = true
    if old.session then old.session:fail("replaced") end

    for i, x in ipairs(networks) do
      if x == old then networks[i] = n end
    end
  else
    networks[#networks + 1] = n
  end

  by_name[irc.fold(n.name, "ascii")] = n
end

files.make_folder(HOME)

--
-- **Started at login** (`chatd login`, by the window manager, when a
-- network says `at_login`): only those connect; the rest wait, `dormant`,
-- until a window watches (`docs/irc.html`'s "Connect when Kosmos starts").
--
local at_login = tostring(args or ""):match("^%s*login%s*$") ~= nil

for _, name in ipairs(fs.list(HOME) or {}) do
  local config, why = clean(fs.read(HOME .. "/" .. name .. "/network"))

  if config then
    local n = start_network(config)

    if at_login and not config.at_login then n.stopped, n.dormant = true, true end
    add_network(n)
  elseif fs.getattr(HOME .. "/" .. name .. "/network") then
    print("chatd: " .. name .. ": not a network: " .. tostring(why))
  end
end

if #networks == 0 then print("chatd: no networks in " .. HOME .. " yet") end

--------------------------------------------------------------------------
-- What a window asks.
--------------------------------------------------------------------------

local function conv_by_target(n, target)
  return target and n.convs[fold(n, tostring(target))] or nil
end

-- Roughly what a table costs as a message: its strings and a few bytes a field.
local function cost(v)
  if type(v) == "string" then return #v + 4 end
  if type(v) ~= "table" then return 8 end

  local c = 4

  for k, x in pairs(v) do c = c + cost(k) + cost(x) end

  return c
end

local function status()
  local out, budget, more = {}, REPLY_BUDGET, false

  for _, n in ipairs(networks) do
    local convs = {}
    local entry = { name = n.name, state = n.state, why = n.why, nick = n.me,
                    signed_in = n.signed_in or nil, convs = convs, away = n.away or nil,
                    account = n.config.account,
                    plain = (n.config.tls == false) or nil }

    budget = budget - cost(entry)

    for _, key in ipairs(n.order) do
      local c = n.convs[key]
      local row = { id = c.id, name = c.name, kind = c.kind, unread = c.unread,
                    mentions = c.mentions, joined = c.joined or nil,
                    topic = c.topic and c.topic:sub(1, 200) or nil,
                    topic_by = c.topic_by, topic_at = c.topic_at }

      budget = budget - cost(row)
      if budget < 0 then more = true break end

      convs[#convs + 1] = row
    end

    out[#out + 1] = entry
    if budget < 0 then break end
  end

  return { ok = true, networks = out, newest = seq, more = more or nil }
end

local function since(after)
  local out, budget = {}, REPLY_BUDGET
  local more = false

  for _, ev in ipairs(events) do
    if ev.seq > after then
      local c = cost(ev)

      if #out > 0 and budget - c < 0 then more = true break end

      budget = budget - c
      out[#out + 1] = ev
    end
  end

  return { ok = true, events = out, newest = seq, oldest = events[1] and events[1].seq or seq + 1,
           more = more or nil }
end

local function people(n, c, from)
  local list = {}

  for _, p in pairs(c.people) do list[#list + 1] = p end

  -- By rank - the first symbol in PREFIX first - and then by name.
  local symbols = n.prefix_symbols or "@+"

  local function rank(p)
    local best = #symbols + 1

    for i = 1, #p.ranks do
      local at = symbols:find(p.ranks:sub(i, i), 1, true)

      if at and at < best then best = at end
    end

    return best
  end

  table.sort(list, function(x, y)
    local rx, ry = rank(x), rank(y)

    if rx ~= ry then return rx < ry end
    return fold(n, x.nick) < fold(n, y.nick)
  end)

  local out, budget, i = {}, REPLY_BUDGET, (from or 1)

  while list[i] and budget > 0 do
    local p = list[i]
    local row = { p.nick, p.ranks ~= "" and p.ranks:sub(1, 1) or nil, p.away and true or nil }

    budget = budget - cost(row)
    out[#out + 1] = row
    i = i + 1
  end

  return { ok = true, people = out, total = #list, next = list[i] and i or nil }
end

-- A line typed: a message to `target`, or a command.
local function input(n, target, text)
  if type(text) ~= "string" or text == "" then return { ok = false, why = "nothing to send" } end

  local c = conv_by_target(n, target)
  local cmd, rest = text:match("^/(%S+)%s*(.*)$")

  if text:sub(1, 2) == "//" then cmd, text = nil, text:sub(2) end

  local function say(to, words, action)
    if not to or to == "" then return { ok = false, why = "nowhere to send it" } end

    -- The prefix the server will put in front, at its longest: this
    -- nickname, a ten-byte user and a 63-byte host.
    local lines, why = irc.say(to, words, { action = action, nicklen = n.nicklen,
                                            source = n.me and (n.me .. "!" .. ("u"):rep(10)
                                                               .. "@" .. ("h"):rep(63)) or nil })

    if not lines then return { ok = false, why = why } end

    for _, l in ipairs(lines) do n.session:send(l) end

    -- With echo-message, the server's copy is what is kept; without it,
    -- what was sent is kept now.
    if not n.caps["echo-message"] then
      local where = conv_of(n, to)

      for line in words:gmatch("[^\r\n]+") do
        event(n, where, action and "action" or "message", n.me, line, { mine = true })
      end
    end

    return { ok = true, echo = n.caps["echo-message"] or nil, lines = #lines }
  end

  if not n.session or n.session.broken or not n.registered then
    return { ok = false, why = "not connected to " .. n.name }
  end

  -- Where a message goes: the conversation, or a person a window has just
  -- opened one with, who has none here yet. Never the server's.
  local here

  if c then
    here = c.kind ~= "server" and c.name or nil
  elseif type(target) == "string" and target ~= "" and not target:find("[ ,\r\n%z]") then
    here = target
  end

  if not cmd then return say(here, text) end

  cmd = cmd:lower()

  if cmd == "me" then
    return say(here, rest, true)
  elseif cmd == "msg" then
    local to, words = rest:match("^(%S+)%s+(.+)$")

    if not to then return { ok = false, why = "/msg needs a name and the text" } end

    return say(to, words)
  elseif cmd == "join" then
    local ch, key = rest:match("^(%S+)%s*(%S*)")

    if not ch then return { ok = false, why = "/join needs a channel" } end

    local jc = conv_of(n, ch, "channel")

    jc.wanted, jc.key = true, key ~= "" and key or nil
    send(n, "JOIN", ch, jc.key)
    return { ok = true }
  elseif cmd == "part" then
    local ch, why = rest:match("^(%S+)%s*(.*)$")

    if not ch or not is_channel(n, ch) then ch, why = c and c.name, rest end
    if not ch then return { ok = false, why = "/part needs a channel" } end

    local pc = conv_by_target(n, ch)

    if pc then pc.wanted = false end

    send(n, "PART", ch, why ~= "" and why or nil)
    keep_channels(n)
    return { ok = true }
  elseif cmd == "nick" then
    if rest == "" or rest:find(" ", 1, true) then return { ok = false, why = "/nick needs one name" } end

    send(n, "NICK", rest)
    return { ok = true }
  elseif cmd == "topic" then
    if not c or c.kind ~= "channel" then return { ok = false, why = "/topic is for a channel" } end

    if rest == "" then send(n, "TOPIC", c.name) else send(n, "TOPIC", c.name, rest) end

    return { ok = true }
  elseif cmd == "away" then
    if rest == "" then send(n, "AWAY") else send(n, "AWAY", rest) end

    return { ok = true }
  elseif cmd == "quit" then
    n.stopped = true
    send_now(n, "QUIT", rest ~= "" and rest or "Leaving")
    n.session:step(true)
    n.session:fail("quit")
    return { ok = true }
  end

  -- Any other: sent as it is, so every network's own commands work. The
  -- line is the IRC Kit's to check: one line, a command it can read.
  local raw = cmd:upper() .. (rest ~= "" and (" " .. rest) or "")

  if raw:find("[\r\n%z]") then return { ok = false, why = "one line at a time" } end

  local m = irc.parse(raw)

  if not m then return { ok = false, why = "not a command a server can read" } end

  n.session:send(raw .. "\r\n")
  return { ok = true }
end

local control = sys.endpoint()

fs.send("/Running", { type = "register", name = "chatd" }, control)

local function answer_one(req, who, cap)
  local t = type(req) == "table" and req.type
  local n = type(req) == "table" and network_named(req.network)

  if t == "status" then return status() end
  if t == "since" then return since(math.tointeger(req.after) or 0) end

  if t == "watch" then
    local code = math.tointeger(req.code)

    if not cap or cap < 0 or not code then
      return { ok = false, why = "a watch is a code and an endpoint passed with it" }
    end

    watchers[cap] = { code = code, last = 0 }

    -- A window is open: what waited for one connects now.
    for _, x in ipairs(networks) do
      if x.dormant then
        x.dormant, x.stopped, x.wake = nil, false, true
        x.co = coroutine.create(function() return run_network(x) end)
      end
    end

    return { ok = true, newest = seq }
  end

  if t == "unwatch" then
    local code = math.tointeger(req.code)

    for c, w in pairs(watchers) do
      if w.code == code then watchers[c] = nil pcall(sys.release, c) end
    end

    return { ok = true }
  end

  if t == "add" then
    local config, why = clean(req.network)

    if not config then return { ok = false, why = why } end

    files.make_folder(HOME .. "/" .. config.name)

    local ok, wwhy = fs.write(HOME .. "/" .. config.name .. "/network", config)

    if not ok then return { ok = false, why = tostring(wwhy) } end

    add_network(start_network(config))
    note(network_named(config.name), "added")
    after_event()
    return { ok = true }
  end

  if t == "looking" then
    local c = n and conv_by_target(n, req.target)

    looking = c and { net = n, key = fold(n, c.name), at = sys.ticks() } or nil
    return { ok = true }
  end

  if not n then return { ok = false, why = "no such network: " .. tostring(req and req.network) } end

  if t == "people" then
    local c = conv_by_target(n, req.channel)

    if not c then return { ok = false, why = "no such channel" } end

    return people(n, c, math.tointeger(req.from))
  elseif t == "input" then
    return input(n, req.target, req.text)
  elseif t == "join" then
    return input(n, nil, "/join " .. tostring(req.channel or "") .. " " .. tostring(req.key or ""))
  elseif t == "part" then
    return input(n, req.channel, "/part " .. tostring(req.channel or ""))
  elseif t == "read" then
    local c = conv_by_target(n, req.target)

    if c then c.unread, c.mentions = 0, 0 end

    return { ok = true }
  elseif t == "password" then
    if type(req.secret) ~= "string" or req.secret == "" or #req.secret > 300 then
      return { ok = false, why = "a password is a string of up to 300 bytes" }
    end

    -- The server's password (PASS): the keyring's under `*`, and the
    -- connection made again so it goes before the nickname.
    if req.server then
      local kept, why = false, nil

      if fs.irc_password_keep then
        local entry

        entry, why = fs.irc_password_keep(service_of(n), SERVER_ACCOUNT, req.secret,
                                          "IRC server: " .. n.name)
        kept = entry ~= nil
      end

      passwords[n.name .. "\0server"] = (not kept) and req.secret or nil
      if not kept then
        note(n, "the server's password kept in memory until chatd ends, not in the keyring: "
                .. tostring(why or "this chatd was not handed the irc door"))
      end

      if n.session and not n.session.broken then n.reconnect = true else n.wake = true end
      return { ok = true, keyring = kept or nil }
    end

    -- The account it signs in to: named with it, or the one the network
    -- has, or the nickname.
    local account = str(req.account, 128)

    if account and account:find("[%s%z]") then account = nil end

    if account and account ~= n.config.account then
      n.config.account = account
      fs.write(n.dir .. "/network", n.config)
    elseif not n.config.account then
      n.config.account = n.config.nick
      fs.write(n.dir .. "/network", n.config)
    end

    local kept, why = false, nil

    if fs.irc_password_keep then
      local entry

      entry, why = fs.irc_password_keep(service_of(n), n.config.account, req.secret,
                                        "IRC: " .. n.name)
      kept = entry ~= nil
    end

    if kept then
      passwords[n.name] = nil
    else
      passwords[n.name] = req.secret
      note(n, "a password kept in memory until chatd ends, not in the keyring: "
              .. tostring(why or "this chatd was not handed the irc door"))
    end

    -- Signed in with it: now, on the connection there is when it has
    -- already asked for its capabilities without SASL; otherwise the
    -- connection being made reads it as it registers, and only needs
    -- waking from a pause.
    if not n.signed_in then
      if n.session and not n.session.broken then
        if n.caps_asked and not n.asked_sasl then n.reconnect = true end
      else
        -- Waking a pause; set while connected, it would cut short the
        -- pause after the next real drop.
        n.wake = true
      end
    end

    return { ok = true, keyring = kept or nil }
  elseif t == "forget" then
    passwords[n.name] = nil

    local done, why = false, nil

    if fs.irc_password_forget and n.config.account then
      done, why = fs.irc_password_forget(service_of(n), n.config.account)
    end

    return { ok = true, keyring = done or nil, why = (not done) and why or nil }
  elseif t == "remove" then
    n.stopped, n.wake = true, true

    if n.session and not n.session.broken then
      send_now(n, "QUIT", "Leaving")
      n.session:step(true)
      n.session:fail("removed")
    end

    for i, x in ipairs(networks) do
      if x == n then table.remove(networks, i) break end
    end

    by_name[irc.fold(n.name, "ascii")] = nil
    if looking and looking.net == n then looking = nil end

    -- The settings go; what was said stays, in its files.
    files.remove(n.dir .. "/network")
    note(n, "removed")
    after_event()
    return { ok = true }
  elseif t == "connect" then
    if n.stopped then
      n.stopped = false
      n.co = coroutine.create(function() return run_network(n) end)
    end

    n.wake = true
    return { ok = true }
  elseif t == "disconnect" then
    n.stopped, n.wake = true, true

    if n.session and not n.session.broken then
      send_now(n, "QUIT", "Leaving")
      n.session:step(true)
      n.session:fail("disconnected")
    end

    return { ok = true }
  end

  return { ok = false, why = "chatd does not know " .. tostring(t) }
end

local asked = 0

local function answer()
  while true do
    local req, who, cap = sys.receive(control, true)

    if not req then return end

    if type(req) == "table" and req.pulse then goto next end

    asked = sys.ticks()

    do
      local ok, reply = pcall(answer_one, req, who, cap)

      if not ok then
        print("chatd: a request failed: " .. tostring(reply))
        reply = { ok = false, why = "chatd failed on that: " .. tostring(reply) }
      end

      pcall(sys.reply, who, reply)
    end

    ::next::
  end
end

-- Every watcher told what the newest event is - at most once each 50 ms.
local function tell()
  if not pulse_due then return end

  local now = sys.ticks()
  local waiting = false

  for cap, w in pairs(watchers) do
    if now - w.last >= ticks_in(PULSE_S) then
      local ok, why = sys.pulse(cap, w.code, seq)

      w.last = now

      if not ok and tostring(why):find("no such capability", 1, true) then
        watchers[cap] = nil
        pcall(sys.release, cap)
      end
    else
      waiting = true
    end
  end

  pulse_due = waiting
end

print(("chatd: %d network(s) in %s"):format(#networks, HOME))

while true do
  local conns = {}

  for _, n in ipairs(networks) do
    local s = n.session

    if s and not s.broken then
      local msgs = s:step()

      for _, m in ipairs(msgs) do
        local ok, err = pcall(dispatch, n, m)

        if not ok then note(n, ("a %s from the server was not taken: %s"):format(m.command, tostring(err))) end
      end

      s:step(true)         -- what the lines just read asked to send, sent
      if not s.broken then conns[#conns + 1] = s.stream.conn end
    end

    if n.co and coroutine.status(n.co) ~= "dead" then
      local ok, err = coroutine.resume(n.co)

      if not ok then
        note(n, "stopped on an error: " .. tostring(err))
        if n.session then n.session:fail("stopped") end
        n.session = nil
        n.co = coroutine.create(function()
          pause(n, RETRY_FIRST_S)
          return run_network(n)
        end)
      end
    end
  end

  if sys.ticks() - last_flush >= ticks_in(FLUSH_S) then flush_history() end

  tell()
  answer()

  -- A window that asked lately is answered within a fiftieth of a second;
  -- otherwise a tenth, or the moment a connection has news.
  local tick = math.max(1, (sys.ticks() - asked < ticks_in(30)) and hz // 50 or hz // 10)

  if pulse_due then tick = math.max(1, hz // 50) end

  if #conns > 0 then
    fs.poll("/Network", conns, {}, nil, tick)
  else
    sys.sleep(tick)
  end
end
