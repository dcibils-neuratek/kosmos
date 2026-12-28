-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Whether an open Wi-Fi network wants its sign-in page seen first, as a
-- cafe's or a hotel's does.
--
--   local signin = use("/Kosmos/Libraries/signin.lua")
--   signin.ask()            -> "online", "signin", or nil when neither is sure
--   signin.verdict(reply)   -> the same, from a reply `http.get` gave
--   signin.address()        the page asked for, which such a network answers
--                           with its own
--
-- The page asked for is GNOME's, which says one known line. It is asked over
-- plain HTTP, since a network can only answer that in another's place.

local http = use("/Kosmos/Libraries/http.lua")

local signin = {}

local ADDRESS = "http://nmcheck.gnome.org/check_network_status.txt"
local EXPECTED = "NetworkManager is online"

-- `opt/kosmos/signin` names another page, for the suites.
function signin.address()
  return sys.boot and sys.boot("opt/kosmos/signin") or ADDRESS
end

-- The expected line is the internet. Another page, a redirect or 511
-- (RFC 6585) is the network's own answer. An error says neither.
function signin.verdict(reply)
  if not reply then return nil end

  local status, _, body = http.parse(reply)

  if status == 200 then
    return body:sub(1, #EXPECTED) == EXPECTED and "online" or "signin"
  end

  if status >= 300 and status < 400 or status == 511 then return "signin" end

  return nil
end

function signin.ask()
  return signin.verdict((http.get(signin.address(), { quiet = 8 })))
end

return signin
