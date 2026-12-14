-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What `timed` did, and asking it again (`docs/timesync.md` T3, T4).
--
--   local timesync = use("/Kosmos/Libraries/timesync.lua")
--   timesync.read()                -- the last result, as `timed` kept it
--   timesync.said(t, when)         -- that result as a sentence
--   timesync.ask()                 -- `timed` asks its server now
--
-- `timed` keeps its result in `/Home/Preferences/timesync`: `set` and
-- `asked` (seconds since 1970), `server`, `address`, `offset` (seconds the
-- clock moved), and `why` when it was not set.
--

local timesync = {}

timesync.FILE = "timesync"

-- The last result, or an empty table when there is none.
function timesync.read()
  return use("/Kosmos/Libraries/prefs.lua").read(timesync.FILE)
end

-- How far, said in the largest unit that fits: "0.4 s", "12 min",
-- "3 h 1 min", "18 days".
function timesync.span(seconds)
  if seconds < 60 then return ("%.1f s"):format(seconds) end

  local minutes = math.floor(seconds / 60 + 0.5)

  if minutes < 120 then return ("%d min"):format(minutes) end
  if minutes < 2 * 1440 then return ("%d h %d min"):format(minutes // 60, minutes % 60) end

  return ("%d days"):format(minutes // 1440)
end

-- The result as a sentence. `when`, given seconds since 1970, says the
-- moment; without it the moment is left out.
function timesync.said(t, when)
  if t.why then
    return ("Not set: %s"):format(t.why)
  elseif t.set then
    local off = t.offset or 0
    local how = math.abs(off) < 0.05 and "the clock was right"
                or ("the clock was %s %s"):format(timesync.span(math.abs(off)),
                                                   off >= 0 and "slow" or "fast")

    return ("%sfrom %s; %s"):format(when and (when(t.set) .. ", ") or "",
                                     t.server or "?", how)
  end

  return "Never"
end

-- `timed` asks its server now. True, or nil and why. It answers at once
-- and asks after, so a caller never waits on the network.
function timesync.ask()
  local ok, r = pcall(fs.send, "/Running/timed", { type = "now" })

  if ok and type(r) == "table" and r.ok then return true end

  return nil, ok and type(r) == "table" and r.error or "timed is not running"
end

return timesync
