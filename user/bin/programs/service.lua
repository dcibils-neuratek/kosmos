-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- service: the system's servers and drivers - listed, stopped, started and
-- restarted.
--
--   service                  every one, running or not
--   service restart net
--   service stop wgd         stays stopped until started
--   service start wgd
--
-- kosmos: needs services
-- kosmos: folders none
--
-- **Asked of init** (`docs/restart.md`, step 3), which started every one of
-- them and holds how. A server is named as `ps` and `kill` name it. Not
-- `restart`, which restarts the machine.

local services = use("/Kosmos/Libraries/services.lua")
local verb, name = tostring(args or ""):match("^%s*(%S*)%s*(%S*)")

local function age(s)
  if s < 60 then return s .. " s" end
  if s < 3600 then return (s // 60) .. " min" end
  return (s // 3600) .. " h"
end

if verb == "" or verb == "list" then
  local all, why = services.list()

  if not all then
    print("service: " .. tostring(why))
    return
  end

  print(("%-14s %-8s %6s %8s  %-7s %s"):format("NAME", "STATE", "PID", "UP", "DEATHS", "WHAT"))

  for _, s in ipairs(all) do
    local state = s.running and "running" or s.stopped and "stopped"
                  or s.left_out and "left out" or s.gave_up and "gave up" or "ended"

    print(("%-14s %-8s %6s %8s  %-7s %s%s"):format(
      s.name ~= "" and s.name or "?", state, s.running and s.process or "-",
      s.running and age(s.up_seconds) or "-",
      s.deaths_minute > 0 and (s.deaths .. " (" .. s.deaths_minute .. ")") or tostring(s.deaths),
      s.what, s.back and "" or "  (does not come back yet)"))
  end
  return
end

local act = ({ restart = services.restart, stop = services.stop, start = services.start })[verb]

if not act or name == "" then
  print("usage: service [restart | stop | start <name>]   `service` lists the names")
  return
end

local row, why = act(name)

if not row then
  print("service: " .. name .. ": " .. tostring(why))
  return
end

print(("service: %s %s%s"):format(name, ({ restart = "restarted", stop = "stopped",
      start = "started" })[verb], row.running and (", process " .. row.process) or ""))
