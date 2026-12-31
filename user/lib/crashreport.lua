-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What an application was doing when it stopped, in a file a person can
-- attach to a report about Kosmos.
--
--   local crashreport = use("/Kosmos/Libraries/crashreport.lua")
--   crashreport.write(facts)     the file's path, or nil and why
--   crashreport.text(facts)      what the file says
--
-- The facts: `program`, `name`, `error` and `trace` for one a Lua error
-- stopped; `fault`, `pc`, `addr`, `thread` and `where` for one a fault
-- stopped; `code`; and `system`, `machine` and `when`, which `write` fills in.
--
-- The report goes to strangers, so it holds nothing of the system's log, where
-- a message's subject or a file's name may be, and it hides mail addresses.

local crashreport = {}

crashreport.FOLDER = "/Home/Crash Reports"
crashreport.KEPT = 20
crashreport.ISSUES = "https://github.com/dcibils-neuratek/kosmos/issues"

local function hidden(text)
  return (tostring(text):gsub("[%w%.%+_%%-]+@[%w%.-]+", "(an address)"))
end

function crashreport.text(facts)
  local out = {}

  local function say(line) out[#out + 1] = line end

  local function row(name, value)
    if value and value ~= "" then say(("%-10s %s"):format(name, hidden(value))) end
  end

  say(("%s stopped"):format(facts.name or "An application"))
  say("")
  row("Program", facts.program)
  row("When", facts.when)
  row("System", facts.system)
  row("Machine", facts.machine)
  say("")

  if facts.fault then
    row("Fault", facts.fault)
    row("At", facts.pc and ("0x%x"):format(facts.pc))
    row("In", facts.where)
    row("Address", facts.addr and ("0x%x"):format(facts.addr))
    row("Thread", facts.thread and tostring(facts.thread))
  else
    say(hidden(facts.error or ("It ended with code " .. tostring(facts.code))))
    if facts.trace then say(hidden(facts.trace)) end
  end

  say("")
  say("To report this, attach the file at " .. crashreport.ISSUES)
  say("and say what you were doing. Anyone can read what you post there, so")
  say("read the file first.")

  return table.concat(out, "\n") .. "\n"
end

-- The oldest reports deleted, so that `KEPT` are left. Their names begin with
-- the date, so the order of the names is the order they were written.
local function prune()
  local names = {}

  for _, entry in ipairs(fs.list(crashreport.FOLDER) or {}) do
    local name = type(entry) == "table" and entry.name or entry

    if name:match("^%d%d%d%d%-%d%d%-%d%d .*%.txt$") then names[#names + 1] = name end
  end

  table.sort(names)

  for i = 1, #names - crashreport.KEPT do
    fs.send(crashreport.FOLDER .. "/" .. names[i], { type = "delete" })
  end
end

function crashreport.write(facts)
  local files = use("/Kosmos/Libraries/files.lua")
  local clock = use("/Kosmos/Libraries/clock.lua")
  local now = clock.now()
  local build = sys.build()
  local cpu = fs.read("/Devices/cpu")

  facts.when = facts.when or (now and clock.minute_stamp(now)) or "unknown (the clock had no time)"
  facts.system = ("%s %s, build %s, %s"):format(build.name, build.version, build.build, build.platform)
  local model = use("/Kosmos/Libraries/pulse.lua").name()

  facts.machine = model ~= "" and model or (type(cpu) == "table" and cpu.arch) or nil

  local ok, why = files.make_folder(crashreport.FOLDER)

  if not ok then return nil, why end

  local name = ("%s %s.txt"):format(now and clock.minute_stamp(now) or "Undated",
                                    (facts.name or "Application"):gsub("[/%c]", " "))
  local free = files.free_name(crashreport.FOLDER, name)

  if not free then return nil, "no free name" end

  local path = files.join(crashreport.FOLDER, free)
  local wrote, oops = fs.write(path, crashreport.text(facts))

  if not wrote then return nil, oops end

  pcall(prune)

  return path
end

-- An application's name as a person knows it, from its attributes or its file's.
function crashreport.name_of(program)
  local attrs = fs.getattr(program)
  local stem = program:match("([^/]+)%.lua$") or program

  if type(attrs) == "table" and attrs.title and attrs.title ~= "" then return attrs.title end

  return stem:sub(1, 1):upper() .. stem:sub(2)
end

return crashreport
