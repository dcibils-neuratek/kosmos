-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- consent: whether one program may use another's window
-- (`docs/automations.md` A5). A window asks before it presses, types or
-- closes for another process. What a person does with the system's own
-- programs is allowed at once. The automations' runner, any program from
-- outside /Kosmos, and one held to its folders (`docs/confine.md` C5b) need
-- the person's yes, once for each application.
--
-- The answers are kept in /Answers/automation, outside /Home, a list of
-- `{ driver, driver_name, app, app_name, on }`, and read again each time,
-- so Preferences' switch takes effect at the next press.

return function(env)
  local ASKING = use("/Kosmos/Libraries/wmproto.lua").ASKING
  local M = {}
  local RUNNER = "/Kosmos/Programs/autod.lua"
  local SHEET = "/Kosmos/Apps/allowdrive.lua"
  local UNKNOWN = { id = "?", name = "A program that has ended" }
  local PUT_AWAY_S = 10       -- how long a sheet closed unanswered counts as no

  local launched = {}         -- process id -> the driver that asked for it
  local question = nil        -- the one being shown
  local put_away = {}         -- driver and app -> when its sheet was closed
  local kept = nil            -- the answers, where /Home cannot keep them
  local titles = {}           -- program -> the name a person sees

  local function process_table()
    local by_id = {}

    for _, p in ipairs(sys.processes() or {}) do by_id[p.id] = p end
    return by_id
  end

  local function title_of(program)
    if titles[program] then return titles[program] end

    local attrs = fs.getattr(program)
    local title = type(attrs) == "table" and attrs.title

    if not title then
      local text = fs.read(program)

      title = type(text) == "string" and text:sub(1, 4096):match("%-%- kosmos: name ([^\n]-)%s*\n")
    end

    titles[program] = title or program:match("([^/]+)%.lua$") or program:match("([^/]+)$") or program
    return titles[program]
  end

  -- Who is behind process `pid`: `{ id, name }` for the runner or a program
  -- from outside /Kosmos anywhere in the chain that started it, nil when
  -- there is none. A chain that cannot be followed to its end is `UNKNOWN`.
  function M.driver(pid)
    local by_id = process_table()

    for _ = 1, 64 do
      local p = by_id[pid]

      if not p then return UNKNOWN end
      if p.from == RUNNER then return { id = "automations", name = "Automations" } end

      if p.from and (p.from:sub(1, 8) ~= "/Kosmos/" or env.held(pid)) then
        return { id = p.from, name = title_of(p.from) }
      end

      if launched[pid] then return launched[pid] end
      if p.parent == 0 then return nil end
      pid = p.parent
    end

    return UNKNOWN
  end

  -- Process `pid` was started for `driver`, which its parent does not show.
  function M.started_for(pid, driver)
    local by_id = process_table()

    for id in pairs(launched) do
      if not by_id[id] then launched[id] = nil end
    end

    launched[pid] = driver
  end

  local function answers()
    if kept then return kept end

    local said = fs.read("/Answers/automation")
    local list = type(said) == "table" and said.allowed

    return type(list) == "table" and list or {}
  end

  local function answered(driver, app)
    for _, a in ipairs(answers()) do
      -- A yes is for the files the program had then (`docs/security.md` D7).
      if a.driver == driver and a.app == app and (not a.on or env.same(driver)) then
        return a.on == true, true
      end
    end

    return false, false
  end

  local function keep(q, on)
    local list = answers()
    local found

    for _, a in ipairs(list) do
      if a.driver == q.driver.id and a.app == q.app then found = a end
    end

    if not found then
      found = { driver = q.driver.id, app = q.app }
      list[#list + 1] = found
    end

    found.driver_name, found.app_name, found.on = q.driver.name, q.app_name, on

    if on then env.remember(q.driver.id) end
    fs.send("/Answers", { type = "mkdir" })

    local ok, why = fs.write("/Answers/automation", { allowed = list })

    if not ok then
      kept = list
      print("wm: couldn't save the answer; it lasts until the machine turns off: " .. tostring(why))
    end
  end

  local function refused(driver, app_name)
    return { ok = false, error = ("%s may not use %s - Preferences, Automation has the choice")
                                 :format(driver.name, app_name) }
  end

  -- Whether process `pid` may do `what` in the window of `target`, as the
  -- kernel identifies it. Answers `{ ok = true }`, a refusal, or
  -- `wmproto.ASKING` while a person is being asked: the caller tries again.
  function M.may(target, pid, what, control, because)
    if env.asks(target.id) or question and target.id == question.pid then
      return { ok = false, error = "only a person answers this" }
    end

    local driver = M.driver(pid)

    if not driver then return { ok = true } end

    local app = (target.from and target.from ~= "") and target.from or target.name
    local app_name = title_of(app)

    -- Or a program would choose its own file in the Open and Save window, or
    -- give itself a folder in App Access, where no automation presses either.
    local only = env.only_a_person(app)

    if only == "always" or only and driver.id ~= "automations" then
      return { ok = false, error = "only a person answers this" }
    end

    if driver.id == app then return { ok = true } end
    if driver == UNKNOWN then return refused(driver, app_name) end

    local on, known = answered(driver.id, app)

    if on then return { ok = true } end
    if known then return refused(driver, app_name) end

    local key = driver.id .. "\n" .. app

    if question then
      local p = question.pid and process_table()[question.pid]
      local starting = not question.pid and sys.ticks() - question.at < PUT_AWAY_S * env.counter_hz

      if starting or (p and not p.exited) then
        return { ok = false, error = ASKING }
      end

      put_away[question.key] = sys.ticks()
      question = nil
    end

    if put_away[key] and sys.ticks() - put_away[key] < PUT_AWAY_S * env.counter_hz then
      return refused(driver, app_name)
    end

    question = { key = key, driver = driver, app = app, app_name = app_name,
                 what = what, control = control, because = because, at = sys.ticks() }
    print(("wm: asking whether %s may use %s"):format(driver.name, app_name))

    local asked = question

    env.launch(SHEET, function(ok, id)
      if ok then asked.pid = id elseif question == asked then question = nil end
    end)

    return { ok = false, error = ASKING }
  end

  -- The question, for the sheet that shows it and nobody else.
  function M.asked(pid)
    if not question or question.pid ~= pid then return { ok = false, error = "there is no question for you" } end

    return { ok = true, driver = question.driver.name, app = question.app_name,
             runner = question.driver.id == "automations", what = question.what,
             control = question.control, because = question.because }
  end

  -- The person's answer, from that sheet.
  function M.answer(pid, on)
    if not question or question.pid ~= pid then return { ok = false, error = "there is no question for you" } end

    keep(question, on == true)
    print(("wm: %s %s use %s"):format(question.driver.name, on and "may" or "may not", question.app_name))
    question = nil
    return { ok = true }
  end

  return M
end
