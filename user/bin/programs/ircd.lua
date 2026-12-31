-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network
-- kosmos: folders Preferences/machine read, Preferences/servers read
-- ircd: a chat server on this machine (`docs/irc.md`, *A server on a
-- Kosmos machine*).
--
--   ircd            on port 6697
--   ircd 7000       on that one
--
-- It speaks IRC over TLS, to Chat and to any other IRC application: rooms,
-- private messages, and the last lines of each room for whoever was away.
--
-- Its settings are the `chat` part of the Servers window's file, read again
-- at each connection:
--
--   network    the network's name, this machine's unless set
--   join       "network"   anyone the firewall lets reach it
--              "password"  anyone with the password. This is the default, so
--                          a server with no password yet lets nobody in
--              "people"    only the people listed
--   password   { salt =, hash = }
--   people     { { name =, salt =, hash =, operator = true }, ... }
--   channels   { { name =, topic =, operators = { name, ... } }, ... },
--              which always exist
--
-- A password is kept as its slow hash (`crypto.stretch`) and never printed.
-- The log says who connected and who left, and nothing they said. Lines are
-- kept in memory only.

local irc = use("/Kosmos/Kits/irc")
local tls = use("/Kosmos/Kits/tls")
local crypto = use("/Kosmos/Kits/crypto")
local compress = use("/Kosmos/Kits/compress")
local netstream = use("/Kosmos/Libraries/netstream.lua")
local machinename = use("/Kosmos/Libraries/machinename.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")

local NICK_MOST, ROOM_MOST, TOPIC_MOST = 30, 50, 300
local HISTORY_MOST = 200            -- lines kept a room
local REPLAY_MOST = 100             -- lines one CHATHISTORY answers
local LINE_MOST = 512               -- IRC's own, CR LF counted
local OUT_MOST = 1024 * 1024        -- bytes waiting for one person
local ROOMS_EACH = 50               -- rooms one person is in
local EACH_ADDRESS = 20             -- connections from one address
local EMPTY_MOST = 200              -- empty rooms whose lines are kept
local REGISTER_S = 60               -- to say who they are
local QUIET_S, GIVE_UP_S = 120, 60  -- before a PING, and after it
local TRIES, SHUT_S = 5, 60         -- wrong passwords an address, and the wait
local LINE_COST_S, LINE_AHEAD_S = 0.5, 10

local OFFERED = { "multi-prefix", "server-time", "echo-message", "away-notify", "cap-notify",
                  "batch", "draft/chathistory", "extended-join", "invite-notify" }

local port = tonumber(tostring(args or ""):match("%d+")) or 6697

local net = use("/Kosmos/Libraries/netprogram.lua").open{
  name = "ircd", port = port, wait = true, named = true,
}

if not net then return end

local counter_hz = netstream.counter()
local tick_hz = (sys.info() or {}).tick_hz or 250
local function ticks_in(s) return math.floor(s * counter_hz) end

-- The time in milliseconds since 1970, from the clock once and the counter after.
local epoch0, ticks0 = (fs.read("/Devices/clock") or {}).epoch or 0, sys.ticks()

local function now_ms() return epoch0 * 1000 + (sys.ticks() - ticks0) * 1000 // counter_hz end

local function stamp(ms)
  return clock.iso(ms // 1000, ms % 1000)
end

local function hex(bytes) return (bytes:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end
local function unhex(s) return (s:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)) end

--------------------------------------------------------------------------
-- The settings, and this server's key.
--------------------------------------------------------------------------

local function settings()
  local all = prefs.read("servers")
  local s = type(all) == "table" and type(all.chat) == "table" and all.chat or {}

  return { network = tostring(s.network or machinename.get()):gsub("[^%w%-%.]", "-"),
           join = s.join or "password", password = s.password,
           people = type(s.people) == "table" and s.people or {},
           channels = type(s.channels) == "table" and s.channels or {} }
end

local conf = settings()

-- The key and the certificate made the first time, and kept: Chat remembers
-- the certificate and refuses another.
local function identity()
  local kept = prefs.read("ircd/identity")

  if type(kept) == "table" and type(kept.key) == "string" and type(kept.cert) == "string" then
    return unhex(kept.key), unhex(kept.cert)
  end

  local key, cert = tls.make(machinename.get():sub(1, 64))

  if not key then return nil, cert end

  local ok, why = prefs.write("ircd/identity", { key = hex(key), cert = hex(cert) })

  if not ok then net:note("the key could not be kept: " .. tostring(why)) end

  return key, cert
end

local key, cert = identity()

if not key then
  net:note("no certificate: " .. tostring(cert))
  return
end

local fingerprint = crypto.sha256(cert)
local SERVER = conf.network .. ".kosmos"
local cloak = crypto.random(16)     -- what hides an address in a person's mask

print(("ircd: on port %d, at %s, certificate SHA256:%s"):format(port, net:address(), fingerprint))

--------------------------------------------------------------------------
-- People, rooms, and the lines sent to them.
--------------------------------------------------------------------------

local people = {}                   -- every connection, in the order they came
local nicks = {}                    -- folded nickname -> connection
local rooms = {}                    -- folded name -> room
local wrong = {}                    -- address -> { count, until }: wrong passwords
local batches = 0

local fold = irc.fold

local function mask(p) return ("%s!%s@%s"):format(p.nick, p.user, p.host) end

local function leaves(p, why) p.leaving = p.leaving or why end

local function put(p, bytes)
  if p.leaving then return end

  p.out[#p.out + 1] = bytes
  p.waiting = p.waiting + #bytes

  if p.waiting > OUT_MOST then leaves(p, "Too far behind") end
end

-- A line from `source`, its last parameter cut at a whole character if the
-- line would be longer than IRC allows.
local function line(source, command, ...)
  local params = { ... }
  local text = irc.line(command, ...)
  local room = LINE_MOST - #source - 2

  if not text or #text > room then
    local last = tostring(params[#params] or "")
    local over = #command + 4

    for _, v in ipairs(params) do over = over + #v + 1 end

    last = last:sub(1, math.max(0, #last - math.max(0, over - room)))
    while #last > 0 and not utf8.len(last) do last = last:sub(1, -2) end

    params[#params] = last
    text = irc.line(command, table.unpack(params))
  end

  return text and (":" .. source .. " " .. text)
end

-- `text` with the tags this person asked for.
local function tagged(p, text, at, batch)
  local tags = {}

  if batch and p.caps.batch then tags[#tags + 1] = "batch=" .. batch end
  if p.caps["server-time"] then tags[#tags + 1] = "time=" .. stamp(at or now_ms()) end

  return #tags > 0 and "@" .. table.concat(tags, ";") .. " " .. text or text
end

local function say(p, source, command, ...)
  local text = line(source, command, ...)

  if text then put(p, tagged(p, text)) end
end

local function num(p, code, ...) say(p, SERVER, code, p.nick or "*", ...) end

local function fail(p, command, code, ...) say(p, SERVER, "FAIL", command, code, ...) end

-- Everyone who shares a room with `p`, `p` left out.
local function around(p)
  local found = {}

  for _, r in pairs(p.rooms) do
    for m in pairs(r.members) do
      if m ~= p then found[m] = true end
    end
  end

  return pairs(found)
end

local function to_room(r, except, source, command, ...)
  local text = line(source, command, ...)

  if not text then return end

  for m in pairs(r.members) do
    if m ~= except then put(m, tagged(m, text)) end
  end
end

-- The marks before `m`'s name in a room, as `p` asked to see them.
local function rank(p, r, m)
  local is = r.members[m]

  if not is then return "" end
  if p.caps["multi-prefix"] then return (is.o and "@" or "") .. (is.v and "+" or "") end

  return is.o and "@" or is.v and "+" or ""
end

local function listed(name)
  for _, who in ipairs(conf.people) do
    if type(who) == "table" and type(who.name) == "string" and fold(who.name) == fold(name) then
      return who
    end
  end
end

-- Whether `p` may run room `r` by the settings: an operator of the server,
-- or one the room's page names.
local function runs(p, r)
  if not p.account then return false end
  if (listed(p.account) or {}).operator then return true end

  for _, name in ipairs(r.operators or {}) do
    if fold(tostring(name)) == fold(p.account) then return true end
  end

  return false
end

local function room_new(name)
  return { name = name, members = {}, count = 0, history = {}, invited = {}, topic = "",
           made = now_ms() // 1000, modes = { n = true, t = true } }
end

-- The rooms the settings name, made or brought up to date.
local function fixed_rooms()
  local named = {}

  for _, c in ipairs(conf.channels) do
    local name = type(c) == "table" and tostring(c.name or "") or ""

    if name:match("^#[^ ,\a:]+$") and #name <= ROOM_MOST then
      local r = rooms[fold(name)] or room_new(name)

      if r.topic == "" and type(c.topic) == "string" then r.topic = c.topic:sub(1, TOPIC_MOST) end
      r.operators = type(c.operators) == "table" and c.operators or {}
      rooms[fold(name)], named[r] = r, true
    end
  end

  for _, r in pairs(rooms) do r.fixed = named[r] or nil end
end

fixed_rooms()

-- This server's name on the network, for Chat's *On this network*.
local announced = nil

local function announce()
  if announced == conf.network then return end

  local mdns = use("/Kosmos/Libraries/mdns.lua")

  if announced then mdns.unpublish("_irc._tcp", announced) end

  local ok, why = mdns.publish("_irc._tcp", conf.network:sub(1, 63), port)

  if not ok then net:note("not announced on the network: " .. tostring(why)) end
  announced = conf.network
end

-- Somebody out of a room. An empty room keeps its lines for whoever comes
-- back, unless it was closed to strangers: then it ends with its last member.
local function out_of(p, r)
  if not r.members[p] then return end

  r.members[p] = nil
  r.count = r.count - 1
  p.rooms[fold(r.name)] = nil

  if r.count > 0 or r.fixed then return end

  if r.modes.i or r.keyword or #r.history == 0 then
    rooms[fold(r.name)] = nil
    return
  end

  r.empty_at = sys.ticks()

  -- The room empty the longest makes way when there are too many.
  local empty, oldest = 0, r

  for _, other in pairs(rooms) do
    if other.count == 0 and not other.fixed then
      empty = empty + 1
      if other.empty_at < oldest.empty_at then oldest = other end
    end
  end

  if empty > EMPTY_MOST then rooms[fold(oldest.name)] = nil end
end

local function keep(r, source, command, text)
  local h = r.history

  h[#h + 1] = { at = now_ms(), source = source, command = command, text = text }
  if #h > HISTORY_MOST then table.remove(h, 1) end
end

local function publish()
  local list, open, inside = {}, 0, {}

  for _, p in ipairs(people) do
    if p.registered then
      list[#list + 1] = { from = ipv4.text(p.from), nick = p.nick, account = p.account,
                          since = p.since }
    end
  end

  for _, r in pairs(rooms) do
    if r.count > 0 or r.fixed then open = open + 1 end
    if r.fixed then inside[r.name] = r.count end
  end

  net:publish{ people = list, rooms = open, inside = inside, port = port, fingerprint = fingerprint, network = conf.network }
end

--------------------------------------------------------------------------
-- Joining: a name, and the password where one is asked.
--------------------------------------------------------------------------

local function shut_out(p)
  local w = wrong[p.address]

  return w and w.count >= TRIES and sys.ticks() < w.till
end

-- Whether `given` is the password `kept` was made from. An address that was
-- wrong too often is refused for a while without looking.
local function password_right(p, kept, given)
  if shut_out(p) then return false end

  local salt = type(kept) == "table" and type(kept.salt) == "string" and kept.salt or ("00"):rep(16)
  local hash = crypto.stretch(given, unhex(salt))

  if type(kept) == "table" and hash and hash == kept.hash then
    wrong[p.address] = nil
    return true
  end

  local w = wrong[p.address]

  if not w or sys.ticks() >= w.till then w = { count = 0 } end
  w.count, w.till = w.count + 1, sys.ticks() + ticks_in(SHUT_S)
  wrong[p.address] = w
  return false
end

local function refuse(p, why)
  num(p, "464", why)
  net:note(p.address .. "  refused: " .. why)
  leaves(p, why)
end

local function names(p, r)
  local row, size = {}, 0

  for m in pairs(r.members) do
    local one = rank(p, r, m) .. m.nick

    if size + #one > 380 then
      num(p, "353", "=", r.name, table.concat(row, " "))
      row, size = {}, 0
    end

    row[#row + 1], size = one, size + #one + 1
  end

  if #row > 0 then num(p, "353", "=", r.name, table.concat(row, " ")) end
  num(p, "366", r.name, "End of /NAMES list.")
end

local function welcome(p)
  if p.registered or p.leaving or not (p.nick and p.user) or p.negotiating then return end

  if conf.join == "password" and not p.account
     and not (p.pass and password_right(p, conf.password, p.pass)) then
    refuse(p, p.pass and "That is not this server's password" or "This server asks for a password")
    return
  end

  if conf.join == "people" and not p.account then
    refuse(p, "Only the people this server lists may join: sign in with your name and password")
    return
  end

  p.pass, p.registered, p.since = nil, true, now_ms() // 1000

  num(p, "001", ("Welcome to %s, %s"):format(conf.network, p.nick))
  num(p, "002", ("Your host is %s, a Kosmos computer"):format(SERVER))
  num(p, "003", "This server keeps no messages on its disk")
  num(p, "004", SERVER, "ircd", "i", "iklmnotv")
  num(p, "005", "CASEMAPPING=rfc1459", "CHANTYPES=#", "PREFIX=(ov)@+", "CHANMODES=,k,l,imnt",
      "NICKLEN=" .. NICK_MOST, "CHANNELLEN=" .. ROOM_MOST, "TOPICLEN=" .. TOPIC_MOST, "MODES=4",
      "ELIST=MU", "CHATHISTORY=" .. REPLAY_MOST, "NETWORK=" .. conf.network,
      "are supported by this server")
  num(p, "422", "There is no message of the day")

  net:note(("%s  %s joined%s"):format(p.address, p.nick, p.account and ", signed in" or ""))
  publish()
end

local function gone(p, why)
  for m in around(p) do say(m, mask(p), "QUIT", why) end
  for _, r in pairs(p.rooms) do out_of(p, r) end
  for _, r in pairs(rooms) do r.invited[p] = nil end
  if p.nick and nicks[fold(p.nick)] == p then nicks[fold(p.nick)] = nil end
end

--------------------------------------------------------------------------
-- What a person says, by command.
--------------------------------------------------------------------------

local does = {}

function does.CAP(p, a)
  local sub = (a[1] or ""):upper()

  if sub == "LS" or sub == "LIST" then
    local list = {}

    if sub == "LIST" then
      for name in pairs(p.caps) do list[#list + 1] = name end
    else
      if not p.registered then p.negotiating = true end
      for _, name in ipairs(OFFERED) do list[#list + 1] = name end
      if #conf.people > 0 then list[#list + 1] = "sasl=PLAIN" end
    end

    num(p, "CAP", sub, table.concat(list, " "))
  elseif sub == "REQ" then
    if not p.registered then p.negotiating = true end

    local good = true
    local known = { sasl = #conf.people > 0 }

    for _, name in ipairs(OFFERED) do known[name] = true end
    for name in (a[2] or ""):gmatch("%S+") do good = good and known[name:gsub("^%-", "")] end

    if good then
      for name in (a[2] or ""):gmatch("%S+") do
        if name:sub(1, 1) == "-" then p.caps[name:sub(2)] = nil else p.caps[name] = true end
      end
    end

    num(p, "CAP", good and "ACK" or "NAK", a[2] or "")
  elseif sub == "END" then
    p.negotiating = false

    if p.wanted then
      does.NICK(p, { p.wanted })
    else
      welcome(p)
    end
  end
end

-- SASL PLAIN: the name and the password in base64, 400 characters a line.
function does.AUTHENTICATE(p, a)
  local piece = a[1] or ""

  if p.account then return num(p, "907", "You are signed in already") end

  if not p.caps.sasl or piece == "*" then
    p.sasl = nil
    return num(p, "906", "Signing in was given up")
  end

  if not p.sasl then
    if piece:upper() ~= "PLAIN" then
      num(p, "908", "PLAIN", "are the ways to sign in")
      return num(p, "904", "Signing in failed")
    end

    p.sasl = ""
    return put(p, "AUTHENTICATE +\r\n")
  end

  if piece ~= "+" then p.sasl = p.sasl .. piece end
  if #p.sasl > 1200 then p.sasl = nil return num(p, "905", "That is too long to sign in with") end
  if #piece == 400 then return end

  local ok, plain = pcall(compress.unbase64, p.sasl)
  local name, password

  p.sasl = nil
  if ok and type(plain) == "string" then name, password = plain:match("^[^%z]*%z([^%z]+)%z([^%z]+)$") end

  local who = name and utf8.len(name) and listed(name)

  -- A name nobody has takes as long as a wrong password, so neither says which it was.
  if not name or not password_right(p, who, password) then
    net:note(p.address .. "  a wrong name or password")
    return num(p, "904", "That name and password do not match")
  end

  p.account = who.name
  num(p, "900", (p.nick or "*") .. "!" .. (p.user or "*") .. "@" .. p.host, who.name,
      "You are signed in as " .. who.name)
  num(p, "903", "Signed in")
end

function does.PASS(p, a)
  if not p.registered then p.pass = a[1] end
end

function does.USER(p, a)
  if p.registered then return num(p, "462", "You have joined already") end
  if not a[4] then return num(p, "461", "USER", "Not enough parameters") end

  p.user = "~" .. a[1]:gsub("[^%w%-_%.]", ""):sub(1, 16)
  p.real = a[4]:sub(1, 100)
  welcome(p)
end

function does.NICK(p, a)
  local want = a[1] or ""

  if #want > NICK_MOST or not want:match("^[%a%[%]\\`_^{|}][%w%[%]\\`_^{|}%-]*$") then
    return num(p, "432", want:match("^[^ :]+$") and want or "*", "That name cannot be used")
  end

  local holder, owner = nicks[fold(want)], listed(want)

  -- An application asks for its name before it signs in, so a name that may
  -- turn out to be theirs is decided once they have.
  if p.negotiating and (holder and holder ~= p or owner) then
    p.wanted = want
    return
  end

  p.wanted = nil

  -- A listed person's name is theirs, and a connection of their own that was
  -- cut off gives the name back.
  if owner and p.account ~= owner.name then
    return num(p, "433", want, "That name belongs to somebody who signs in")
  end

  if holder and holder ~= p then
    if not (p.account and holder.account == p.account) then
      return num(p, "433", want, "Nickname is already in use")
    end

    gone(holder, "Signed in again")
    leaves(holder, "Signed in again")
    holder.told = true
  end

  if p.registered then
    local text = line(mask(p), "NICK", want)

    put(p, tagged(p, text))
    for m in around(p) do put(m, tagged(m, text)) end
  end

  if p.nick and nicks[fold(p.nick)] == p then nicks[fold(p.nick)] = nil end
  p.nick, nicks[fold(want)] = want, p

  if p.registered then publish() else welcome(p) end
end

function does.PING(p, a) say(p, SERVER, "PONG", SERVER, a[1] or "") end
function does.PONG() end

function does.QUIT(p, a) leaves(p, "Quit: " .. (a[1] or "")) end

-- The room of that name, or nil, having said there is none.
local function room_of(p, name, inside)
  local r = rooms[fold(name or "")]

  if not r then num(p, "403", name and name:match("^[^ :]+$") or "*", "No such channel") return nil end

  if inside and not r.members[p] then
    num(p, "442", r.name, "You're not on that channel")
    return nil
  end

  return r
end

-- The same, for something only the room's operators do.
local function room_run(p, name)
  local r = room_of(p, name, true)

  if r and not r.members[p].o then
    num(p, "482", r.name, "You're not channel operator")
    return nil
  end

  return r
end

local function told_topic(p, r)
  if r.topic == "" then return num(p, "331", r.name, "No topic is set") end

  num(p, "332", r.name, r.topic)
  if r.topic_by then num(p, "333", r.name, r.topic_by, tostring(r.topic_at)) end
end

local function join(p, name, word)
  local r = rooms[fold(name)]

  if not name:match("^#[^ ,\a:]+$") or #name > ROOM_MOST then
    return num(p, "403", name:match("^[^ :]+$") or "*", "No such channel")
  end

  if p.rooms[fold(name)] then return end

  local count = 0
  for _ in pairs(p.rooms) do count = count + 1 end
  if count >= ROOMS_EACH then return num(p, "405", name, "You are in too many channels") end

  if r and not r.invited[p] and not runs(p, r) then
    if r.modes.i then return num(p, "473", r.name, "Cannot join: by invitation only") end
    if r.keyword and r.keyword ~= word then return num(p, "475", r.name, "Cannot join: it asks for a key") end
    if r.limit and r.count >= r.limit then return num(p, "471", r.name, "Cannot join: it is full") end
  end

  r = r or room_new(name)
  rooms[fold(name)] = r
  r.invited[p] = nil

  -- Whoever makes a room runs it. A room the settings name is run by whom they say.
  r.members[p] = { o = runs(p, r) or (r.count == 0 and not r.fixed) or nil }
  r.count = r.count + 1
  p.rooms[fold(name)] = r

  for m in pairs(r.members) do
    if m.caps["extended-join"] then
      say(m, mask(p), "JOIN", r.name, p.account or "*", p.real)
    else
      say(m, mask(p), "JOIN", r.name)
    end

    if m ~= p and p.away and m.caps["away-notify"] then say(m, mask(p), "AWAY", p.away) end
  end

  if r.topic ~= "" then told_topic(p, r) end
  names(p, r)
end

function does.JOIN(p, a)
  local words = {}

  for w in (a[2] or ""):gmatch("[^,]+") do words[#words + 1] = w end

  local i = 0

  for name in (a[1] or ""):gmatch("[^,]+") do
    i = i + 1
    join(p, name, words[i])
  end

  publish()
end

function does.PART(p, a)
  for name in (a[1] or ""):gmatch("[^,]+") do
    local r = room_of(p, name, true)

    if r then
      to_room(r, nil, mask(p), "PART", r.name, a[2] or "")
      out_of(p, r)
    end
  end

  publish()
end

function does.TOPIC(p, a)
  local r = room_of(p, a[1], true)

  if not r then return end
  if not a[2] then return told_topic(p, r) end
  if r.modes.t and not room_run(p, a[1]) then return end

  r.topic = a[2]:sub(1, TOPIC_MOST)
  while #r.topic > 0 and not utf8.len(r.topic) do r.topic = r.topic:sub(1, -2) end
  r.topic_by, r.topic_at = p.nick, now_ms() // 1000
  to_room(r, nil, mask(p), "TOPIC", r.name, r.topic)
end

function does.NAMES(p, a)
  local r = room_of(p, a[1])

  if r then names(p, r) end
end

function does.KICK(p, a)
  local r = room_run(p, a[1])
  local who = r and nicks[fold(a[2] or "")]

  if not r then return end
  if not who or not r.members[who] then
    return num(p, "441", (a[2] or ""):match("^[^ :]+$") or "*", r.name, "They aren't on that channel")
  end

  to_room(r, nil, mask(p), "KICK", r.name, who.nick, a[3] or p.nick)
  out_of(who, r)
  publish()
end

function does.INVITE(p, a)
  local who, r = nicks[fold(a[1] or "")], room_of(p, a[2], true)

  if not r then return end
  if not who or not who.registered then
    return num(p, "401", (a[1] or ""):match("^[^ :]+$") or "*", "No such nick")
  end
  if r.members[who] then return num(p, "443", who.nick, r.name, "is already on channel") end
  if r.modes.i and not room_run(p, a[2]) then return end

  r.invited[who] = true
  num(p, "341", who.nick, r.name)
  say(who, mask(p), "INVITE", who.nick, r.name)

  for m, m_is in pairs(r.members) do
    if m ~= p and m_is.o and m.caps["invite-notify"] then
      say(m, mask(p), "INVITE", who.nick, r.name)
    end
  end
end

function does.MODE(p, a)
  if (a[1] or ""):sub(1, 1) ~= "#" then
    if nicks[fold(a[1] or "")] ~= p then return num(p, "502", "Only your own modes") end
    if not a[2] then num(p, "221", "+i") end
    return
  end

  if not a[2] then
    local r = room_of(p, a[1])
    if not r then return end

    local set = "+"
    for _, m in ipairs{ "i", "m", "n", "t" } do if r.modes[m] then set = set .. m end end
    if r.keyword then set = set .. "k" end
    if r.limit then set = set .. "l" end

    num(p, "324", r.name, set)
    return num(p, "329", r.name, tostring(r.made))
  end

  -- A list of bans asked for: this server keeps none.
  if a[2]:match("^%+?b$") and not a[3] then
    return num(p, "368", (a[1]:match("^[^ :]+$")), "End of channel ban list")
  end

  local r = room_run(p, a[1])
  if not r then return end

  local on, at, done, words = true, 3, "", {}
  local was

  local function did(letter, word)
    if was ~= on then done, was = done .. (on and "+" or "-"), on end
    done = done .. letter
    words[#words + 1] = word
  end

  for letter in a[2]:sub(1, 20):gmatch(".") do
    if letter == "+" or letter == "-" then
      on = letter == "+"
    elseif letter:match("[imnt]") then
      if (r.modes[letter] or false) ~= on then r.modes[letter] = on or nil did(letter) end
    elseif letter == "k" then
      local word = a[at]
      at = at + 1

      if not on and r.keyword then
        r.keyword = nil
        did("k", "*")
      elseif on and word and word:match("^[^ ,:][^ ,]*$") and #word <= 32 then
        r.keyword = word
        did("k", word)
      end
    elseif letter == "l" then
      if not on then
        if r.limit then r.limit = nil did("l") end
      else
        local n = math.tointeger(tonumber(a[at] or ""))
        at = at + 1
        if n and n > 0 then r.limit = n did("l", tostring(n)) end
      end
    elseif letter == "o" or letter == "v" then
      local who = nicks[fold(a[at] or "")]
      at = at + 1

      if who and r.members[who] then
        if (r.members[who][letter] or false) ~= on then
          r.members[who][letter] = on or nil
          did(letter, who.nick)
        end
      else
        num(p, "441", (a[at - 1] or ""):match("^[^ :]+$") or "*", r.name, "They aren't on that channel")
      end
    else
      num(p, "472", letter:match("%a") or "?", "is not a mode here")
    end
  end

  if done ~= "" then to_room(r, nil, mask(p), "MODE", r.name, done, table.unpack(words)) end
end

function does.AWAY(p, a)
  p.away = a[1] and a[1] ~= "" and a[1]:sub(1, 200) or nil
  num(p, p.away and "306" or "305", p.away and "You are marked as away" or "You are no longer away")

  for m in around(p) do
    if m.caps["away-notify"] then
      if p.away then say(m, mask(p), "AWAY", p.away) else say(m, mask(p), "AWAY") end
    end
  end
end

local function message(p, command, target, text)
  local quiet = command == "NOTICE"         -- a NOTICE is never answered

  if target:sub(1, 1) == "#" then
    local r = rooms[fold(target)]
    local m = r and r.members[p]

    if not r or (r.modes.n and not m) or (r.modes.m and not (m and (m.o or m.v))) then
      if not quiet then num(p, "404", target:match("^[^ :]+$") or "*", "Cannot send to channel") end
      return
    end

    to_room(r, p, mask(p), command, r.name, text)
    keep(r, mask(p), command, text)
    if p.caps["echo-message"] then say(p, mask(p), command, r.name, text) end
    return
  end

  local who = nicks[fold(target)]

  if not who or not who.registered then
    if not quiet then num(p, "401", target:match("^[^ :]+$") or "*", "No such nick") end
    return
  end

  say(who, mask(p), command, who.nick, text)
  if p.caps["echo-message"] and who ~= p then say(p, mask(p), command, who.nick, text) end
  if who.away and not quiet then num(p, "301", who.nick, who.away) end
end

for _, command in ipairs{ "PRIVMSG", "NOTICE" } do
  does[command] = function(p, a)
    if not a[2] or a[2] == "" then
      if command == "PRIVMSG" then num(p, "412", "No text to send") end
      return
    end

    local sent = 0

    for target in a[1]:gmatch("[^,]+") do
      sent = sent + 1
      if sent <= 4 then message(p, command, target, a[2]) end
    end
  end
end

function does.LIST(p, a)
  local ask = a[1] or ""
  local least, most = tonumber(ask:match("^>(%d+)$")), tonumber(ask:match("^<(%d+)$"))
  local pattern

  -- ELIST's M: a name with `*` in it, which matches anything.
  if ask ~= "" and not least and not most then
    pattern = "^" .. fold(ask):gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0"):gsub("%*", ".*") .. "$"
  end

  num(p, "321", "Channel", "Users  Name")

  for id, r in pairs(rooms) do
    local shown = (r.count > 0 or r.fixed) and (not r.modes.i or r.members[p])

    if shown and (not least or r.count > least) and (not most or r.count < most)
       and (not pattern or id:match(pattern)) then
      num(p, "322", r.name, tostring(r.count), r.topic)
    end
  end

  num(p, "323", "End of /LIST")
end

local function who_row(p, r, m)
  num(p, "352", r and r.name or "*", m.user, m.host, SERVER, m.nick,
      (m.away and "G" or "H") .. (r and rank(p, r, m) or ""), "0 " .. m.real)
end

function does.WHO(p, a)
  local r, m = rooms[fold(a[1] or "")], nicks[fold(a[1] or "")]

  if r and (r.members[p] or not r.modes.i) then
    for other in pairs(r.members) do who_row(p, r, other) end
  elseif m and m.registered then
    who_row(p, nil, m)
  end

  num(p, "315", (a[1] or "*"):match("^[^ :]+$") or "*", "End of /WHO list.")
end

function does.WHOIS(p, a)
  local m = nicks[fold(a[2] or a[1] or "")]

  if not m or not m.registered then
    num(p, "401", (a[2] or a[1] or "*"):match("^[^ :]+$") or "*", "No such nick")
  else
    local shared = {}

    for _, r in pairs(m.rooms) do
      if r.members[p] then shared[#shared + 1] = rank(p, r, m) .. r.name end
    end

    num(p, "311", m.nick, m.user, m.host, "*", m.real)
    if #shared > 0 then num(p, "319", m.nick, table.concat(shared, " ")) end
    num(p, "312", m.nick, SERVER, "a Kosmos computer")
    if m.account then num(p, "330", m.nick, m.account, "is signed in as") end
    if m.away then num(p, "301", m.nick, m.away) end
    num(p, "317", m.nick, tostring((sys.ticks() - m.spoke) // counter_hz), tostring(m.since),
        "seconds idle, signon time")
  end

  num(p, "318", (a[2] or a[1] or "*"):match("^[^ :]+$") or "*", "End of /WHOIS list.")
end

-- A room's lines again, for somebody who was away: AFTER, BEFORE and LATEST
-- of IRCv3's draft/chathistory, by time.
function does.CHATHISTORY(p, a)
  local sub, r = (a[1] or ""):upper(), rooms[fold(a[2] or "")]
  local at = (a[3] or ""):match("^timestamp=(%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%.%d%d%dZ)$")
  local most = math.min(math.tointeger(tonumber(a[4] or "")) or REPLAY_MOST, REPLAY_MOST)

  if not r or not r.members[p] then
    return fail(p, "CHATHISTORY", "INVALID_TARGET", sub:match("^%u+$") or "*",
                (a[2] or ""):match("^[^ :]+$") or "*", "Only a channel you are in")
  end

  if most < 1 or not (at or (sub == "LATEST" and a[3] == "*"))
     or not (sub == "AFTER" or sub == "BEFORE" or sub == "LATEST") then
    return fail(p, "CHATHISTORY", "INVALID_PARAMS", sub:match("^%u+$") or "*",
                "AFTER, BEFORE or LATEST, a timestamp and how many")
  end

  local found = {}

  for _, h in ipairs(r.history) do
    local t = stamp(h.at)

    if at == nil or (sub == "BEFORE" and t < at) or (sub ~= "BEFORE" and t > at) then
      found[#found + 1] = h
    end
  end

  local first = sub == "AFTER" and 1 or math.max(1, #found - most + 1)

  batches = batches + 1
  local ref = "h" .. batches

  if p.caps.batch then say(p, SERVER, "BATCH", "+" .. ref, "chathistory", r.name) end

  for i = first, math.min(#found, first + most - 1) do
    local h = found[i]
    local text = line(h.source, h.command, r.name, h.text)

    if text then put(p, tagged(p, text, h.at, ref)) end
  end

  if p.caps.batch then say(p, SERVER, "BATCH", "-" .. ref) end
end

local BEFORE = { CAP = true, AUTHENTICATE = true, PASS = true, NICK = true, USER = true,
                 PING = true, PONG = true, QUIT = true }

local function heard(p, m)
  local command = m.command:upper()
  local act = does[command]

  p.spoke, p.asked = sys.ticks(), nil

  if not p.registered and not BEFORE[command] then return num(p, "451", "You have not registered") end
  if not act then return num(p, "421", command, "Unknown command") end

  act(p, m.params)
end

--------------------------------------------------------------------------
-- Connections.
--------------------------------------------------------------------------

local function arrived(conn, from)
  local address, same = ipv4.text(from), 0

  for _, p in ipairs(people) do
    if p.address == address then same = same + 1 end
  end

  local ok, t = pcall(tls.server, conn, key, cert)

  if same >= EACH_ADDRESS or not ok then
    net:note(address .. "  refused: " .. (ok and "too many connections" or tostring(t)))
    conn:close()
    return
  end

  conf = settings()
  fixed_rooms()
  announce()

  local now = sys.ticks()

  people[#people + 1] = {
    conn = conn, stream = netstream.secure(conn, t), from = from, address = address,
    host = crypto.sha256(cloak .. address):sub(1, 10) .. ".kosmos",
    reader = irc.reader(), flood = irc.flood(ticks_in(LINE_COST_S), ticks_in(LINE_AHEAD_S)),
    caps = {}, rooms = {}, out = {}, waiting = 0, queue = {}, came = now, spoke = now,
  }
end

-- What waits for a person, handed to the connection as it takes it.
local function send(p)
  if #p.out == 0 then return end

  local all = table.concat(p.out)
  local at = 1

  while at <= #all do
    local took = p.stream:write(all:sub(at, at + 16383))

    if took == 0 then break end
    at = at + took
  end

  p.stream:flush()
  p.waiting = #all - at + 1
  p.out = p.waiting > 0 and { all:sub(at) } or {}
end

-- What a person sent, read and done, no faster than the flood timer allows.
-- Nothing more is read while lines wait. True when there is more to do soon.
local function listen_to(p)
  if #p.queue == 0 then
    local bytes = p.stream:read()

    if bytes then p.queue = p.reader:feed(bytes) end
  end

  local at = 1

  while p.queue[at] and not p.leaving do
    if p.flood:take(sys.ticks()) > 0 then break end
    heard(p, p.queue[at])
    at = at + 1
  end

  if at > 1 then p.queue = table.move(p.queue, at, #p.queue, 1, {}) end

  return at > 1 or #p.queue > 0
end

local function timed_out(p)
  local now = sys.ticks()

  if not p.registered then
    if now - p.came > ticks_in(REGISTER_S) then leaves(p, "Took too long to join") end
  elseif p.asked then
    if now - p.asked > ticks_in(GIVE_UP_S) then leaves(p, "Ping timeout") end
  elseif now - p.spoke > ticks_in(QUIET_S) then
    say(p, SERVER, "PING", SERVER)
    p.asked = now
  end
end

local function close(i)
  local p = people[i]
  local why = p.leaving or "Connection closed"

  table.remove(people, i)

  -- The reason is the last thing they hear, if the connection still takes it.
  p.leaving = nil
  put(p, line(SERVER, "ERROR", "Closing Link: " .. why))
  if not p.conn:closed() then send(p) end

  if p.registered then
    if not p.told then gone(p, why) end
    net:note(p.address .. "  " .. p.nick .. " left")
  elseif p.nick and nicks[fold(p.nick)] == p then
    nicks[fold(p.nick)] = nil
  end

  p.stream:close()
  p.conn:close()
  publish()
end

-- Ends the connections from an address: one person's, when one is named.
local function disconnect(from, req)
  local n = 0

  for _, p in ipairs(people) do
    if p.address == from and (not req.nick or p.nick == req.nick) then
      leaves(p, "Disconnected by this server's owner")
      n = n + 1
    end
  end

  return n
end

announce()
publish()

local busy = false

while true do
  local reading, writing = {}, {}

  for _, p in ipairs(people) do
    if #p.queue == 0 then reading[#reading + 1] = p.conn end
    if p.waiting > 0 then writing[#writing + 1] = p.conn end
  end

  local ready, waiting, lost = net:poll(reading, writing, busy and math.max(1, tick_hz // 50) or tick_hz)

  if not ready then
    print("ircd: poll: " .. tostring(waiting))
    break
  end

  if lost then
    for _, p in ipairs(people) do leaves(p, "The network went away") end
  end

  if waiting then
    local conn, from = net:accept(1)

    if conn then
      net:signed_in(conn)               -- `arrived` and `timed_out` count for themselves
      arrived(conn, from)
    end
  end

  busy = false

  for _, p in ipairs(people) do
    if not p.leaving then
      -- Asked first, so what they said just before closing is heard.
      local over, why = p.stream:done()

      busy = listen_to(p) or busy
      timed_out(p)

      if over and #p.queue == 0 then leaves(p, why or "Connection closed") end
    end
  end

  for i = #people, 1, -1 do
    send(people[i])
    if people[i].leaving then close(i) end
  end

  if net:disconnects(disconnect) then break end
end

use("/Kosmos/Libraries/mdns.lua").unpublish("_irc._tcp", announced)
for i = #people, 1, -1 do close(i) end
