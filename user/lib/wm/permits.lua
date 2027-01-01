-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- permits: asks a person what a program on the disk may have
-- (`docs/security.md` D7). Init asks when a program starts and `permitd` has
-- no answer for it. Each question is a small window of its own
-- (`allowapp.lua`), one at a time, and the answer goes to `permitd`.

return function(env)
  local M = {}
  local SHEET = "/Kosmos/Apps/allowapp.lua"
  local OPENS_S = 10          -- how long the small window has to open
  local KEPT_S = 30           -- how long a finished question waits to be read

  local asking = {}           -- path in small letters -> what is asked about it
  local queue = {}            -- the same, in order
  local shown = nil           -- the one whose window is up: `{ of, want, pid, at }`

  -- The first thing nobody answered, "changed" when its files did, or nil.
  local function next_want(q)
    local said = fs.permit("check", q.path, q.wants)

    if not said then return nil end
    if said.state == "changed" then return "changed" end

    return q.wants[said.data:find("?", 1, true)]
  end

  -- Nobody is asked about `q` again at this start.
  local function finish(q)
    q.done = sys.ticks()

    for i, other in ipairs(queue) do
      if other == q then table.remove(queue, i) break end
    end
  end

  local function alive(pid)
    for _, p in ipairs(sys.processes() or {}) do
      if p.id == pid then return not p.exited end
    end

    return false
  end

  -- The name it gives itself, short enough to leave room for the question.
  local function name_of(path)
    local text = fs.read(path)
    local name = type(text) == "string" and text:sub(1, 4096):match("%-%- kosmos: name ([^\n]-)%s*\n")

    return (name or path:match("([^/]+)%.lua$") or path:match("([^/]+)$") or path):sub(1, 40)
  end

  local function about(path)
    local key = path:lower()
    local q = asking[key]

    if not q then
      local wants = fs.permit_wants(path)

      q = { path = path, wants = wants, name = name_of(path) }
      if #wants == 0 then return { done = 0 } end
      asking[key] = q
      queue[#queue + 1] = q
    end

    return q
  end

  -- Whether the person has answered all there is to ask about `path`.
  function M.ask(path)
    if #path >= 512 or path:find("%c") then return { ok = true } end

    local q = about(path)

    if not q.done then return { ok = false, asking = true } end
    asking[path:lower()] = nil
    return { ok = true }
  end

  -- The same, waited for by one of the window manager's own launches.
  function M.wait(path)
    while M.ask(path).asking do coroutine.yield("person") end
  end

  -- Whether process `pid` is one of these windows: only a person presses it.
  function M.asks(pid) return shown ~= nil and shown.pid == pid end

  function M.step()
    local now = sys.ticks()

    for key, q in pairs(asking) do
      if q.done and now - q.done > KEPT_S * env.counter_hz then asking[key] = nil end
    end

    if shown then
      -- Closed without an answer: no for this start, and asked again next time.
      local gone = shown.pid and not alive(shown.pid)

      if gone or not shown.pid and now - shown.at > OPENS_S * env.counter_hz then
        finish(shown.of)
        shown = nil
      end

      return
    end

    local q = queue[1]

    if not q then return end

    local want = next_want(q)

    if not want then return finish(q) end

    local one = { of = q, want = want, at = now }

    shown = one
    print(("wm: asking about %s: %s"):format(q.path, want))
    env.launch(SHEET, function(ok, id)
      if shown ~= one then return end
      if ok then one.pid = id else finish(q) shown = nil end
    end)
  end

  local function its(from) return from and shown and shown.pid == from.id end

  function M.asked(from)
    if not its(from) then return { ok = false, error = "there is no question for you" } end

    return { ok = true, name = shown.of.name, path = shown.of.path, want = shown.want }
  end

  function M.answer(from, on)
    if not its(from) then return { ok = false, error = "there is no question for you" } end

    local q, want, ok, why = shown.of, shown.want, true, nil

    shown = nil

    if want ~= "changed" then
      ok, why = fs.permit("answer", q.path, want, on)
    elseif on then
      ok, why = fs.permit("keep", q.path)
    else
      finish(q)
    end

    print(("wm: %s: %s %s"):format(q.path, want, on and "allowed" or "refused"))

    if not ok then
      print("wm: couldn't keep the answer: " .. tostring(why))
      finish(q)
    end

    return { ok = true }
  end

  return M
end
