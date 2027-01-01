-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: name Automations
-- kosmos: icon automations
-- kosmos: needs network doors
-- autod: the automations in /Home/Automations, each run on its trigger
-- (`docs/automations.md` A3). Started by the Deskbar at login when there is
-- one to run, as `maild` is, and there whether the window is open or not.
--
--   autod                  run them, for as long as Kosmos is up
--
-- **Asleep between triggers.** It wakes at the nearest time an automation
-- is due, every five seconds to look at the folders and drives it was
-- asked to watch - a listing each - when `maild` pulses that mail arrived
-- (`mailarrived.lua`), when `chatd` pulses that Chat heard a line (a
-- mention, `docs/irc.md` C7), and when somebody asks it something at
-- `/Running/autod`:
--
--   { type = "run", name = }       run it now, by hand; answered at once,
--                                  and run after the answer
--   { type = "status" }            each automation: on, its trigger, when
--                                  it next runs, its last run
--   { type = "reload" }            read /Home/Automations again now
--
-- **Never in the middle of somebody else's wait**: a run is queued and the
-- answer goes first, and between a run's steps it answers whoever asked
-- meanwhile - a press that waits on an application must not hold the
-- Automations window that asked for the run.
--
-- **A failure is said once**: a banner the first time an automation fails,
-- none while it goes on failing, and its history has every run.


local auto = use("/Kosmos/Libraries/automate.lua")
local automations = use("/Kosmos/Libraries/automations.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local notify_ok, notify = pcall(use, "/Kosmos/Libraries/notify.lua")

local LOOK_SECONDS = 5

local tick_hz = (sys.info() or {}).tick_hz or 250
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local known = {}          -- name -> { a = automation, next_at, last, failing, seen, drives }
local queue = {}          -- { name =, found =, trigger = }
local said_listing = nil
local running = nil       -- { name, step }: what is running now, for the window

local function now_epoch()
  local n = clock.now()
  return n and n.epoch or 0
end

-- A folder's names now, as a set.
local function listing(path)
  local set = {}

  for _, n in ipairs(fs.list(path) or {}) do
    set[tostring(type(n) == "table" and n.name or n)] = true
  end

  return set
end

local function queued(name, found, trigger)
  for _, q in ipairs(queue) do
    if q.name == name then return false end
  end

  queue[#queue + 1] = { name = name, found = found or {}, trigger = trigger }
  print(("autod: %s queued, %s"):format(name, trigger))
  return true
end

--
-- /Home/Automations read again: each automation's state kept across the
-- reading when it is still there - its last run, what its folder held - so
-- a reload is not a trigger.
--
-- **Folders that tell** (`docs/pulses.md` P4): each folder automation
-- watches its folder with this endpoint and a code of its own, and the
-- folder's server pulses here when a name in it changes. The five-second
-- look is kept only for a folder whose server cannot tell - a share, a
-- drive. Codes start above mail's.
local next_folder_code = 1000
local by_folder_code = {}       -- code -> the automation's name
local control                   -- this program's endpoint, below

local function watch_folder_of(name, k)
  local path = k.a and k.a.on ~= false and k.a.when.kind == "folder" and k.a.when.path or nil

  if k.watched_path == path then return end

  if k.watched_path and k.code then
    pcall(fs.unwatch_folder, k.watched_path, k.code)
    by_folder_code[k.code] = nil
  end

  k.watched_path, k.told = path, false

  if path and control then
    if not k.code then
      k.code = next_folder_code
      next_folder_code = next_folder_code + 1
    end

    local ok, why = fs.watch_folder(path, k.code, control)

    k.told = ok and true or false
    by_folder_code[k.code] = name
    print(("autod: %s %s"):format(path, k.told and "tells when it changes"
                                       or ("can't tell when it changes, so autod checks it every five seconds - " .. tostring(why))))
  end
end

local function reload(starting)
  local names = automations.list()
  local fresh = {}

  for _, name in ipairs(names) do
    local a, why = automations.read(name)

    if not a then
      if not (known[name] and known[name].bad == why) then print("autod: " .. tostring(why)) end
      fresh[name] = { bad = why }
    else
      local k = known[name] or {}

      k.a, k.bad = a, nil

      if a.when.kind == "folder" and not k.seen then k.seen = listing(a.when.path) end
      if a.when.kind == "drive" and not k.drives then k.drives = listing("/Drives") end

      k.next_at = automations.next_time(a.when, clock.now(), k.last)
      fresh[name] = k

      if starting and a.when.kind == "start" and a.on ~= false then
        queued(name, {}, "Kosmos started")
      end
    end
  end

  -- One that went: its folder no longer watched.
  for name, k in pairs(known) do
    if not fresh[name] and k.watched_path and k.code then
      pcall(fs.unwatch_folder, k.watched_path, k.code)
      by_folder_code[k.code] = nil
    end
  end

  known = fresh

  for name, k in pairs(known) do watch_folder_of(name, k) end

  local line = table.concat(names, ", ")

  if line ~= said_listing then
    print(("autod: %d automation%s - %s"):format(#names, #names == 1 and "" or "s", line))
    said_listing = line
  end
end

-- **Mail, told by pulse** (`mailarrived.lua`, `docs/pulses.md` P3). While
-- an automation waits for mail, `autod` is subscribed to `maild`: `maild`
-- pulses this endpoint when mail comes, and `autod` then asks what came
-- after the newest number it has seen. Nothing is read on a clock. The
-- subscription is renewed on the five-second look - one small call, only
-- while a mail automation exists - so a `maild` started later, or again,
-- learns of `autod`; its numbers start again with it, which the start
-- number it answers says.
local arrived = use("/Kosmos/Libraries/mailarrived.lua")
local mail_started, mail_seen = nil, 0
local mail_due = false
local autod_started = sys.ticks()       -- mail that came before this is not news

local function has(text, words)
  return words == nil or words == "" or tostring(text):lower():find(tostring(words):lower(), 1, true) ~= nil
end

local function wants_mail()
  for _, k in pairs(known) do
    if k.a and k.a.on ~= false and k.a.when.kind == "mail" then return true end
  end
  return false
end


local function subscribe()
  if not control or not wants_mail() then return end

  local started = arrived.subscribe(control, "autod")

  if started and started ~= mail_started then
    -- A maild new to this autod: everything it kept is looked at, and what
    -- came since this autod started is news - a mail can arrive in the
    -- seconds between maild starting and this subscribing.
    mail_started, mail_seen = started, 0
    mail_due = true
    print("autod: told of mail by maild")
  elseif not started then
    mail_started = nil
  end
end

local function take_mail()
  mail_due = false

  local list, newest, started = arrived.since(mail_seen)

  if not list then return end

  if started ~= mail_started then
    -- A maild started again since: subscribed afresh on the next look.
    mail_started = nil
    return
  end

  mail_seen = newest

  for _, m in ipairs(list) do
    -- Mail that came before this autod started is not news to it.
    local fresh = (tonumber(m.at) or 0) >= autod_started

    for name, k in pairs(known) do
      local a = k.a

      if fresh and a and a.on ~= false and a.when.kind == "mail" and has(m.from, a.when.from)
         and has(m.subject, a.when.subject) then
        queued(name, { sender = m.from, subject = m.subject, message = m.path },
               "mail from " .. tostring(m.from))
      end
    end
  end
end

-- **Chat, told by pulse** (`docs/irc.md` C7). While an automation waits
-- for a mention, `autod` watches `chatd` (`{ type = "watch" }`, this
-- endpoint passed): `chatd` pulses here when lines arrive, and `autod` then
-- asks `since` the newest event it has seen. An event with `mention` - a
-- line that names the person, or a private message - that is not `mine`
-- and not a notice fires each mention automation whose network and
-- channel it matches. **The watch is renewed on the five-second look** -
-- `unwatch` then `watch`, two small calls, only while a mention
-- automation is on - so a `chatd` started later, or again, learns of
-- `autod`, and `chatd` never holds two watches of it. Its code is one nothing else
-- hands `chatd`: the window manager numbers the window's codes from 1, and
-- `unwatch` lets go of every watcher with the code it names.
--
-- What was said before this `autod` started is not news, nor what a
-- server plays back from before (`chathistory`, C6, which `chatd` marks
-- `replayed`): an event counts when it is not played back and its time is
-- this `autod`'s start or after. A `chatd` started again
-- numbers its events from 1 again, which the `newest` it answers says.
local CHAT_CODE = 2000000001
local chat_watching, chat_seen, chat_due = false, 0, false
local autod_epoch = (fs.read("/Devices/clock") or {}).epoch or 0     -- chatd's clock, UTC

local function ask_chat(req, pass)
  local ok, r = pcall(fs.send, "/Running/chatd", req, pass)

  if ok and type(r) == "table" and r.ok then return r end
  return nil
end

local function wants_chat()
  for _, k in pairs(known) do
    if k.a and k.a.on ~= false and k.a.when.kind == "mention" then return true end
  end
  return false
end

local function chat_watch()
  if not control then return end

  if not wants_chat() then
    if chat_watching then
      ask_chat{ type = "unwatch", code = CHAT_CODE }
      chat_watching = false
      print("autod: no longer told of chat")
    end
    return
  end

  ask_chat{ type = "unwatch", code = CHAT_CODE }

  local r = ask_chat({ type = "watch", code = CHAT_CODE }, control)

  if not r then
    if chat_watching then print("autod: chatd is not answering - mentions wait for it") end
    chat_watching = false
    return
  end

  if not chat_watching then print("autod: told of chat by chatd") end
  chat_watching = true

  -- Something since the newest seen - a pulse in the moment between the
  -- two calls, or a chatd started again - is looked at now.
  local newest = math.tointeger(r.newest) or 0

  if newest ~= chat_seen then chat_due = true end
end

local function same(value, wanted)
  return wanted == nil or wanted == "" or tostring(value):lower() == tostring(wanted):lower()
end

-- Each conversation's name, by network and id: an event names its
-- conversation by id.
local function conversations()
  local out = {}
  local r = ask_chat{ type = "status" }

  for _, n in ipairs(r and r.networks or {}) do
    for _, c in ipairs(n.convs or {}) do out[tostring(n.name) .. "\0" .. tostring(c.id)] = c.name end
  end

  return out
end

local function take_chat()
  chat_due = false

  local names = nil

  -- A message's worth of events a reply; a burst is a few replies, and
  -- the rest waits for the next pulse or look.
  for _ = 1, 16 do
    local r = ask_chat{ type = "since", after = chat_seen }

    if not r then return end

    -- A chatd started again: its numbers start again with it, and what
    -- it has is asked for from the first.
    local again = (math.tointeger(r.newest) or 0) < chat_seen

    if again then chat_seen = 0 end

    for _, e in ipairs(again and {} or r.events or {}) do
      chat_seen = math.max(chat_seen, math.tointeger(e.seq) or 0)

      if e.mention and not e.mine and not e.replayed and e.kind ~= "notice"
         and (tonumber(e.time) or 0) >= autod_epoch then
        names = names or conversations()

        local conv = names[tostring(e.net) .. "\0" .. tostring(e.conv)] or "?"

        for name, k in pairs(known) do
          local a = k.a

          if a and a.on ~= false and a.when.kind == "mention" and same(e.net, a.when.network)
             and same(conv, a.when.channel) then
            queued(name, { sender = e.who, text = e.text, network = e.net, conversation = conv },
                   "a mention from " .. tostring(e.who))
          end
        end
      end
    end

    if not (again or r.more) then return end
  end
end

-- A folder's listing against what it held: a name that was not there is
-- a trigger. On its pulse, or on the look for one that cannot tell.
local function folder_look(name, k)
  local a = k.a
  local now = listing(a.when.path)

  for n in pairs(now) do
    if not k.seen[n] then
      queued(name, { file = a.when.path:gsub("/$", "") .. "/" .. n }, "a file appeared: " .. n)
    end
  end

  k.seen = now
end

-- Folders that cannot tell and drives, looked at - and mail's subscription
-- and Chat's watch renewed.
local function look()
  subscribe()
  chat_watch()

  for name, k in pairs(known) do
    local a = k.a

    if a and a.on ~= false and a.when.kind == "folder" then
      if not k.told then folder_look(name, k) end
    elseif a and a.on ~= false and a.when.kind == "drive" then
      local now = listing("/Drives")

      for n in pairs(now) do
        if not k.drives[n] and (a.when.name == nil or n == a.when.name) then
          queued(name, { drive = "/Drives/" .. n }, "a drive arrived: " .. n)
        end
      end

      k.drives = now
    end
  end
end

-- What is due by the clock.
local function due()
  local t = now_epoch()

  for name, k in pairs(known) do
    if k.a and k.a.on ~= false and k.next_at and k.next_at <= t then
      queued(name, {}, k.a.when.kind == "every" and "its interval" or "its time")
      k.last = t
      k.next_at = automations.next_time(k.a.when, clock.now(), k.last)
    end
  end
end

-- How long to sleep, in ticks: until the nearest time, and no longer than
-- the look at folders.
local function sleep_ticks()
  local t, soonest = now_epoch(), LOOK_SECONDS

  for _, k in pairs(known) do
    if k.next_at then soonest = math.min(soonest, math.max(0, k.next_at - t)) end
  end

  return math.max(1, math.floor(soonest * tick_hz))
end

local serve

-- What a run did, kept in the history, and its failure said once.
local function ended(name, k, run)
  automations.keep(name, run)
  k.last_run = run

  if run.ok then
    print(("autod: %s %s in %d ms%s"):format(name, run.stopped and "stopped" or "done", run.ms,
          run.stopped and (" - " .. run.why) or ""))
    k.failing = false
  else
    print(("autod: %s failed - %s"):format(name, run.why))

    if not k.failing and notify_ok then
      notify.post{ title = ("%s failed"):format(name), body = run.why }
    end

    k.failing = true
  end
end

-- **The scripts running** (`docs/automations.md` A6), each a process of its
-- own, by its id: `{ name, k, found, run, t0 }`. They say what they do here
-- as they go (`answer`), and other automations run beside them.
local scripts = {}
local KEPT_STEPS = 100

local function end_script(id, ok, why, line)
  local s = scripts[id]

  if not s then return end

  scripts[id] = nil
  s.run.ok = ok
  s.run.why = why and (line and ("line %d: %s"):format(line, why) or why) or nil
  s.run.line = line
  s.run.ms = (sys.ticks() - s.t0) * 1000 // counter_hz
  ended(s.name, s.k, s.run)
end

local function start_script(q, k)
  for _, s in pairs(scripts) do
    if s.name == q.name then
      print(("autod: %s is still running"):format(q.name))
      return
    end
  end

  local now = clock.now()
  local run_of = { at = now and now.epoch or 0, trigger = q.trigger, ok = false, steps = {} }
  local ok, why, id = run("/Kosmos/Programs/autoscript.lua", q.name, true)

  if not ok then
    run_of.why, run_of.ms = "couldn't start it: " .. tostring(why), 0
    ended(q.name, k, run_of)
    return
  end

  scripts[id] = { name = q.name, k = k, found = q.found, run = run_of, t0 = sys.ticks() }
end

-- Scripts whose process ended without a word, and those switched off or
-- deleted while they ran.
local function watch_scripts()
  if next(scripts) == nil then return end

  local alive = {}

  for _, p in ipairs(sys.processes() or {}) do alive[p.id] = not p.exited end

  for id, s in pairs(scripts) do
    local k = known[s.name]

    if not alive[id] then
      end_script(id, false, "it ended before it finished")
    elseif not (k and k.a) or (k.a.on == false and s.run.trigger ~= "by hand") then
      sys.kill(id)
      end_script(id, false, "you turned it off while it ran")
    end
  end

  while sys.wait(true) do end
end

-- One automation run.
local function run_one(q)
  local k = known[q.name]
  local a = k and k.a

  if not a then
    print(("autod: %s is not an automation any more"):format(q.name))
    return
  end

  print(("autod: %s runs, %s"):format(q.name, q.trigger))

  if a.script then return start_script(q, k) end

  auto.meanwhile = function() serve(false) end

  local run = automations.run(a, q.found, function(i, step)
    print(("autod: %s step %d %s - %s%s"):format(q.name, i, step.said, step.ok and "ok" or "failed",
          step.why and (": " .. step.why) or ""))
    serve(false)
  end, q.trigger, function(i)
    running = { name = q.name, step = i }
  end)

  running = nil
  auto.meanwhile = nil

  ended(q.name, k, run)
end

control = sys.endpoint()

if control then fs.send("/Running", { type = "register", name = "autod" }, control) end

local function answer(req)
  if req.type == "run" then
    local name = tostring(req.name or "")

    if not (known[name] and known[name].a) then
      return { ok = false, error = name .. " is not an automation here" }
    end

    queued(name, {}, "by hand")
    return { ok = true }
  elseif req.type == "status" then
    local out = {}

    for name, k in pairs(known) do
      out[#out + 1] = { name = name, on = k.a and k.a.on ~= false, kind = k.a and k.a.when.kind,
                        next_at = k.next_at, bad = k.bad, failing = k.failing,
                        last_ok = k.last_run and k.last_run.ok, last_why = k.last_run and k.last_run.why }
    end

    table.sort(out, function(x, y) return x.name < y.name end)

    local now = running

    for _, s in pairs(scripts) do now = now or { name = s.name, step = s.done or 0 } end

    return { ok = true, automations = out, running = now }
  elseif req.type == "reload" then
    reload(false)
    return { ok = true }
  elseif req.type == "script_start" or req.type == "script_step" or req.type == "script_done" then
    -- From a script's own process alone, as the kernel says.
    local from = sys.sender()
    local s = from and scripts[from.id]

    if not s then return { ok = false, error = "it is not a script autod started" } end

    if req.type == "script_start" then return { ok = true, found = s.found } end

    if req.type == "script_done" then
      end_script(from.id, req.ok == true, req.why, math.tointeger(req.line))
      return { ok = true }
    end

    local steps = s.run.steps

    if #steps >= KEPT_STEPS then table.remove(steps, 1) end
    steps[#steps + 1] = { said = tostring(req.said), ok = req.ok == true, why = req.why, ms = req.ms }
    s.done = (s.done or 0) + 1
    print(("autod: %s step %d %s - %s%s"):format(s.name, s.done, tostring(req.said), req.ok and "ok" or "failed",
          req.why and (": " .. tostring(req.why)) or ""))
    return { ok = true }
  end

  return { ok = false, error = "autod answers run, status and reload" }
end

-- Whoever asked, answered; `wait` ticks for the first, or none.
function serve(wait)
  if not control then
    if wait then sys.sleep(wait) end
    return
  end

  local req, who = sys.receive(control, not wait, wait or nil)

  while req do
    if type(req) == "table" and req.pulse then
      -- News, from nobody to answer: mail arrived, or a folder changed.
      if req.code == arrived.CODE then
        mail_due = true
      elseif req.code == CHAT_CODE then
        chat_due = true
      elseif by_folder_code[req.code] then
        local name = by_folder_code[req.code]
        local k = known[name]

        if k and k.a and k.a.on ~= false and k.seen then folder_look(name, k) end
      end
    else
      pcall(sys.reply, who, answer(type(req) == "table" and req or {}))
    end

    req, who = sys.receive(control, true)
  end
end

print("autod: watching " .. automations.DIR)
reload(true)
subscribe()
chat_watch()

local looked_at = sys.ticks()

while true do
  while #queue > 0 do run_one(table.remove(queue, 1)) end

  -- A script's process is looked at while there is one, and otherwise
  -- this sleeps until something is due.
  serve(next(scripts) and math.min(sleep_ticks(), tick_hz // 4) or sleep_ticks())
  watch_scripts()

  if mail_due then take_mail() end
  if chat_due then take_chat() end

  if (sys.ticks() - looked_at) / counter_hz >= LOOK_SECONDS then
    looked_at = sys.ticks()
    reload(false)
    look()
  end

  due()
end
