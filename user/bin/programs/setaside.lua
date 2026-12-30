-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- setaside: tells a person that a part of the system failed and was left
-- off, and starts it again when asked (`docs/restart.md`, step 6, H3).
--
--   setaside           started with the desktop
--   setaside NAME      what the message's Try Again runs
--
-- kosmos: needs services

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

local function tell(s)
  local body = s.back and "It failed several times, so Kosmos turned it off. Everything else keeps working."
               or "It failed, and stays off until the computer is restarted. Everything else keeps working."
  local id = notify.post{ title = (WORDS[s.name] or s.what:gsub("^%l", string.upper)) .. " stopped working",
                          body = body, alert = true, urgent = true,
                          actions = s.back and { { "Try Again", NAME .. " " .. s.name } } or nil }

  told[s.name] = { deaths = s.deaths, id = id }
  print("setaside: told that " .. s.name .. " is left off")
end

local function forget(name)
  local t = told[name]

  if t and t.id then notify.remove(t.id) end
  told[name] = nil
end

local function look()
  for _, s in ipairs(services.list() or {}) do
    local off = not s.running and not s.stopped and s.deaths > 0 and (s.gave_up or not s.back)

    if off and (not told[s.name] or told[s.name].deaths ~= s.deaths) then
      forget(s.name)
      tell(s)
    end
  end
end

-- Only what was left off for failing: nothing else is started from here.
local function again(name)
  for _, s in ipairs(services.list() or {}) do
    if s.name == name and s.gave_up and not s.running then
      local row, why = services.start(name)

      if row then forget(name) end
      return { ok = row ~= nil, error = why }
    end
  end

  return { ok = false, error = "it is not left off" }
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
                          or { ok = false, error = "only `again` is asked of " .. NAME })
  end
end
