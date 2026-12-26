-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- autoscript: an automation written as Lua (`docs/automations.md` A6).
--
--   local s, why, line = autoscript.load(text)      -- checked, nothing run
--   s.when                                          -- its trigger
--   local ok, why, line = s:run(found, step)        -- step(record) as it goes
--   autoscript.write(a)                             -- a's cards, as a script
--
-- A script is handed `automation`, `auto` and Lua's own plain functions, and
-- no way to the files, the system or other libraries. What it does through
-- `auto` is recorded as a card's step is. A verb that fails stops the script
-- with the line it was on; `pcall` catches it. `auto.check` answers nil when
-- the page does not have what was asked.

local auto = use("/Kosmos/Libraries/automate.lua")
local automations = use("/Kosmos/Libraries/automations.lua")

local autoscript = {}

-- Instructions a script may spend: finding its trigger, and a whole run.
autoscript.LOAD_BUDGET = 2000000
autoscript.RUN_BUDGET = 1000000000

-- What the editor starts a new one with.
autoscript.NEW = [[
-- What starts it, and what it does.
return automation {
  when = auto.by_hand(),

  run = function(found)
    local calculator = auto.open("Calculator")
    calculator:press("7")

    auto.notify("Calculator says " .. calculator:read("Result"))
  end,
}
]]

-- "script:7: why" as the words and the line.
local function parted(err)
  local line, why = tostring(err):match("^script:(%d+): (.*)$")

  return why or tostring(err), tonumber(line)
end

-- The triggers a script names, each the `when` a card's sheet makes.
local TRIGGERS = {
  by_hand = function() return { kind = "hand" } end,
  at = function(time, days) return { kind = "at", time = time, days = days } end,
  every = function(minutes) return { kind = "every", minutes = minutes } end,
  at_start = function() return { kind = "start" } end,
  on_file = function(folder) return { kind = "folder", path = folder } end,
  on_drive = function(name) return { kind = "drive", name = name } end,
  on_mail = function(t) return { kind = "mail", from = t and t.from, subject = t and t.subject } end,
  on_mention = function(t) return { kind = "mention", channel = t and t.channel, network = t and t.network } end,
}

-- What `auto` is to a script. `state.step` is nil until the script runs, and
-- a verb called before then is an error: finding the trigger does nothing.
local function verbs(state)
  local api = {}

  for name, make in pairs(TRIGGERS) do api[name] = make end

  -- `fn(...)` done and recorded as the card `card` would be. What it
  -- answered, or an error at the script's own line.
  local function done(card, fn, ...)
    if not state.step then error("auto's verbs are for inside run", 3) end

    local t0 = sys.ticks()
    local got, why, unmet = fn(...)
    local ok = (got ~= nil and got ~= false) or unmet

    state.step{ said = automations.said(card), ok = ok and true or false,
                why = not ok and tostring(why) or nil, ticks = sys.ticks() - t0 }

    if not ok then error(tostring(why), 3) end
    return got, unmet and why or nil
  end

  local App = {}

  App.__index = App

  -- An application's verbs, each with the names its card has.
  local function method(verb, fields)
    App[verb] = function(self, ...)
      local card, given = { verb = verb, app = self.name }, { ... }

      for i, field in ipairs(fields) do card[field] = given[i] end

      return (done(card, function(...) return self.app[verb](self.app, ...) end, ...))
    end
  end

  method("press", { "control" })
  method("menu", { "menu", "item" })
  method("type", { "control", "text" })
  method("choose", { "control", "item" })
  method("set", { "control", "value" })
  method("read", { "control" })
  method("key", { "key" })
  method("click", { "x", "y" })
  method("close", {})

  local function found(name, app) return setmetatable({ name = tostring(name), app = app }, App) end

  function api.open(name, opts)
    return found(name, (done({ verb = "open", app = name }, auto.open, name, opts)))
  end

  function api.app(name)
    return found(name, (done({ verb = "wait_for", app = name }, function()
      return auto.app(name) or auto.wait_for(name, auto.PATIENCE)
    end)))
  end

  function api.wait_for(name, seconds)
    return found(name, (done({ verb = "wait_for", app = name }, auto.wait_for, name, seconds)))
  end

  function api.is_open(name) return auto.app(tostring(name)) ~= nil end

  function api.check(url, opts)
    local page, why = done({ verb = "check", url = url }, auto.check, url, opts)
    return page, why
  end
  function api.mail(m) return (done({ verb = "mail", to = m and m.to }, auto.mail, m or {})) end
  function api.copy(from, to) return (done({ verb = "copy", from = from, to = to }, auto.copy, from, to)) end
  function api.move(from, to) return (done({ verb = "move", from = from, to = to }, auto.move, from, to)) end
  function api.notify(title, body) return (done({ verb = "notify", title = title }, auto.notify, title, body)) end
  function api.wait(seconds) return (done({ verb = "wait", seconds = seconds }, auto.wait, seconds)) end
  function api.run(program, args) return (done({ verb = "run", program = program }, auto.run, program, args)) end

  function api.post(network, channel, text)
    return (done({ verb = "post", network = network, channel = channel }, automations.post, network, channel, text))
  end

  function api.has(text, words) return tostring(text):find(tostring(words), 1, true) ~= nil end

  return api
end

local function copy_of(t)
  local out = {}

  for k, v in pairs(t) do out[k] = v end
  return out
end

-- Called in a coroutine that stops after `budget` instructions.
local function bounded(budget, fn, ...)
  local co = coroutine.create(fn)

  if sys.budget then sys.budget(co, budget) end

  local ok, got = coroutine.resume(co, ...)

  if ok and coroutine.status(co) ~= "dead" then return false, "a script cannot yield" end
  return ok, got
end

-- The script in `text`, its trigger found and checked; or nil, why and the
-- line. Its `run` has not been called.
function autoscript.load(text)
  local state = {}
  local env = {
    auto = verbs(state), automation = function(t) return t end,
    string = copy_of(string), table = copy_of(table), math = copy_of(math), utf8 = utf8 and copy_of(utf8),
    pairs = pairs, ipairs = ipairs, next = next, select = select, type = type,
    tostring = tostring, tonumber = tonumber, error = error, assert = assert, pcall = pcall,
    print = function(...)
      local out = table.pack(...)

      for i = 1, out.n do out[i] = tostring(out[i]) end
      print("script: " .. table.concat(out, " "))
    end,
  }
  local chunk, err = load(tostring(text), "=script", "t", env)

  if not chunk then return nil, parted(err) end

  local ok, made = bounded(autoscript.LOAD_BUDGET, chunk)

  if not ok then return nil, parted(made) end

  if type(made) ~= "table" or type(made.run) ~= "function" then
    return nil, "it must end with return automation { when = ..., run = function(found) ... end }"
  end

  local good, why = automations.check{ name = "script", when = made.when, steps = {} }

  if not good then return nil, (tostring(why):gsub("^script: ", "")) end

  local script = { when = made.when }

  function script:run(found, step)
    state.step = step

    local ran, no = bounded(autoscript.RUN_BUDGET, made.run, found or {})

    state.step = nil
    if ran then return true end
    return nil, parted(no)
  end

  return script
end

--------------------------------------------------------------------------
-- Cards as a script.
--------------------------------------------------------------------------

local KEYWORDS = {}

for word in ("and break do else elseif end false for function goto if in local nil not or repeat return "
             .. "then true until while auto automation found page"):gmatch("%a+") do KEYWORDS[word] = true end

local function quoted(s) return (("%q"):format(tostring(s)):gsub("\\\n", "\\n")) end

local function field_of(name)
  if name:match("^[%a_][%w_]*$") and not KEYWORDS[name] then return "found." .. name end
  return "found[" .. quoted(name) .. "]"
end

-- A step's text, each `{name}` in it read from `found`.
local function words(text)
  if type(text) == "number" or type(text) == "boolean" then return tostring(text) end

  local out, at = {}, 1

  text = tostring(text)

  while true do
    local from, to, name = text:find("{([^{}]+)}", at)
    local plain = text:sub(at, (from or 0) - 1)

    if plain ~= "" then out[#out + 1] = quoted(plain) end
    if not from then break end
    out[#out + 1] = field_of(name)
    at = to + 1
  end

  return #out > 0 and table.concat(out, " .. ") or '""'
end

-- `{ has = "x" }`, for the fields of `step` that are there; "" for none.
local function options(step, fields)
  local out = {}

  for _, f in ipairs(fields) do
    if step[f] ~= nil then out[#out + 1] = f .. " = " .. words(step[f]) end
  end

  return #out > 0 and "{ " .. table.concat(out, ", ") .. " }" or ""
end

local function trigger(w)
  if w.kind == "at" then
    local days = {}

    for _, d in ipairs(w.days or {}) do days[#days + 1] = quoted(d) end
    return ("auto.at(%s%s)"):format(quoted(w.time), #days > 0 and ", { " .. table.concat(days, ", ") .. " }" or "")
  end

  if w.kind == "every" then return ("auto.every(%s)"):format(w.minutes) end
  if w.kind == "start" then return "auto.at_start()" end
  if w.kind == "folder" then return ("auto.on_file(%s)"):format(quoted(w.path)) end
  if w.kind == "drive" then return ("auto.on_drive(%s)"):format(w.name and quoted(w.name) or "") end
  if w.kind == "mail" then return ("auto.on_mail(%s)"):format(options(w, { "from", "subject" })) end
  if w.kind == "mention" then return ("auto.on_mention(%s)"):format(options(w, { "channel", "network" })) end
  return "auto.by_hand()"
end

-- The script that does what the cards of `a` do.
function autoscript.write(a)
  local out = { "-- " .. a.name .. ", as a script.", "return automation {",
                "  when = " .. trigger(a.when) .. ",", "", "  run = function(found)" }
  local names, taken = {}, {}

  local function line(text) out[#out + 1] = "    " .. text end

  -- The variable an application is kept in, found or opened the first time.
  local function app(name, how)
    local v = names[name]

    if v and not how then return v end

    local get = how or ("auto.app(%s)"):format(words(name))

    if v then line(v .. " = " .. get) return v end

    v = name:lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
    if v == "" or v:match("^%d") or KEYWORDS[v] then v = "app_" .. v end
    while taken[v] do v = v .. "_" end
    names[name], taken[v] = v, true
    line("local " .. v .. " = " .. get)
    return v
  end

  local function call(s, fields)
    local given = {}
    local v = app(tostring(s.app))

    for _, f in ipairs(fields) do
      if s[f] ~= nil then given[#given + 1] = words(s[f]) end
    end

    return ("%s:%s(%s)"):format(v, s.verb, table.concat(given, ", "))
  end

  for _, s in ipairs(a.steps or {}) do
    local v = s.verb

    if v == "open" then
      app(tostring(s.app), ("auto.open(%s%s)"):format(words(s.app), s.file and ", { file = " .. words(s.file) .. " }" or ""))
    elseif v == "wait_for" then
      app(tostring(s.app), ("auto.wait_for(%s%s)"):format(words(s.app), s.seconds and ", " .. words(tonumber(s.seconds) or 5) or ""))
    elseif v == "press" then line(call(s, { "control" }))
    elseif v == "menu" then line(call(s, { "menu", "item" }))
    elseif v == "type" then line(call(s, { "control", "text" }))
    elseif v == "choose" then line(call(s, { "control", "item" }))
    elseif v == "set" then line(call(s, { "control", "value" }))
    elseif v == "read" then line(field_of(s.as or "value") .. " = " .. call(s, { "control" }))
    elseif v == "check" then
      local opts = options(s, { "has", "lacks", "changed" })

      line(("local page = auto.check(%s%s)"):format(words(s.url), opts ~= "" and ", " .. opts or ""))
      line("if not page then return end")
      line('found["page title"], found["page url"] = page.title, page.url')
    elseif v == "mail" then
      line("found.mail = auto.mail" .. options(s, { "to", "cc", "subject", "text", "account" }))
    elseif v == "copy" or v == "move" then
      line(("found.file = auto.%s(%s, %s)"):format(v, words(s.from), words(s.to)))
    elseif v == "notify" then
      line(("auto.notify(%s%s)"):format(words(s.title), s.body and ", " .. words(s.body) or ""))
    elseif v == "wait" then line(("auto.wait(%s)"):format(tonumber(s.seconds) or 1))
    elseif v == "run" then
      line(("auto.run(%s%s)"):format(words(s.program), s.args and ", " .. words(s.args) or ""))
    elseif v == "post" then
      line(("auto.post(%s, %s, %s)"):format(words(s.network), words(s.channel), words(s.text)))
    elseif v == "stop_unless" then
      line(("if not auto.has(%s, %s) then return end"):format(words(s.text), words(s.has or "")))
    end
  end

  out[#out + 1] = "  end,"
  out[#out + 1] = "}"
  return table.concat(out, "\n") .. "\n"
end

return autoscript
