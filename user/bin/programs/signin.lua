-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network wifi
-- kosmos: name Wi-Fi
-- kosmos: icon network
-- kosmos: folders none
--
-- signin: whether the Wi-Fi network joined has a sign-in page.
--
--   signin          says so in a notification, with a button that opens it
--   signin open     opens the page in JetSki
--
-- The Deskbar starts it each time an open network is joined.

local signin = use("/Kosmos/Libraries/signin.lua")
local wifi = use("/Kosmos/Libraries/wifi.lua")

if args == "open" then
  local ok, why = use("/Kosmos/Libraries/weblink.lua").open(signin.address())

  print("signin: " .. (ok and "the page asked for in JetSki" or tostring(why)))
  return
end

local second = (sys.info() or {}).tick_hz or 250

local function joined()
  local s = wifi.state()

  return s and s.state == "connected" and s.joined and s.joined.ssid
end

-- The address takes a moment after the join, so it asks a few times.
local ssid = joined()

for _ = 1, 10 do
  if not ssid or joined() ~= ssid then
    print("signin: this machine is not on a Wi-Fi network")
    return
  end

  local info = fs.net_info("/Network") or {}

  if info.iface == "wired" then
    print("signin: the cable is in use")
    return
  end

  local found = info.address and signin.ask()

  if found == "online" then
    print("signin: " .. ssid .. " reaches the internet")
    return
  end

  if found == "signin" then
    use("/Kosmos/Libraries/notify.lua").post{
      title = ("%s needs you to sign in"):format(ssid),
      body = "It has a page to fill in before you can use the internet.",
      actions = { { "Sign in", "signin open" } },
    }
    print("signin: " .. ssid .. " has a sign-in page")
    return
  end

  sys.sleep(2 * second)
end

print("signin: nothing answered on " .. ssid)
