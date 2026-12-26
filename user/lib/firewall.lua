-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The firewall: `/Network/Firewall`, `firewalld` (`docs/firewall.md`,
-- `user/include/fwproto.h`).
--
--   local firewall = use("/Kosmos/Libraries/firewall.lua")
--   firewall.status(since)      { on, ping, guard, cut, home, here, ... }
--   firewall.set{ on = true }   any of on, ping, guard and cut
--   firewall.network(home)      the network it is on made Home or Public
--   firewall.vpn(home)          and the VPN's
--   firewall.programs()         each { file, reach, chosen, port, running }
--   firewall.program(file, reach, chosen)
--                               who may reach it: "nobody", "chosen",
--                               "local" or "anyone"
--   firewall.find("sshd")       the file a short name means
--   firewall.blocks()           each { address, left }
--   firewall.block(address), firewall.unblock(address)
--   firewall.activity(most)     who was stopped, the newest first
--   firewall.clear()            that forgotten
--   firewall.reset()            settings that cannot be read, put aside
--
-- Addresses are four bytes, as `ipv4.bytes` makes them. A call that fails
-- returns nil and why. Only a program the image serves that declares
-- `kosmos: needs firewall` has the door.

local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local M = {}

local HEAD, CHOSEN_MAX = "<I4I4I4I4I4I4c4I4c128", 256
local REPLY = "<" .. ("I4"):rep(13) .. "c4I8c40c40c128"
local REPLY_BYTES = 1296
local OP = { status = 1, flags = 2, network = 3, program = 4, block = 5, unblock = 6,
             programs = 7, blocks = 8, activity = 9, clear = 10, reset = 11 }
local FLAG = { on = 1, ping = 2, guard = 4, cut = 8 }
local KIND = { [0] = "none", "cable", "wifi", "vpn" }
local REACH = { [0] = "nobody", "chosen", "local", "anyone" }
local WHY = { "closed", "blocked", "public", "nobody", "chosen", "outside", "unused", "passwords" }
local REACH_NUMBER = {}

for n, word in pairs(REACH) do REACH_NUMBER[word] = n end

M.ERRORS = {
  [1] = "the firewall did not understand that",
  [2] = "that is not something the firewall can be told",
  [3] = "there is no more",
  [4] = "this computer is not on a network",
  [5] = "there is no memory for that",
  [6] = "the firewall's settings cannot be read",
}
local THE_END = M.ERRORS[3]

local function cut(s) return (s:gsub("%z.*$", "")) end

local function network(bytes)
  local kind, length = bytes:byte(1, 2)
  local name = bytes:sub(9, 8 + length)

  return { kind = KIND[kind] or "none", name = kind == 3 and ipv4.text(name) or name,
           router = bytes:sub(3, 8) }
end

local function ask(op, q)
  q = q or {}

  if #(q.program or "") > 127 or #(q.chosen or {}) > CHOSEN_MAX then return nil, M.ERRORS[2] end

  local chosen = table.concat(q.chosen or {})
  local bytes = string.pack(HEAD, op, q.flags or 0, q.mask or 0, q.value or 0, q.index or 0,
                            #chosen // 4, q.address or "\0\0\0\0", 0, q.program or "")
                .. chosen .. ("\0"):rep(CHOSEN_MAX * 4 - #chosen)
  local ok, reply, why = pcall(fs.raw, "/Network/Firewall", bytes, nil, "firewall")

  if not ok or type(reply) ~= "string" or #reply < REPLY_BYTES then
    return nil, tostring(not ok and reply or why or "this program was not handed the firewall")
  end

  local r, at = {}, nil

  r.error, r.flags, r.home, r.vpn_home, r.stopped, r.addresses, r.line, r.count, r.port, r.ports,
    r.datagrams, r.left, r.running, r.address, r.at, r.here, r.vpn, r.program, at =
      string.unpack(REPLY, reply)

  if r.error ~= 0 then return nil, M.ERRORS[r.error] or ("error " .. r.error) end

  r.program = cut(r.program)
  r.rest = reply:sub(at)
  return r
end

-- Every row of a list, up to `most`.
local function rows(op, most, make)
  local list = {}

  while #list < (most or math.huge) do
    local r, why = ask(op, { index = #list })

    if not r then
      if why ~= THE_END then return nil, why end
      break
    end

    list[#list + 1] = make(r)
  end

  return list
end

local function status(r, why)
  if not r then return nil, why end

  return { on = r.flags & FLAG.on ~= 0, ping = r.flags & FLAG.ping ~= 0,
           guard = r.flags & FLAG.guard ~= 0, cut = r.flags & FLAG.cut ~= 0,
           home = r.home ~= 0, vpn_home = r.vpn_home ~= 0,
           here = network(r.here), vpn = network(r.vpn),
           stopped = r.stopped, addresses = r.addresses,
           line = r.line ~= 0 and r.line or nil }
end

-- How it stands, and what was refused since `since`, seconds since 1970.
function M.status(since) return status(ask(OP.status, { value = since })) end

function M.set(what)
  local flags, mask = 0, 0

  for name, on in pairs(what) do
    mask = mask | FLAG[name]
    if on then flags = flags | FLAG[name] end
  end

  return status(ask(OP.flags, { flags = flags, mask = mask }))
end

function M.network(home) return status(ask(OP.network, { value = home and 1 or 0 })) end
function M.vpn(home) return status(ask(OP.network, { value = home and 1 or 0, index = 1 })) end

function M.programs()
  return rows(OP.programs, nil, function(r)
    local chosen = {}

    for i = 1, r.count do chosen[i] = r.rest:sub(i * 4 - 3, i * 4) end

    return { file = r.program, reach = REACH[r.flags], chosen = chosen, port = r.port,
             datagrams = r.datagrams ~= 0, running = r.running ~= 0 }
  end)
end

function M.program(file, reach, chosen)
  if not REACH_NUMBER[reach] then return nil, M.ERRORS[2] end

  return status(ask(OP.program, { program = file, value = REACH_NUMBER[reach],
                                  chosen = reach == "chosen" and chosen or nil }))
end

-- A program's short name: its file's, without the ending.
function M.name(file) return (file:match("([^/]+)$") or file):gsub("%.lua$", "") end

function M.find(name)
  if name:sub(1, 1) == "/" then return name end

  for _, p in ipairs(M.programs() or {}) do
    if M.name(p.file) == name then return p.file end
  end

  for _, dir in ipairs({ "/Kosmos/Programs/", "/Kosmos/Apps/" }) do
    if fs.getattr(dir .. name .. ".lua") then return dir .. name .. ".lua" end
  end

  return name == "smbd" and name or nil
end

function M.blocks()
  return rows(OP.blocks, nil, function(r)
    return { address = r.address, left = r.left ~= 0 and r.left or nil }
  end)
end

function M.block(address) return status(ask(OP.block, { address = address })) end
function M.unblock(address) return status(ask(OP.unblock, { address = address })) end

function M.activity(most)
  return rows(OP.activity, most, function(r)
    return { at = r.at, address = r.address, why = WHY[r.flags] or "closed", count = r.count,
             port = r.port, ports = r.ports, program = r.program ~= "" and r.program or nil }
  end)
end

function M.clear() return ask(OP.clear) ~= nil end
function M.reset() return status(ask(OP.reset)) end

-- Who may reach a program, in words.
M.REACH_WORDS = { nobody = "Nobody", chosen = "Chosen computers", ["local"] = "Local network",
                  anyone = "Anyone" }

-- Why somebody was stopped, as a sentence. `service` is the program's name.
function M.why(e, service)
  if e.why == "blocked" then return "This address is blocked" end
  if e.why == "public" then return "This is a Public network" end
  if e.why == "passwords" then return e.count .. " wrong passwords; blocked for 15 minutes" end
  if e.why == "unused" then
    return e.ports > 1 and "Looked for a way in; nothing answered" or "Nothing answers there"
  end
  if e.why == "nobody" then return service .. " is for nobody" end
  if e.why == "chosen" then return service .. " is only for chosen computers" end
  if e.why == "outside" then
    return service and service .. " is only for the local network"
           or "Only the local network may ask"
  end

  return "Nothing was let in"
end

return M
