-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Which Kosmos this computer starts, and putting a new one on its stick.
-- kosmos: needs update
--
--   system                    how it stands
--   system install FOLDER     the new Kosmos in that folder: kosmos.bin,
--                             system.txt and system.sig (`docs/selfupdate.md`)
--   system back               the one from before, at the next start
--
-- `system started [desktop]` runs by itself at every start from a stick: once
-- Kosmos is up the start is written down as finished, and a new Kosmos is the
-- one to start from then on.
--

local update = use("/Kosmos/Libraries/selfupdate.lua")
local words = {}

for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

local function finish(ok, why, done)
  if ok then ok, why = update.wait() end

  print("system: " .. (ok and done or "not done: " .. tostring(why)))
end

if words[1] == "install" and words[2] then
  local files = use("/Kosmos/Libraries/files.lua")
  local folder = table.concat(words, " ", 2)
  local statement = fs.read(files.join(folder, "system.txt"))
  local signature = fs.read(files.join(folder, "system.sig"))

  if type(statement) ~= "string" or type(signature) ~= "string" then
    print("system: no system.txt and system.sig in " .. folder)
    return
  end

  local ok, why = update.install(files.join(folder, "kosmos.bin"), statement, signature)

  finish(ok, why, "the new Kosmos is on the stick, for the next start")
elseif words[1] == "back" then
  local ok, why = update.back()

  finish(ok, why, "the Kosmos from before is the next to start")
elseif words[1] == "started" then
  local wmproto = words[2] == "desktop" and use("/Kosmos/Libraries/wmproto.lua")
  local second = sys.info().tick_hz or 250

  -- Up for ten seconds on end, and with a desktop, one with a window.
  local up = 0

  for _ = 1, 600 do
    local list = wmproto and wmproto.windows()

    up = (not wmproto or list and list.windows and #list.windows > 0) and up + 1 or 0
    if up > 10 then break end
    sys.sleep(second)
  end

  if up <= 10 then
    print("system: the desktop did not come up")
    return
  end

  update.wait()                         -- something else may be asking of the stick
  local ok, why = update.started()      -- the update server says how it went

  if not ok then print("system: this start could not be written down: " .. tostring(why)) end
elseif not words[1] then
  local r, why = update.state()

  if not r then print("system: " .. why) return end

  print(("Kosmos %s, %s"):format(sys.build().version,
        r.place == 0 and "started from the network or from a stick with one place"
        or ("started from place %d on the stick"):format(r.place)))

  if r.back then print("A new Kosmos was started and did not reach the desktop. This is the one from before.") end
  if r.phase == "writing" then print(("Writing a new one: %d%%"):format(r.done * 100 // math.max(1, r.total))) end
  if r.phase == "checking" then print("At work.") end
  if r.phase == "failed" then print("The last update was not done: " .. r.why) end
  if r.trying ~= 0 then print("A new one starts next, from place " .. r.trying .. ".") end
else
  print("system: install FOLDER, back, or nothing for how it stands")
end
