-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- setaside: tells a person that a part of the system failed and was left
-- off, and starts it again when asked (`docs/restart.md`, step 6, H3).
--
--   setaside           started with the desktop
--   setaside NAME      what the message's Try Again runs
--   setaside all       every part left out of a start after one that did not
--                      finish (*An unfinished start* there)
--
-- kosmos: needs services
-- kosmos: folders none

local NAME = "setaside"
local WAIT = 5                          -- seconds between two looks

local wanted = tostring(args or ""):match("%S+")

if wanted then
  local reply, why = fs.send("/Running/" .. NAME, { type = "again", name = wanted })

  print(("setaside: %s: %s"):format(wanted, reply and "started again" or tostring(why)))
  return
end

local services = use("/Kosmos/Libraries/services.lua")
local notify = use("/Kosmos/Libraries/notify.lua")

-- What a person calls each one, by the name of its process.
local WORDS = {
  e1000 = "The Ethernet adapter", r8169 = "The Ethernet adapter", tg3 = "The Ethernet adapter",
  net = "The network", iwx = "Wi-Fi", wifid = "Wi-Fi", bluetooth = "Bluetooth", xhci = "USB",
  audio = "Sound", intelgpu = "The graphics chip", backlight = "The screen's brightness",
  smbd = "File sharing", smbfs = "Shared folders on other computers", wgd = "The VPN",
  firewalld = "The firewall", mdnsd = "Finding other computers", tiles = "The map's pictures",
  llm = "Models on this computer", drives = "Drives", ntfs = "Windows drives",
  updated = "Updating Kosmos",
}

local control = sys.endpoint()
local reply = fs.send("/Running", { type = "register", name = NAME }, control)

if not (reply and reply.ok) then
  print("setaside: it is already running")
  return
end

local told = {}                         -- by name: the deaths it was told at, the message

local function called(s)
  return WORDS[s.name] or s.what:gsub("^%l", string.upper)
end

-- What a careful start leaves out, in the order offered: the word on the
-- button, how the message names it, and the drivers it is made of.
local PARTS = {
  { "Wi-Fi", "Wi-Fi", { "iwx", "wifid" } }, { "Sound", "sound", { "audio" } },
  { "Bluetooth", "Bluetooth", { "bluetooth" } }, { "Graphics", "the graphics chip", { "intelgpu" } },
  { "Brightness", "the brightness", { "backlight" } },
}
local careful                           -- the message about them, by number

-- The parts still left out, of the services `all`.
local function left_out(all)
  local out, parts = {}, {}

  for _, s in ipairs(all) do out[s.name] = s.left_out end

  for _, p in ipairs(PARTS) do
    for _, name in ipairs(p[3]) do
      if out[name] then parts[#parts + 1] = p break end
    end
  end

  return parts
end

-- One message for all of them, whose button offers the first.
local function tell_careful(all)
  local parts, names = left_out(all), {}

  if careful then notify.remove(careful) careful = nil end
  if #parts == 0 then return end

  for i, p in ipairs(parts) do names[i] = p[2] end

  local list = table.concat(names, ", ", 1, #names - 1)

  list = (list ~= "" and list .. " and " or "") .. names[#names]
  careful = notify.post{ title = "The last start did not finish",
                         body = ("Kosmos left these off, since one may be the cause: %s."):format(list),
                         alert = true, urgent = true,
                         actions = { { "Try " .. parts[1][1], NAME .. " " .. parts[1][3][1] },
                                     #parts > 1 and { "Try All", NAME .. " all" } or nil } }
  print("setaside: told you these stay off: " .. list)
end

local function tell(s)
  local body = s.back and "It failed several times, so Kosmos turned it off. Everything else keeps working."
               or "It failed, and stays off until you restart the computer. Everything else keeps working."
  local id = notify.post{ title = ("%s stopped working"):format(called(s)),
                          body = body, alert = true, urgent = true,
                          actions = s.back and { { "Try Again", NAME .. " " .. s.name } } or nil }

  told[s.name] = { deaths = s.deaths, id = id }
  print("setaside: told you " .. s.name .. " stays off")
end

local function forget(name)
  local t = told[name]

  if t and t.id then notify.remove(t.id) end
  told[name] = nil
end

local function look()
  local all = services.list() or {}

  for _, s in ipairs(all) do
    local off = not s.running and not s.stopped and not s.left_out
                and s.deaths > 0 and (s.gave_up or not s.back)

    if off and (not told[s.name] or told[s.name].deaths ~= s.deaths) then
      forget(s.name)
      tell(s)
    end
  end

  if #left_out(all) > 0 and not careful then tell_careful(all) end
end

local function start(names)
  for _, name in ipairs(names) do
    local row, why = services.start(name)

    if not row then return { ok = false, error = why } end
    forget(name)
  end

  return { ok = true }
end

-- Only what was left off or left out: nothing else is started from here.
local function again(name)
  local all = services.list() or {}

  for _, p in ipairs(left_out(all)) do
    if name == "all" or name == p[3][1] then
      local names = {}

      for _, s in ipairs(all) do
        for _, n in ipairs(p[3]) do
          if s.name == n and s.left_out then names[#names + 1] = n end
        end
      end

      local reply = start(names)

      if name ~= "all" or not reply.ok then
        tell_careful(services.list() or {})
        return reply
      end
    end
  end

  if name == "all" and careful then
    tell_careful(services.list() or {})
    return { ok = true }
  end

  for _, s in ipairs(all) do
    if s.name == name and s.gave_up and not s.running then return start{ name } end
  end

  return { ok = false, error = "it is not off" }
end

local tick_hz = (sys.info() or {}).tick_hz or 250
local seen = 0

while true do
  local count = services.left_off()

  if count and count ~= seen then
    seen = count
    look()
  end

  local req, who = sys.receive(control, false, WAIT * tick_hz)

  if type(req) == "table" and who then
    pcall(sys.reply, who, req.type == "again" and again(tostring(req.name))
                          or { ok = false, error = NAME .. " understands only `again`" })
  end
end
