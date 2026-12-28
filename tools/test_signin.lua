-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a reply says of the network it came over: the internet, a sign-in
-- page, or neither (`user/lib/signin.lua`).

local function load(path) return dofile("user/lib/" .. path:match("[^/]+$")) end

function use(path)
  if path:find("http.lua", 1, true) then
    return { parse = function(reply)
      return tonumber(reply:match("^HTTP/%d%.%d%s+(%d%d%d)")) or 200, "",
             reply:match("\r\n\r\n(.*)$") or reply
    end }
  end

  return load(path)
end

local signin = load("signin.lua")
local failed = 0

for _, case in ipairs{
  { "online", "HTTP/1.1 200 OK\r\n\r\nNetworkManager is online\n" },
  { "signin", "HTTP/1.1 200 OK\r\n\r\n<html>Welcome to our cafe</html>" },
  { "signin", "HTTP/1.1 200 OK\r\n\r\n" },
  { "signin", "HTTP/1.1 302 Found\r\nLocation: http://10.0.0.1/login\r\n\r\n" },
  { "signin", "HTTP/1.1 511 Network Authentication Required\r\n\r\n" },
  { nil, "HTTP/1.1 404 Not Found\r\n\r\nNetworkManager is online" },
  { nil, "HTTP/1.1 503 Service Unavailable\r\n\r\n" },
  { nil, nil },
} do
  local got = signin.verdict(case[2])

  if got ~= case[1] then
    failed = failed + 1
    print(("FAIL: %q gave %s rather than %s"):format(tostring(case[2]), tostring(got), tostring(case[1])))
  end
end

if failed > 0 then os.exit(1) end
print("PASS: 8 replies read as the internet, a sign-in page or neither")
