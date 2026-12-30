-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Kosmos updating itself (`docs/selfupdate.md`): what `/Devices/update` is
-- asked, for `system`, `pkg` and Packages. The server checks what it is
-- given; nothing here is trusted by it.
--
--   local update = use("/Kosmos/Libraries/selfupdate.lua")
--   update.state()                        how it stands, or nil and why
--   update.install(path, statement, signature)
--                                         a Kosmos in a file put on the stick;
--                                         true once it is at work, or nil, why
--   update.wait(progress)                 until the work ends: true, or nil, why
--   update.back()                         the Kosmos from before starts next
--   update.started()                      the desktop is up: this one is kept
--

local M = {}

-- `updateproto.h`.
local HEAD = "<I4I4I8c64c512"
local REPLY = "<I4I4I8I8I4I4I4I4"
local STATE, INSTALL, BACK, UP = 1, 2, 3, 4

M.PHASES = { [0] = "idle", "checking", "writing", "ready", "failed" }

M.ERRORS = {
  "a question it does not know",
  "it is at work on another",
  "no stick here has room for a second Kosmos; write it once more from a computer",
  "there is not enough memory",
  "it is not signed by Kosmos",
  "it does not say what it is",
  "it is for another kind of processor",
  "it is older than this one",
  "it is damaged: its bytes are not the ones it names",
  "it is larger than its place on the stick",
  "the stick could not be read",
  "the stick could not be written",
  "the stick does not hold what was written to it",
  "there is no whole Kosmos from before on the stick",
  "this program may not say so",
}

local function ask(op, bytes, statement, signature, region)
  local ok, reply, why = pcall(fs.raw, "/Devices/update",
                               string.pack(HEAD, op, #(statement or ""), bytes or 0,
                                           signature or "", statement or ""), region, "update")

  if not ok or type(reply) ~= "string" or #reply < string.packsize(REPLY) then
    return nil, tostring(not ok and reply or why or "this program may not update Kosmos")
  end

  local r = {}

  r.error, r.phase, r.done, r.total, r.place, r.good, r.trying, r.back = string.unpack(REPLY, reply)
  r.phase = M.PHASES[r.phase] or "idle"
  r.back = r.back ~= 0

  if r.error ~= 0 and op ~= STATE then return nil, M.ERRORS[r.error] or ("error " .. r.error) end

  r.why = r.error ~= 0 and (M.ERRORS[r.error] or ("error " .. r.error)) or nil
  return r
end

function M.state() return ask(STATE) end
function M.back() return ask(BACK) end
function M.started() return ask(UP) end

-- The signature as it is written, 128 hexadecimal digits, in bytes.
local function bytes_of(hex)
  hex = tostring(hex or ""):gsub("%s+", "")

  if #hex ~= 128 or hex:find("[^%x]") then return nil end

  return (hex:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end

function M.install(path, statement, signature)
  local size = (fs.getattr(path) or {}).size
  local sig = bytes_of(signature)

  if not sig or #statement > 512 then return nil, M.ERRORS[5] end
  if not size or size == 0 then return nil, "there is no " .. tostring(path) end

  local region = sys.memory((size + 4095) // 4096)

  if not region then return nil, M.ERRORS[4] end

  local at = 0

  while at < size do
    local got, why = fs.read_into(path, region, at, size - at)

    if not got or got == 0 then
      sys.destroy(region)
      return nil, "it could not be read: " .. tostring(why)
    end

    at = at + got
  end

  local r, why = ask(INSTALL, size, statement, sig, region)

  sys.destroy(region)
  return r and true or nil, why
end

function M.wait(progress)
  local nap = math.max(1, (sys.info().tick_hz or 250) // 4)

  while true do
    local r, why = M.state()

    if not r then return nil, why end
    if r.phase == "failed" then return nil, r.why end
    if r.phase ~= "checking" and r.phase ~= "writing" then return true end
    if progress then progress(r) end

    sys.sleep(nap)
  end
end

return M
