-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Says how the machine is in one sentence, from its readings.
--
--   local verdict = use("/Kosmos/Libraries/sysmon/verdict.lua")
--   local v = verdict.of(S:facts())
--   v.title, v.words       -- "Memory is nearly full", "llm is using 25.8 GB of 31.8 GB"
--   v.part                 -- the page in trouble ("memory"), or nil
--   v.program              -- the program to show, a row of the sample's, or nil

local M = {}

M.BUSY = 70            -- per cent of the processor that is working hard
M.BUSY_FOR = 10        -- seconds of it before it is said
M.FULL = 90            -- per cent of memory
M.EMPTY = 10           -- per cent of the battery

-- Megabytes as gigabytes, "25.8 GB".
local function gb(mb) return ("%.1f GB"):format(mb / 1024) end

-- Whether memory is over its limit.
function M.full(f)
  return (f.total_mb or 0) > 0 and (f.used_mb or 0) * 100 > M.FULL * f.total_mb
end

-- How long the machine has been up, "Up 2 h 14 min".
function M.up(seconds)
  local minutes = (seconds or 0) // 60

  if minutes < 60 then return ("Up %d min"):format(minutes) end
  return ("Up %d h %d min"):format(minutes // 60, minutes % 60)
end

-- What a program is called on screen: the kernel's own work is Nebula's.
function M.name_of(program)
  return program.id == 0 and "Nebula" or program.name
end

--
-- The first of these that is true, the most pressing first. `f` holds
-- `hot`, `used_mb`, `total_mb`, `battery`, `charging`, `slow`, `hard_s`,
-- `busiest`, `biggest` and `up_s`; what the machine does not measure is nil.
--
function M.of(f)
  if f.hot then
    return { title = "The processor is too hot and has slowed down", part = "heat",
             program = f.busiest,
             words = f.busiest and M.name_of(f.busiest) .. " is using the processor most" or "" }
  end

  if M.full(f) then
    local big = f.biggest
    local all = gb(f.total_mb)

    return { title = "Memory is nearly full", part = "memory", program = big,
             words = big and ("%s is using %s of %s"):format(M.name_of(big), gb(big.bytes / 1048576), all)
                     or ("%s of %s in use"):format(gb(f.used_mb), all) }
  end

  if f.battery and f.battery < M.EMPTY and not f.charging then
    return { title = "The battery is nearly empty", part = "heat", words = ("%d%% left"):format(f.battery) }
  end

  if f.slow then return { title = "The disk is slow to answer", part = "disks", words = f.slow } end

  if (f.hard_s or 0) >= M.BUSY_FOR then
    return { title = "Working hard, and fine", program = f.busiest,
             words = f.busiest and M.name_of(f.busiest) .. " is using most of the processor" or "" }
  end

  return { title = "Everything is fine", words = M.up(f.up_s) }
end

return M
