-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- panels: the Open and Save window a program asks for (`docs/confine.md`
-- C6). The window manager starts `filepanel.lua` for it, takes the answer
-- from that process alone, and gives it to the program that asked, with the
-- capability that came with it. One panel for each program at a time.

return function(env)
  local PROGRAM = "/Kosmos/Apps/filepanel.lua"
  local LOOK_S = 1            -- how often a panel that is waited for is looked at
  local M = {}
  local EACH = 900            -- bytes of paths handed over at once
  local offers = {}           -- a process -> the files dropped on it or pasted
  local panels = {}           -- the asker's process -> its panel, and the files it keeps

  -- `keep` and `again` are for Open Recent and show nothing.
  -- `given` hands over the files a person dropped on the asker or pasted.
  -- `allow` asks whether the asker may change the folder a file is in.
  local MODES = { given = true, allow = true, open = true, save = true, folder = true, keep = true, again = true }
  local TEXT = { start = 512, title = 80, name = 255, button = 40, as_value = 40 }

  local function text(v, most)
    return type(v) == "string" and #v <= most and not v:find("%c") and v or nil
  end

  -- Whether process `pid` is running.
  local function lives(pid)
    for _, p in ipairs(sys.processes() or {}) do
      if p.id == pid then return not p.exited end
    end

    return false
  end

  local function forget(p)
    if p.cap then sys.release(p.cap) end
    p.cap = nil
    if panels[p.key] == p then panels[p.key] = nil end
  end

  -- Gives the answer to the asker once there is one and it waits for it.
  local function settle(p)
    if not (p.answer and p.who) then return end

    pcall(sys.reply, p.who, p.answer, p.cap)
    forget(p)
  end

  -- A person dropped or pasted the files `text` names, a path a line, on
  -- process `pid`. `reach` is what their source holds, or false for all of
  -- `/Home`: a file it does not reach is not handed over.
  function M.offer(pid, text, reach)
    local list = {}

    for path in text:gmatch("[^\n]+") do
      local how = reach and env.reaches(reach, path) or not reach and "w"

      if how and path:match("^/Home/.") and #path <= TEXT.start and not (path .. "/"):find("/%.%.?/") then
        list[#list + 1] = how .. path
      end
    end

    offers[pid] = list[1] and list or nil
  end

  -- The next of them, as many as go at once, and whether there are more.
  local function take(pid)
    local list, taken, bytes = offers[pid], {}, 0

    while list and list[1] and (not taken[1] or bytes + #list[1] < EACH) do
      bytes = bytes + #list[1] + 8
      taken[#taken + 1] = table.remove(list, 1)
    end

    if list and not list[1] then offers[pid] = nil end
    return taken[1] and taken, offers[pid] ~= nil
  end

  -- `from`, as the kernel says who asks, wants a panel.
  function M.ask(from, req)
    if not from then return { ok = false, error = "the program that asked has ended" } end

    local mode = req.mode

    if not MODES[mode] then return { ok = false, error = "a panel has no such use" } end

    -- One that only remembers a file is waited for by nobody, and stands
    -- beside the panel the program may have open.
    local key = mode == "keep" and from.id .. " keep " .. tostring(req.start) or from.id
    local p = { asker = from.id, key = key, program = from.from, mode = mode,
                x = math.tointeger(req.x), y = math.tointeger(req.y) }

    local more

    if mode == "given" then
      p.paths, more = take(from.id)
      if not p.paths then return { ok = false, error = "nobody dropped or pasted a file here" } end
    end

    for k, most in pairs(TEXT) do p[k] = text(req[k], most) end

    for _, k in ipairs({ "endings", "folders" }) do
      if type(req[k]) == "table" then
        p[k] = {}
        for _, e in ipairs(req[k]) do p[k][#p[k] + 1] = text(e, 16) end
      end
    end

    if type(req.as) == "table" then
      p.as = {}

      for _, c in ipairs(req.as) do
        local value, words, ending = text(c[1], 40), text(c[2], 100), text(c[3], 16)

        if value and words and ending then p.as[#p.as + 1] = { value, words, ending } end
      end
    end

    for _, old in pairs(panels) do
      if not lives(old.asker) then forget(old) end
    end
    for pid in pairs(offers) do
      if not lives(pid) then offers[pid] = nil end
    end

    -- A second one takes the place of the first, whose window closes.
    if panels[key] then forget(panels[key]) end
    panels[key] = p

    if mode == "keep" then p.look = sys.ticks() + LOOK_S * env.counter_hz end

    env.launch(PROGRAM, function(ok, id)
      p.pid = ok and id or nil
      if not ok then p.answer = { ok = false, error = "couldn't open the panel" } end
      settle(p)
    end)

    return { ok = true, more = more }
  end

  -- The asker waits. `held` tells the caller not to answer now.
  function M.wait(from, who, held)
    local p = from and panels[from.id]

    if not p then return { ok = false, error = "this program has no panel" } end

    p.who, p.look = who, sys.ticks() + LOOK_S * env.counter_hz
    settle(p)
    return held
  end

  local function shown_by(from)
    for _, p in pairs(panels) do
      if from and p.pid == from.id and lives(p.asker) then return p end
    end
  end

  -- What was asked, for the program that shows it and nobody else.
  function M.asked(from)
    local p = shown_by(from)

    if not p then return { ok = false, error = "nobody asked for a panel" } end

    return { ok = true, asker = p.asker, program = p.program, mode = p.mode, start = p.start,
             paths = p.paths, title = p.title, name = p.name, button = p.button, endings = p.endings,
             folders = p.folders, as = p.as, as_value = p.as_value, x = p.x, y = p.y }
  end

  -- The person's choice, from that program. `cap` came with it.
  function M.answered(from, req, cap)
    local p = shown_by(from)

    cap = cap and cap >= 0 and cap or nil

    if not p or p.answer then
      if cap then sys.release(cap) end
      return { ok = false, error = "nobody asked for a panel" }
    end

    p.answer = { ok = true, chosen = req.chosen, as = req.as, given = req.given }
    p.cap = cap
    settle(p)
    return { ok = true }
  end

  -- Answers for a panel that closed with nothing chosen, and forgets those
  -- of a program that has ended.
  function M.step()
    local now = sys.ticks()

    for _, p in pairs(panels) do
      if p.look and now >= p.look then
        p.look = now + LOOK_S * env.counter_hz

        if not lives(p.asker) or p.mode == "keep" and p.pid and not lives(p.pid) then
          forget(p)
        elseif p.pid and not p.answer and not lives(p.pid) then
          p.answer = { ok = true }
          settle(p)
        end
      end
    end
  end

  -- The process showing the panel that process `pid` waits for, or nil.
  function M.open_for(pid)
    local p = pid and panels[pid]

    return p and p.who and not p.answer and p.pid or nil
  end

  -- When `step` has something to look at next, or nil.
  function M.deadline()
    local soonest

    for _, p in pairs(panels) do
      if p.look and (not soonest or p.look < soonest) then soonest = p.look end
    end

    return soonest
  end

  -- Whether only a person may use `program`'s windows: an application could
  -- give itself what it wants in them. "always" when that counts for a
  -- person's own automations as well.
  function M.is(program)
    return program == "/Kosmos/Apps/appaccess.lua" and "always" or program == PROGRAM
  end

  return M
end
