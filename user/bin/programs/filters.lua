-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The filter lists that keep adverts and trackers out (`docs/adblock.md`).
-- kosmos: needs network
-- kosmos: folders Settings/Filters, Preferences/filterlists
--
--   filters                       each list, its rules, when it was fetched
--   filters update                every list that is on, fetched
--   filters update easylist       that one
--   filters update --due          those whose time has come
--   filters update ... --report /Temporary/x.txt     what it says, written there too
--   filters test ADDRESS [PAGE]   whether it is blocked, and by which filter
--   filters on | off easylist     a list turned on or off
--   filters add ADDRESS           another list, by its address
--   filters remove added-name

local lists = use("/Kosmos/Libraries/filterlists.lua")
local clock = use("/Kosmos/Libraries/clock.lua")

local words = use("/Kosmos/Libraries/files.lua").words(args)
local report, said = nil, {}

for i = #words - 1, 1, -1 do
  if words[i] == "--report" then
    report = table.remove(words, i + 1)
    table.remove(words, i)
  end
end

local function say(line)
  print(line)
  said[#said + 1] = line
  if report then fs.write(report, table.concat(said, "\n") .. "\n") end
end

local function show()
  local now = clock.now()

  local function when(t)
    return t and now and clock.relative(t, now.epoch) or "-"
  end

  print(("%-18s %-16s %8s  %-18s %s"):format("list", "name", "filters", "fetched", "again"))
  for _, l in ipairs(lists.all()) do
    print(("%-18s %-16s %8s  %-18s %s"):format(l.id, l.title, l.on and (l.rules or l.here and "yes" or "none") or "off",
                                               when(l.fetched), l.on and when(l.expires) or "-"))
  end
  if not lists.blocking() then print("blocking is off everywhere") end
end

local function update()
  local ids = {}

  if words[2] == "--due" then
    ids = lists.due()
  elseif words[2] then
    ids = { words[2] }
  else
    for _, l in ipairs(lists.all()) do
      if l.on then ids[#ids + 1] = l.id end
    end
  end

  local failed = false

  for _, id in ipairs(ids) do
    local ok, why = lists.update(id)

    if ok then
      say(("%s: %s"):format(id, ok == "new" and "fetched" or "not changed"))
    else
      failed = true
      say(("%s: %s"):format(id, tostring(why)))
    end
  end

  say(failed and "done failed" or "done ok")
end

local function test()
  local found = lists.test(words[2], words[3])
  local verdict = nil

  for _, f in ipairs(found) do
    if f.allows or not verdict then verdict = f end
    if f.allows then break end
  end

  if not verdict then
    print("not blocked")
  else
    print(("%s by %s: %s"):format(verdict.allows and "let through" or "blocked", verdict.list, verdict.filter))
  end

  for _, l in ipairs(lists.all()) do
    if l.on and l.here and not l.fetched then
      print(("couldn't look in %s; `filters update` fetches it"):format(l.title))
    end
  end
end

local function answer(ok, why)
  print(ok and "done" or "filters: " .. tostring(why))
end

local verb = words[1]

if not verb then show()
elseif verb == "update" then update()
elseif verb == "test" and words[2] then test()
elseif (verb == "on" or verb == "off") and words[2] then answer(lists.set(words[2], verb == "on"))
elseif verb == "add" and words[2] then answer(lists.add(words[2]))
elseif verb == "remove" and words[2] then answer(lists.remove(words[2]))
else print("filters [update [LIST] | test ADDRESS [PAGE] | on LIST | off LIST | add ADDRESS | remove LIST]") end
