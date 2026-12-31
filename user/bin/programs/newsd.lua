-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network
-- kosmos: folders News
-- newsd: News's half that runs without the window (`docs/news.md`, N2).
--
--   newsd                 every channel followed, looked at on its clock
--   newsd &               the same, in the background - as News will start it
--
-- **What maild is for Mail and chatd for Chat.** It keeps the channels a
-- person follows, looks at each when its time comes, and keeps what they
-- said in `/Home/News`; the window (N3) reads those files and never fetches
-- a feed. **Every wait is here**: one loop answers `/Running/newsd` between
-- the steps of a look, which is a coroutine over `http.get_many`, eight
-- feeds at once, nothing waiting on one publisher.
--
-- It runs in the LOW band (`sys.step_down`), taking only what the desktop
-- does not want.
--
-- **A look**, for each channel whose time has come:
--
--   1. its feed fetched with what its server said last time -
--      `If-None-Match` and `If-Modified-Since` (`feeds.request`) - so most
--      answers are a 304 of a few hundred bytes;
--   2. a redirect followed, five at most; a chain of permanent ones (301,
--      308) that ends in an answer moves the stored address;
--   3. what came merged into the channel's stories (`feeds.merge`): by
--      guid, then link, then title and date;
--   4. its next look set (`feeds.next_look`): the half hour, or longer when
--      the feed or its server asks, and doubling with each failure in a
--      row, up to a day;
--   5. once every channel of the look has answered, a watching window is
--      pulsed if anything is new.
--
-- Nothing is fetched before the machine has an address, and that wait is
-- no failure.
--
-- **What is kept** (`docs/news.md`, *What is kept, and where*):
--
--   /Home/News/Following.opml      the channels followed: OPML 2.0, the
--                                  section in `category`, News's `id`
--   /Home/News/Channels/<id>       a channel's state, `key=value` lines:
--                                  address, etag, modified, last, next,
--                                  failures, why, and what its feed says of
--                                  itself
--   /Home/News/Stories/<id>        its stories, newest first, one a line,
--                                  tab-separated (`FIELDS`), kept 30 days
--
-- **What it answers** at `/Running/newsd`, in tables (an application's own
-- name, which `CLAUDE.md` lets take tables):
--
--   { type = "status", from = n }      the channels from the nth, as many
--                                      as one reply carries, and `more`
--   { type = "look", id = }            look now: every channel, or one
--   { type = "follow", address =, title =, section = }
--   { type = "unfollow", id = | address = }
--   { type = "watch", code = }         with an endpoint: pulsed when a look
--                                      brought something new
--   { type = "unwatch", code = }
--   { type = "article", ... }          a story's article fetched now: from
--                                      N4, with the Article Kit

local feeds = use("/Kosmos/Libraries/feeds.lua")
local http = use("/Kosmos/Libraries/http.lua")
local files = use("/Kosmos/Libraries/files.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local HOME = "/Home/News"
local FOLLOWING = HOME .. "/Following.opml"
local CHANNELS = HOME .. "/Channels"
local STORIES = HOME .. "/Stories"

-- Stories older than this go when their channel's file is next written.
local KEEP_S = 30 * 86400
-- The most a channel keeps.
local KEEP_ITEMS = 500
-- Redirects followed for one feed.
local HOPS = 5
-- A feed's body, at most.
local MAX_FEED = feeds.MAX_BYTES
-- What one reply may carry, under a message's 2048 bytes.
local REPLY_BUDGET = 1800

local hz = (sys.info() or {}).tick_hz or 250
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

-- The time, as seconds since 1970, from the clock once and the counter after.
local epoch0, ticks0 = 0, sys.ticks()

do
  local dev = fs.read("/Devices/clock")

  if type(dev) == "table" and dev.epoch then epoch0 = dev.epoch end
end

local function now() return epoch0 + (sys.ticks() - ticks0) // counter_hz end

local function say(text) print("newsd: " .. text) end

-- Below the desktop: a background fetcher nobody is waiting for.
pcall(sys.step_down, 1)

--------------------------------------------------------------------------
-- The store.
--------------------------------------------------------------------------

local channels = {}      -- in the order followed
local by_id = {}
local stories = {}       -- id -> items, read when first wanted

-- A channel's id: a short hash of the address it was followed at, kept
-- when the address moves.
local function id_for(address)
  local h = 2166136261

  for i = 1, #address do
    h = ((h ~ address:byte(i)) * 16777619) & 0xffffffff
  end

  local id = ("%08x"):format(h)

  while by_id[id] do id = ("%08x"):format((tonumber(id, 16) + 1) & 0xffffffff) end

  return id
end

-- Fields that are text in a channel's file, and those that are numbers.
local CHANNEL_TEXT = { "address", "etag", "modified", "why", "title", "home", "mark",
                       "language", "format", "moved_from" }
local CHANNEL_NUMBERS = { "last", "next", "failures", "ttl", "max_age", "interval" }

local function one_line(v)
  return (tostring(v):gsub("[%c]", " "))
end

local function write_channel(ch)
  local out = {}

  for _, k in ipairs(CHANNEL_TEXT) do
    if ch[k] ~= nil then out[#out + 1] = k .. "=" .. one_line(ch[k]) end
  end

  for _, k in ipairs(CHANNEL_NUMBERS) do
    if ch[k] ~= nil then out[#out + 1] = k .. "=" .. tostring(math.tointeger(ch[k]) or 0) end
  end

  return fs.write(CHANNELS .. "/" .. ch.id, table.concat(out, "\n") .. "\n")
end

local function read_channel(ch)
  local text = fs.read(CHANNELS .. "/" .. ch.id)

  if type(text) ~= "string" then return end

  local numbers = {}

  for _, k in ipairs(CHANNEL_NUMBERS) do numbers[k] = true end

  for line in text:gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")

    if k == "address" or k == "moved_from" then
      -- The address is the list's (Following.opml), which a move rewrites.
    elseif k and numbers[k] then
      ch[k] = math.tointeger(tonumber(v))
    elseif k then
      ch[k] = v ~= "" and v or nil
    end
  end
end

local function write_following()
  local list = {}

  for _, ch in ipairs(channels) do
    list[#list + 1] = { address = ch.address, title = ch.title, home = ch.home,
                        section = ch.section, language = ch.language, id = ch.id,
                        muted = ch.muted, less = ch.less }
  end

  return fs.write(FOLLOWING, feeds.opml_write(list, "News: following"))
end

-- A story, one line: these fields, tab-separated, each with its tabs, line
-- breaks and backslashes written as `\t`, `\n` and `\\`.
local FIELDS = { "guid", "link", "title", "date", "seen", "author", "picture", "categories",
                 "summary", "content" }

local function escape(v)
  if v == nil then return "" end

  if type(v) == "table" then v = table.concat(v, "\31") end

  return (tostring(v):gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"):gsub("\r", ""))
end

local UNESCAPE = { ["\\\\"] = "\\", ["\\t"] = "\t", ["\\n"] = "\n" }

local function unescape(s)
  return (s:gsub("\\[\\tn]", UNESCAPE))
end

local function read_stories(id)
  if stories[id] then return stories[id] end

  local items = {}
  local text = fs.read(STORIES .. "/" .. id)

  for line in (type(text) == "string" and text or ""):gmatch("[^\n]+") do
    local it, i = {}, 1

    for field in (line .. "\t"):gmatch("([^\t]*)\t") do
      local k = FIELDS[i]

      if k and field ~= "" then
        local v = unescape(field)

        if k == "date" or k == "seen" then
          it[k] = math.tointeger(tonumber(v))
        elseif k == "categories" then
          local c = {}

          for word in (v .. "\31"):gmatch("([^\31]*)\31") do
            if word ~= "" then c[#c + 1] = word end
          end

          it[k] = c
        else
          it[k] = v
        end
      end

      i = i + 1
    end

    items[#items + 1] = it
  end

  stories[id] = items
  return items
end

local function write_stories(id)
  local items = stories[id] or {}
  local cutoff = now() - KEEP_S
  local kept, lines = {}, {}

  for _, it in ipairs(items) do
    if (it.date or it.seen or 0) >= cutoff and #kept < KEEP_ITEMS then
      kept[#kept + 1] = it

      local row = {}

      for i, k in ipairs(FIELDS) do row[i] = escape(it[k]) end

      lines[#lines + 1] = table.concat(row, "\t")
    end
  end

  stories[id] = kept
  return fs.write(STORIES .. "/" .. id, table.concat(lines, "\n") .. (#lines > 0 and "\n" or ""))
end

local function add_channel(entry)
  local ch = { address = entry.address, title = entry.title, home = entry.home,
               section = entry.section, language = entry.language, id = entry.id,
               muted = entry.muted, less = entry.less, failures = 0 }

  if not ch.id or by_id[ch.id] then ch.id = id_for(ch.address) end

  read_channel(ch)
  ch.next = ch.next or 0
  channels[#channels + 1] = ch
  by_id[ch.id] = ch
  return ch
end

local function channel_named(req)
  if type(req.id) == "string" and by_id[req.id] then return by_id[req.id] end

  for _, ch in ipairs(channels) do
    if ch.address == req.address then return ch end
  end
end

files.make_folder(HOME)
files.make_folder(CHANNELS)
files.make_folder(STORIES)

do
  local text = fs.read(FOLLOWING)

  if type(text) == "string" then
    local list, why = feeds.opml_read(text)

    if not list then say("Following.opml not read: " .. tostring(why)) end

    for _, entry in ipairs(list or {}) do add_channel(entry) end
  end
end

--------------------------------------------------------------------------
-- A look.
--------------------------------------------------------------------------

local function network_up()
  local ok, info = pcall(fs.net_info, "/Network")

  return ok and type(info) == "table" and ipv4.given(info.address) or false
end

local look_co = nil       -- the look under way
local looks = 0           -- looks finished
local pulse_due = false
local watchers = {}

-- A look that failed: counted, and the next one moved out.
local function failed(ch, why)
  local t = now()

  ch.failures = (ch.failures or 0) + 1
  ch.why = why
  ch.last = t
  ch.next = t + feeds.next_look(ch)
  write_channel(ch)
  say(("%s failed (%d in a row): %s; next look in %d s")
      :format(ch.id, ch.failures, tostring(why), ch.next - t))
end

-- A channel's answer taken in: true when something was new.
local function took(ch, status, head, body, final)
  local items = read_stories(ch.id)
  local t = now()
  local new, changed = feeds.merge(ch, items, { status = status, head = head, body = body, now = t })

  if not new then
    failed(ch, changed)
    return false
  end

  -- What is already older than the store keeps is not news.
  local fresh = 0

  for _, it in ipairs(new) do
    if (it.date or it.seen or t) >= t - KEEP_S then fresh = fresh + 1 end
  end

  ch.why = nil
  ch.next = t + feeds.next_look(ch)

  if final and final ~= ch.address then
    ch.moved_from, ch.address = ch.address, final
    write_following()
    say(("%s moved to %s"):format(ch.id, final))
  end

  write_channel(ch)

  if #new > 0 or #changed > 0 then write_stories(ch.id) end

  say(("%s %d: %d new, %d changed; next look in %d s")
      :format(ch.id, status, fresh, #changed, ch.next - t))
  return fresh > 0
end

local function look(due)
  local pending = {}
  local anything = false

  for _, ch in ipairs(due) do
    ch.looking = true
    pending[#pending + 1] = { ch = ch, address = ch.address, hops = 0, permanent = true }
  end

  say(("looking at %d channel(s)"):format(#due))

  while #pending > 0 do
    local asks = {}

    for i, p in ipairs(pending) do
      asks[i] = { address = p.address, headers = feeds.request(p.ch) }
    end

    local results = http.get_many(asks, { pause = function() coroutine.yield() end })
    local again = {}

    for i, p in ipairs(pending) do
      local r = results[i] or {}
      local reply, why, how = r[1], r[2], r[3] or {}
      local ch = p.ch

      if not by_id[ch.id] then
        -- Unfollowed while it was being fetched.
      elseif not reply then
        failed(ch, why or "no reply")
      elseif how.short then
        failed(ch, "the reply was cut short")
      else
        local status, head, body = http.parse(reply)
        local location = feeds.head_fields(head)["location"]

        if status >= 300 and status < 400 and status ~= 304 and location then
          local to = feeds.web_address(p.address, location)

          if not to then
            failed(ch, "a redirect to somewhere that is not http or https")
          elseif p.hops >= HOPS then
            failed(ch, ("more than %d redirects"):format(HOPS))
          else
            again[#again + 1] = { ch = ch, address = to, hops = p.hops + 1,
                                  permanent = p.permanent and (status == 301 or status == 308) }
          end
        elseif #body > MAX_FEED then
          failed(ch, ("a feed of %d bytes, more than %d"):format(#body, MAX_FEED))
        else
          local final = (p.hops > 0 and p.permanent and (status == 200 or status == 304))
                        and p.address or nil

          if took(ch, status, head, body, final) then anything = true end
        end
      end
    end

    pending = again
  end

  for _, ch in ipairs(due) do ch.looking = nil end

  looks = looks + 1

  if anything then pulse_due = true end

  say(("look %d done"):format(looks))
end

-- The channels whose time has come, and a look begun over them.
local function start_look(force_id)
  if look_co then return false end
  if not network_up() then return false end

  local t, due = now(), {}

  for _, ch in ipairs(channels) do
    if not ch.muted and (force_id == true or force_id == ch.id or (not force_id and ch.next <= t)) then
      due[#due + 1] = ch
    end
  end

  if #due == 0 then return false end

  look_co = coroutine.create(function() return look(due) end)
  return true
end

--------------------------------------------------------------------------
-- What it answers.
--------------------------------------------------------------------------

local function count_stories(id)
  return #(read_stories(id))
end

local function status(from)
  from = math.max(1, math.tointeger(from) or 1)

  local t = now()
  local out = { ok = true, looks = looks, looking = look_co ~= nil, total = #channels,
                network = network_up(), channels = {} }

  for i = from, #channels do
    local ch = channels[i]
    local row = { id = ch.id, address = ch.address, title = ch.title, section = ch.section,
                  failures = ch.failures or 0, why = ch.why and ch.why:sub(1, 120),
                  last = ch.last, next = ch.next and math.max(0, ch.next - t),
                  stories = count_stories(ch.id), etag = ch.etag and ch.etag:sub(1, 80),
                  looking = ch.looking, muted = ch.muted }

    out.channels[#out.channels + 1] = row

    local size = sys.fits(out)

    if not size or size > REPLY_BUDGET then
      out.channels[#out.channels] = nil
      out.more = i
      break
    end
  end

  return out
end

local function follow(req)
  local address = type(req.address) == "string" and feeds.web_address(nil, req.address)

  if not address then return { ok = false, why = "a channel is an http or https address" } end

  local ch = channel_named({ address = address })

  if ch then return { ok = true, id = ch.id, already = true } end

  ch = add_channel({ address = address,
                     title = type(req.title) == "string" and feeds.cut(req.title, 300) or nil,
                     section = type(req.section) == "string" and feeds.cut(req.section, 60) or nil })
  ch.next = 0
  write_channel(ch)
  write_following()
  say(("following %s as %s"):format(address, ch.id))
  return { ok = true, id = ch.id }
end

local function unfollow(req)
  local ch = channel_named(req)

  if not ch then return { ok = false, why = "not following that" } end

  for i, x in ipairs(channels) do
    if x == ch then table.remove(channels, i) break end
  end

  by_id[ch.id], stories[ch.id] = nil, nil
  files.remove(CHANNELS .. "/" .. ch.id)
  files.remove(STORIES .. "/" .. ch.id)
  write_following()
  say("unfollowed " .. ch.id)
  return { ok = true }
end

local control = sys.endpoint()

fs.send("/Running", { type = "register", name = "newsd" }, control)

local wanted_look = nil   -- a look asked for while one was under way

local function answer_one(req, cap)
  local t = type(req) == "table" and req.type

  if t == "status" then return status(req.from) end

  if t == "look" then
    local which = (type(req.id) == "string" and req.id) or true

    if which ~= true and not by_id[which] then return { ok = false, why = "no such channel" } end

    if not start_look(which) then wanted_look = which end

    return { ok = true, look = looks + 1 }
  end

  if t == "follow" then return follow(req) end
  if t == "unfollow" then return unfollow(req) end

  if t == "watch" then
    local code = math.tointeger(req.code)

    if not cap or cap < 0 or not code then
      return { ok = false, why = "a watch is a code and an endpoint passed with it" }
    end

    watchers[cap] = { code = code }
    return { ok = true, looks = looks }
  end

  if t == "unwatch" then
    local code = math.tointeger(req.code)

    for c, w in pairs(watchers) do
      if w.code == code then watchers[c] = nil pcall(sys.release, c) end
    end

    return { ok = true }
  end

  if t == "article" then
    return { ok = false, why = "an article is fetched from N4 on, with the Article Kit" }
  end

  return { ok = false, why = "newsd does not know " .. tostring(t) }
end

local asked = 0

local function answer()
  while true do
    local req, who, cap = sys.receive(control, true)

    if not req then return end

    if not (type(req) == "table" and req.pulse) then
      asked = sys.ticks()

      local ok, reply = pcall(answer_one, req, cap)

      if not ok then
        say("a request failed: " .. tostring(reply))
        reply = { ok = false, why = "newsd failed on that: " .. tostring(reply) }
      end

      pcall(sys.reply, who, reply)
    end
  end
end

local function tell()
  if not pulse_due then return end

  pulse_due = false

  for cap, w in pairs(watchers) do
    local ok, why = sys.pulse(cap, w.code, looks)

    if not ok and tostring(why):find("no such capability", 1, true) then
      watchers[cap] = nil
      pcall(sys.release, cap)
    end
  end
end

say(("%d channel(s) in %s"):format(#channels, FOLLOWING))

local waiting_said = false

while true do
  if look_co then
    local ok, err = coroutine.resume(look_co)

    if not ok then
      say("a look stopped on an error: " .. tostring(err))
      for _, ch in ipairs(channels) do ch.looking = nil end
    end

    if not ok or coroutine.status(look_co) == "dead" then look_co = nil end
  elseif wanted_look ~= nil then
    if start_look(wanted_look) then wanted_look = nil end
  else
    if not start_look(nil) and not network_up() and #channels > 0 and not waiting_said then
      say("waiting for the network")
      waiting_said = true
    end
  end

  tell()
  answer()

  -- A look polls inside `get_many`; between looks, a tenth of a second,
  -- or a fiftieth while a window is asking.
  if not look_co then
    local quick = sys.ticks() - asked < 30 * counter_hz

    sys.sleep(math.max(1, quick and hz // 50 or hz // 10))
  end
end
