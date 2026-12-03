-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A line typed at the console, read key by key: with its echo, or with
-- none for a password. `ssh` and `scp` ask with it.
--
--   local askline = use("/Kosmos/Libraries/askline.lua")
--   local yes = askline.read(say, true)        -- "yes", or nil
--   local password = askline.read(say, false)  -- nothing shown as it is typed
--
-- `say` is how the caller writes to its console: `ssh` in a grid turns a
-- newline into CR LF, and the line view takes it as it is.
--
-- Nil on Control-C, or on Control-D with nothing typed, so the caller ends
-- rather than sending an empty answer.

local askline = {}

local C = "/Devices/console"

function askline.read(say, echo)
  local got = ""

  while true do
    local bytes = fs.raw_keys(C)

    if not bytes then return nil end

    for k = 1, #bytes do
      local b = bytes:sub(k, k)

      if b == "\r" or b == "\n" then
        say("\n")
        return got
      elseif b == "\3" or (b == "\4" and got == "") then
        say("\n")
        return nil
      elseif b == "\127" or b == "\b" then
        if #got > 0 then
          got = got:sub(1, -2)
          if echo then say("\b \b") end
        end
      elseif b:byte() >= 32 then
        got = got .. b
        if echo then say(b) end
      end
    end
  end
end

return askline
