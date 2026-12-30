-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Servers and drivers, from Lua: `/Services`, init's door (`docs/restart.md`
-- step 3; the shape is `user/include/serviceproto.h`).
--
--   local services = use("/Kosmos/Libraries/services.lua")
--   for _, s in ipairs(services.list()) do print(s.name, s.running) end
--   services.restart("net")
--
-- Only a program handed `/Services` reaches it: one the image serves that
-- declares `kosmos: needs services`. `service` at the prompt is the first
-- user, the Services application the next.

local services = {}

local REQUEST, REPLY = "<I4I4c24", "<I4I4I4I4I4I4I4I4c24c48"

assert(#string.pack(REQUEST, 0, 0, "") == 32 and
       #string.pack(REPLY, 0, 0, 0, 0, 0, 0, 0, 0, "", "") == 104,
       "serviceproto.h and services.lua disagree")

local OP_LIST, OP_STOP, OP_START, OP_RESTART = 1, 2, 3, 4

local ERRORS = {
  [1] = "no such row",
  [2] = "no server or driver of that name - `service` lists them",
  [3] = "it is already running",
  [4] = "it is not running",
  [5] = "it could not be started",
  [6] = "init did not understand the request",
}

local function text(s)
  return (s:gsub("%z.*$", ""))
end

local function ask(op, index, name)
  local name_ = tostring(name or "")

  if #name_ > 24 then return nil, "a name is at most 24 letters" end

  local reply, why = fs.raw("/Services", string.pack(REQUEST, op, index or 0, name_),
                            nil, "services")

  if not reply then return nil, tostring(why) end
  if #reply ~= 104 then return nil, "init sent a reply of the wrong size" end

  local status, flags, process, deaths, minute, up, count, left_off, n, what =
    string.unpack(REPLY, reply)
  local row = {
    name = text(n), what = text(what), process = process, deaths = deaths,
    deaths_minute = minute, up_seconds = up, count = count, left_off = left_off,
    running = flags & 1 ~= 0, back = flags & 2 ~= 0,
    stopped = flags & 4 ~= 0, gave_up = flags & 8 ~= 0,
    left_out = flags & 16 ~= 0,
  }

  if status ~= 0 then return nil, ERRORS[status] or ("error " .. status), row end
  return row
end

-- Every server and driver init started, in the order it started them.
function services.list()
  local out, i = {}, 0

  while true do
    local row, why, last = ask(OP_LIST, i)

    if not row then
      if last and i >= last.count then return out end
      return nil, why
    end

    out[#out + 1] = row
    i = i + 1
  end
end

-- How many times one failed and was not started again, since the computer
-- started: one short question, to learn whether the list is worth asking for.
function services.left_off()
  local row, why = ask(OP_LIST, 0)

  return row and row.left_off, why
end

function services.stop(name) return ask(OP_STOP, 0, name) end
function services.start(name) return ask(OP_START, 0, name) end
function services.restart(name) return ask(OP_RESTART, 0, name) end

return services
