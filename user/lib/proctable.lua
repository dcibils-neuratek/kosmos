-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The table of programs: what each row says, how it sorts and is searched,
-- its columns, and End. System Monitor's Programs page draws the rows
-- (`sysmon/processes.lua`).
--
--   local proctable = use("/Kosmos/Libraries/proctable.lua")
--   local t = proctable.new{ prefix = "sysmon: processes", cpu = cpu }
--   t:set(proctable.rows(share_rows, { kernel = k, video = v, declared = d, ... }))
--   for _, r in ipairs(t.shown) do ... end
--
-- The rows are built from what a window already read: `procshare`'s rows,
-- the kernel's counters, the window manager's windows. Only End asks
-- anything, of the kernel and then of the desktop.
--
-- The lines it says for the suites begin with `prefix`; `parse` and
-- `sort_checks` in `tools/run_sysmon.py` read them.

local ui = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local files = use("/Kosmos/Libraries/files.lua")
local prockind = use("/Kosmos/Libraries/prockind.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local verdict = use("/Kosmos/Libraries/sysmon/verdict.lua")
local duration = use("/Kosmos/Libraries/clock.lua").duration
local proctable = {}

--
-- **Memory as Tracker writes a size** (Diego, 14 November 2026): 640 KB,
-- 4.3 MB, 607 MB - `files.size`, the one door to it.
--
function proctable.memory(r) return files.size((r.kb or 0) * 1024) end

local memory_of = proctable.memory

--------------------------------------------------------------------------
-- What each row is.
--------------------------------------------------------------------------

--
-- **The privilege a row runs at**, in the processor's own word: an
-- exception level on AArch64, a ring on x86-64. Every process is at the
-- least privileged and the kernel at what `/Devices/cpu` says - the
-- microkernel's shape in one column. `el` is in AArch64's units on both
-- machines, the kernel the larger (`arch/x86_64/cpu.h`), so ring 0 is
-- `el` 1. Returns the function and the kernel's level.
--
function proctable.privilege(cpu)
  cpu = cpu or {}

  local x86 = cpu.arch == "x86-64"

  return function(level)
    if x86 then return (level >= 1) and "ring 0" or "ring 3" end

    return "EL" .. level
  end, cpu.el or 1
end

--
-- **What each file declares**, for a row's kind (`prockind.lua`): the
-- kinds in `/Kosmos/Apps` and `/Kosmos/Programs`, and the applications
-- installed in `/Home/Apps`. Asked once, since what is installed does not
-- change while a window shows it - a round trip a row a second for an
-- answer that never moves would be a lot of messages for nothing.
--
function proctable.declared()
  local from_bin = {}

  for _, dir in ipairs({ "/Kosmos/Apps", "/Kosmos/Programs" }) do
    for _, file in ipairs(fs.list(dir) or {}) do
      local attrs = fs.getattr(dir .. "/" .. file)
      local kind = attrs and attrs.kind

      from_bin[(file:gsub("%.lua$", ""))] = (kind == "application") and "app" or kind or "program"
    end
  end

  for _, app in ipairs(use("/Kosmos/Libraries/filetypes.lua").installed()) do
    from_bin[app.name] = "app"
  end

  return from_bin
end

--
-- **How each process gets its pixels**, from the window manager's list of
-- windows (`wmproto.windows()`), into `into` by process id:
--
--   kit        the UI kit draws it, in the application's own process
--   pixels     it draws every pixel itself - a map, a page, a game
--   (none)     it has no window - a server, a driver, the kernel.
--
-- The window server, which composes them all onto the screen, is
-- "screen" by its name (`proctable.rows`). The kernel does not know this
-- and should not: how an application draws is the desktop's fact.
--
function proctable.video(desktop, into)
  into = into or {}

  for k in pairs(into) do into[k] = nil end

  for _, w in ipairs(desktop and desktop.windows or {}) do
    if w.pid then
      -- A process with two windows draws its pixels if either does.
      if (w.direct and not w.kit) or into[w.pid] == "pixels" then
        into[w.pid] = "pixels"
      else
        into[w.pid] = "kit"
      end
    end
  end

  return into
end

--
-- **The rows, from what a window already read**: `share` is
-- `procshare.rows` (through `meters.processes`), and `o` holds
--
--   kernel          `/Devices/kernel`'s reading, for Nebula's memory
--   video           `proctable.video`'s answer
--   declared        `proctable.declared`'s, or nil until it is read
--   bands           `sys.scheduler().band_names`
--   kernel_level    the kernel's privilege (`proctable.privilege`)
--   kernel_threads  Nebula's own threads (`meters.processes`)
--
-- **Nebula's row from the first reading**, at nothing until there are two
-- to take a share between: a row arriving a second after the window
-- opened moved every row under it while somebody was reading them.
--
function proctable.rows(share, o)
  local k = o.kernel or {}
  local video, declared, bands = o.video or {}, o.declared or {}, o.bands or {}
  local fresh, kernel_row = {}, nil

  for _, r in ipairs(share or {}) do
    local p = r.process

    if r.kernel then
      kernel_row = { id = 0, name = "nebula", kind = "kernel", band = "", kb = k.memory_kb or 0,
                     pct = r.pct, tenths = r.tenths, level = o.kernel_level or 1, synthetic = true }
      fresh[#fresh + 1] = kernel_row
    else
      fresh[#fresh + 1] = {
        id = p.id, name = p.name, pages = p.pages, caps = p.caps, owns = p.owns,
        kind = prockind.of(p, declared),
        video = video[p.id] or (p.name == "windowserver" and "screen" or nil),
        band = bands[p.priority or 2] or tostring(p.priority),
        kb = ((p.held or p.pages or 0) * 4096) // 1024,
        exited = p.exited, cpu = p.cpu, pct = r.pct, tenths = r.tenths, priority = p.priority,
        threads = p.threads, from = p.from, level = 0,
      }
    end
  end

  if not kernel_row then
    kernel_row = { id = 0, name = "nebula", kind = "kernel", band = "", kb = k.memory_kb or 0,
                   pct = 0, level = o.kernel_level or 1, synthetic = true }
    fresh[#fresh + 1] = kernel_row
  end

  kernel_row.threads = o.kernel_threads

  return fresh
end

--
-- **The header's line**: so many processes, threads (so many in the
-- kernel), spaces, and how long the machine has been up. A middle dot
-- between two, as the new windows have it (`docs/desktop.html`).
--
function proctable.summary(processes, threads, kernel_threads, spaces, up_seconds)
  return ("%d processes \u{b7} %d threads (%d in the kernel) \u{b7} %d space%s \u{b7} up %s")
         :format(processes or 0, threads or 0, kernel_threads or 0, spaces or 0,
                 (spaces == 1) and "" or "s", duration(up_seconds or 0))
end

--
-- **Ending one**: `sys.kill`, which `needs processes` lets reach any
-- process - an administrator's tool that ends what it is pointed at; the
-- kernel refuses init, which has no parent - and the desktop asked only
-- when the kernel says no, for a process it started and this one somehow
-- cannot name. Answers the sentence to say and whether it ended or was
-- asked to.
--
-- (There used to be a refusal in Process Viewer that would end nothing
-- holding the screen, and `init.lua` hands the screen to every program, so
-- it refused `spin`. A guard that fires on everything protects nothing.)
--
function proctable.finish(r)
  local killed, why_not = sys.kill(r.id)

  if killed then return "ended " .. r.name, true end

  local ok, why = fs.send("/Running/wm", { type = "end_process", pid = r.id })

  if ok then return "asked the desktop to end " .. r.name, true end

  return r.name .. ": " .. tostring(why_not or why), false
end

--------------------------------------------------------------------------
-- The table.
--------------------------------------------------------------------------

local function capital(word) return (tostring(word or ""):gsub("^%l", string.upper)) end

-- How a program gets its pixels, in words.
local DRAWS = { kit = "The kit", pixels = "Its own pixels", screen = "The whole screen" }

function proctable.draws(r) return DRAWS[r.video] or "Has no window" end
function proctable.priority(r) return r.synthetic and "All" or capital(r.band) end
function proctable.file(r) return r.from or r.synthetic and "The kernel" or "Built in" end

local COLUMNS = {
  { key = "name",      title = "Name",       w = 184, min = 90, fill = true },
  { key = "kind",      title = "Kind",       w = 185, min = 62 },
  { key = "id",        title = "ID",         w = 56,  min = 34, hidden = true },
  { key = "file",      title = "File",       w = 150, min = 70, hidden = true },
  { key = "threads",   title = "Threads",    w = 68,  min = 36, hidden = true },
  { key = "core",      title = "Core",       w = 56,  min = 36, hidden = true },
  { key = "priority",  title = "Priority",   w = 76,  min = 60, hidden = true },
  { key = "privilege", title = "Runs as",    w = 76,  min = 54, hidden = true },
  { key = "draws",     title = "Draws with", w = 110, min = 74, hidden = true },
  { key = "processor", title = "Processor",  w = 185, min = 58 },
  { key = "memory",    title = "Memory",     w = 146, min = 66, align = "right" },
}

-- What each column sorts by; nil goes after every row that has something.
local SORT_BY = {
  id        = function(r) return r.id end,
  name      = function(r) return r.name:lower() end,
  file      = function(r) return r.from end,
  kind      = function(r) return r.kind end,
  privilege = function(r) return r.level end,
  draws     = function(r) return r.video end,
  priority  = function(r) return r.priority end,
  core      = function(r) return r.cpu end,
  threads   = function(r) return r.threads end,
  memory    = function(r) return r.kb end,
  processor = function(r) return r.tenths or 0 end,
}

-- The columns that begin with the most.
local DOWN_FIRST = { threads = true, memory = true, processor = true, priority = true, privilege = true }

--
-- `spec`:
--   prefix      what its lines begin with
--   cpu         `/Devices/cpu`, for the privilege
--   prefs       the settings the columns are kept in ("programs")
--   on_choose   function(id): another program chosen, or nil for none
--
-- `t.shown` is the rows in order, those the search lets through, and
-- `t.selected_id` the one chosen.
--
function proctable.new(spec)
  local prefix = spec.prefix
  local privilege = proctable.privilege(spec.cpu)
  local kept_in = spec.prefs or "programs"
  local body = ui.type("body")
  local t = { list = {}, shown = {}, words = "", sort_key = "processor", sort_down = true, selected_id = nil }

  local function say(fmt, ...) print(prefix .. " " .. fmt:format(...)) end

  -- What a row says in column `key`.
  function t.text_of(r, key)
    if key == "id" then return tostring(r.id) end
    if key == "name" then return verdict.name_of(r) end
    if key == "file" then return proctable.file(r) end
    if key == "kind" then return capital(r.kind) end
    if key == "privilege" then return privilege(r.level) end
    if key == "draws" then return DRAWS[r.video] or "" end
    if key == "priority" then return proctable.priority(r) end
    if key == "core" then return r.synthetic and "All" or r.cpu and tostring(r.cpu + 1) or "" end
    if key == "threads" then return tostring(r.threads or "") end
    if key == "memory" then return memory_of(r) end
    return r.exited and "Gone" or parts.share(r)
  end

  t.privilege = privilege

  local cols = ui.columns{
    role = ui.type("small"), squeeze = true, plain = true, columns = COLUMNS,
    widest = function(c)
      local most = c.key == "processor" and 150 or 0

      for _, r in ipairs(t.list) do most = math.max(most, gfx.measure(t.text_of(r, c.key), body)) end

      return most
    end,
    on_change = function(c)
      local kept = prefs.read(kept_in) or {}

      kept.columns = c:text()
      prefs.write(kept_in, kept)
      say("columns %s", kept.columns)
    end,
  }

  cols:set_text((prefs.read(kept_in) or {}).columns)
  t.columns = cols

  -- Ties go by id, so equal rows do not trade places every second.
  local function in_order(a, b)
    local get = SORT_BY[t.sort_key]
    local x, y = get(a), get(b)

    if x ~= y then
      if x == nil then return false end
      if y == nil then return true end
      if t.sort_down then return x > y end
      return x < y
    end

    return a.id < b.id
  end

  local function arrange()
    table.sort(t.list, in_order)
    t.shown = {}

    for _, r in ipairs(t.list) do
      local found = r.name:lower():find(t.words, 1, true) or verdict.name_of(r):lower():find(t.words, 1, true)

      if found then t.shown[#t.shown + 1] = r end
    end
  end

  -- The rows for a suite: `id:name:threads:privilege:file`, `-` where there
  -- is nothing; and `name:kind:draws:memory` on a line of its own.
  function t:say_rows(what)
    local out, how = {}, {}

    for _, r in ipairs(self.list) do
      out[#out + 1] = ("%d:%s:%s:%s:%s"):format(r.id, r.name, r.threads or "-",
                                                privilege(r.level), r.from or "-")
      how[#how + 1] = ("%s:%s:%s:%s"):format(r.name, r.kind or "-", r.video or "-", memory_of(r))
    end

    say("%s: %s", what, table.concat(out, "; "))
    say("drawn: %s", table.concat(how, "; "))
  end

  -- The row chosen and its place among those shown, or nil.
  function t:chosen()
    if not self.selected_id then return nil end

    for i, r in ipairs(self.shown) do
      if r.id == self.selected_id then return r, i end
    end

    for _, r in ipairs(self.list) do
      if r.id == self.selected_id then return r end
    end
  end

  -- Chooses the program `id`, or none.
  function t:choose(id)
    self.selected_id = id

    local r = self:chosen()

    if not r then self.selected_id = nil end

    spec.on_choose(self.selected_id)
    if r then say("selected %d %s", r.id, r.name) else say("none selected") end
  end

  -- A new reading's rows. One chosen that has gone is chosen no more.
  function t:set(rows)
    self.list = rows
    arrange()

    if self.selected_id and not self:chosen() then self:choose(nil) end
  end

  -- Only the programs with `words` in their names, whatever their case.
  function t:search(words)
    local found = {}

    self.words = words:lower()
    arrange()

    if words ~= "" then
      for i, r in ipairs(self.shown) do found[i] = ("%d:%s"):format(r.id, r.name) end
    end

    say("search %q, %d of %d: %s", words, #self.shown, #self.list, table.concat(found, " "))
  end

  -- Sorted by a column, or the other way round when it already is.
  function t:sort(key)
    if self.sort_key == key then
      self.sort_down = not self.sort_down
    else
      self.sort_key, self.sort_down = key, DOWN_FIRST[key] or false
    end

    arrange()
    self:say_rows(("sorted by %s, %s"):format(key, self.sort_down and "descending" or "ascending"))
  end

  -- A press on a heading's edge, and the drag after it: true when it was.
  function t:drag(action, x)
    if not cols.drag then
      if action ~= "press" or not cols:edge_at(x) then return false end

      local _, c = cols:press(x)

      if not cols.drag then say("column %s fitted to %d", c.key, c.asked) end

      return true
    end

    if action == "move" then cols:move(x) end

    if action == "release" then
      local c = cols.drag.col

      cols:release()
      say("column %s now %d", c.key, c.asked)
    end

    return true
  end

  return t
end

return proctable
