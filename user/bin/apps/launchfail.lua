-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon launchfail
-- kosmos: name Did Not Start
-- kosmos: section none
-- kosmos: folders none
-- The window Astra shows in place of an application that did not start
-- (`docs/launchfail.html`, agreed 22 November 2026, built 27 November).
--
--   launchfail /Temporary/launchfail-3.txt
--
-- The window manager opens it, for a start a person asked for that failed -
-- refused, ended before its first window, or not brought from the package
-- server - with what it knew written in a file (`launchwhy.lua`'s facts).
-- This says it: the application's picture and name, what went wrong in a
-- person's words, the system's own words beneath them for a report, and
-- what to do about it as a button where there is one:
--
--   Update and Open   one made for another Kosmos: `pkg install` it, the
--                     download shown here as it goes, then opened
--   Try Again         one that was not brought: asked for again
--   Show in Tracker   one whose program is gone: the folder it was in
--   Show Log          one that stopped while starting: Log View
--
-- It asks; the window manager starts. `pkg` runs in a process of its own,
-- as the Packages window runs it, and is followed through its report.

local ui = use("/Kosmos/Libraries/ui.lua")
local why = use("/Kosmos/Libraries/launchwhy.lua")
local files = use("/Kosmos/Libraries/files.lua")
local theme = ui.theme

local path = tostring(args or ""):match("^%s*(%S+)")
local facts = path and why.read(path)

if not facts then
  print("launchfail: no facts at " .. tostring(path))
  return
end

local said = why.explain(facts)
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local W = 540
local PAD, ICON = 24, 56
local TX = PAD + ICON + 18
local ROOM = W - TX - PAD
local FOOT = 64

-- What is drawn, worked out again whenever it changes.
local lines, said_lines, H
local update = nil       -- { report, got, all, said } while updating
local details = false    -- the system's own words shown, under Details
local details_y = nil    -- where Details is drawn, for a click

local function measure()
  lines = ui.wrapped(said.why, ROOM)
  said_lines = ui.wrapped(said.said, ROOM - 18, "mono", 6)

  local h = PAD + gfx.height("heading") + 8 + #lines * (gfx.height() + 4)

  if update then h = h + 30 end

  if #said_lines > 0 then
    h = h + 12 + gfx.height() + 4
    if details then h = h + 8 + #said_lines * (gfx.height("mono") + 3) + 8 end
  end

  H = math.max(h + 12, PAD + ICON + 12) + FOOT
end

measure()

local win, err = ui.window{ title = facts.title or "Did Not Start", w = W, h = H, centre = true }

if not win then
  print("launchfail: " .. tostring(err))
  return
end

local function ask_wm(req)
  req.type = "launch"
  req.wait = false

  local reply, oops = fs.send("/Running/wm", req)

  return reply and reply.ok, oops or (reply and reply.error)
end

local body = ui.view{ x = 0, y = 0, w = W, h = H - FOOT }

--
-- **What went wrong selects by a drag** and copies (`docs/clipboard.md`
-- C3): the one text a person wants to paste somewhere - a report, a
-- message - so the title, the reason and the system's own words are drawn
-- through the kit's selection. The reason's lines join with a space again.
--
local sel = ui.selection()

body.focusable = true

function body:edit(kind) return sel:edit(kind) end
function body:can_edit(kind) return sel:can_edit(kind) end

function body:draw(g)
  local face = theme.window
  local y = PAD

  sel:begin()

  g:fill(0, 0, self.w, self.h, face)
  g:icon(PAD, PAD, (facts.icon and facts.icon ~= "" and facts.icon or "app") .. ".png", ICON)

  -- The badge: a ! when there is something to do, a cross when not.
  local bad = facts.kind == "stopped" or (said.said or ""):find("no such program", 1, true)
              or (said.said or ""):find("no such file", 1, true)
  local bx, by = PAD + ICON - 16, PAD + ICON - 16

  g:fill_round(bx, by, 22, 22, bad and theme.bad or 0xfff2b233, 22 // 2)
  g:text(bx + (22 - gfx.measure(bad and "x" or "!", "heading")) // 2, by + 1,
         bad and "x" or "!", 0xffffffff, bad and theme.bad or 0xfff2b233, "heading")

  sel:put(g, TX, y, said.title, theme.text, face, "heading")
  y = y + gfx.height("heading") + 8

  for i, line in ipairs(lines) do
    sel:put(g, TX, y, line, theme.text, face, nil, nil, { goes_on = i < #lines })
    y = y + gfx.height() + 4
  end

  if update then
    local frac = (update.all and update.all > 0) and math.min(1, update.got / update.all) or 0

    y = y + 6
    g:fill_round(TX, y, ROOM, 6, theme.sunken, 3)
    if frac > 0 then g:fill_round(TX, y, math.max(6, math.floor(ROOM * frac)), 6, theme.accent, 3) end
    g:text(TX, y + 10, update.all and ("%s of %s"):format(why.size(update.got), why.size(update.all))
                       or "Connecting…", theme.text_dim, face, "mono")
    y = y + 24
  end

  -- Details: the system's own words, for a report, shown on a click.
  if #said_lines > 0 then
    y = y + 12
    details_y = y
    local ay = y + gfx.height() // 2

    if details then
      g:triangle(TX, ay - 3, TX + 8, ay - 3, TX + 4, ay + 3, theme.text_dim)
    else
      g:triangle(TX + 1, ay - 4, TX + 1, ay + 4, TX + 7, ay, theme.text_dim)
    end
    g:text(TX + 14, y, "Details", theme.text_dim, face)
    y = y + gfx.height() + 4

    if details then
      local bh = 8 + #said_lines * (gfx.height("mono") + 3) + 8
      local sy = y + 8

      g:fill_round(TX, y, ROOM, bh, theme.sunken, 7)

      for i, line in ipairs(said_lines) do
        sel:put(g, TX + 9, sy, line, theme.text_dim, theme.sunken, "mono", nil,
                { goes_on = i < #said_lines })
        sy = sy + gfx.height("mono") + 3
      end
    end
  else
    details_y = nil
  end
end

local place

function body:mouse(action, x, y)
  -- Details' row opens and closes them; everywhere else the pointer selects.
  local on_details = details_y and x >= TX and y >= details_y
                     and y < details_y + gfx.height() + 4

  if not on_details or action ~= "press" then return sel:pointer(action, x, y) end

  details = not details
  measure()
  body.h = H - FOOT
  if win.resize then win:resize(W, H) end
  place()
  win.dirty = true
  return true
end

win:add(body)

local buttons = {}

function place()
  local right, left = W - PAD, PAD

  for i = #buttons, 1, -1 do
    local b = buttons[i]

    b.y = H - FOOT + 14

    if b.spec.left then
      b.x, left = left, left + b.w + 10
    else
      b.x = right - b.w
      right = b.x - 10
    end
  end
end

local function done(ok, words)
  print(("launchfail: %s - %s"):format(tostring(facts.program), words))
  win:close()
end

-- The actions the buttons name (`launchwhy.explain`).
local act = {}

function act.close() done(true, "closed") end

function act.retry()
  local ok, oops = ask_wm({ program = facts.program })

  done(ok, ok and "asked for again" or ("could not ask: " .. tostring(oops)))
end

function act.tracker()
  ask_wm({ program = "tracker", args = files.quote(files.parent(tostring(facts.program))) })
  done(true, "shown in Tracker")
end

function act.log()
  ask_wm({ program = "logview" })
  done(true, "the log opened")
end

local show

function act.update()
  local report = ("/Temporary/launchfail-update-%d.txt"):format(sys.ticks() % 1000000007)

  fs.write(report, "")

  local ok, oops = ask_wm({ program = "pkg",
                            args = ("install %s --report %s"):format(facts.package, report) })

  if not ok then
    said.why = "pkg would not start: " .. tostring(oops)
    show({ { text = "OK", action = "close", go = true } })
    return
  end

  update = { report = report, got = 0, all = nil, heard = sys.ticks() }
  said.title = "Updating " .. tostring(facts.title or facts.package)
  said.why = ("Downloading… %s opens when done."):format(tostring(facts.title or facts.package))
  print(("launchfail: updating %s for %s"):format(facts.package, tostring(facts.program)))
  show({ { text = "Stop", action = "close" } })
end

function show(specs)
  for _, b in ipairs(buttons) do win:remove(b) end

  buttons = {}

  local default

  for _, spec in ipairs(specs) do
    local b = ui.button{ text = spec.text, go = spec.go or nil }

    b.spec = spec
    b.on_click = function() act[spec.action]() end
    buttons[#buttons + 1] = b
    win:add(b)

    if spec.go then default = b end
  end

  measure()
  body.h = H - FOOT
  if win.resize then win:resize(W, H) end
  place()

  if default then win:focus_on(default) end
  win.dirty = true
end

show(said.buttons)

function win:on_key(c)
  if c == 27 then
    act.close()
    return true
  elseif c == 10 or c == 13 then
    for _, b in ipairs(buttons) do
      if b.spec.go then act[b.spec.action]() return true end
    end
  end

  return false
end

-- An update followed through `pkg`'s report, four times a second.
local asked = 0

function win:on_frame()
  if not update then return false end

  self.poll_wait_ticks = 10

  local now = sys.ticks()

  if now - asked < counter_hz // 4 then return false end

  asked = now

  local text = fs.read(update.report)

  text = type(text) == "string" and text or ""

  local last

  for line in text:gmatch("[^\n]+") do
    local a, b = line:match("^progress (%d+) (%d+)$")

    if a then update.got, update.all = tonumber(a), tonumber(b)
    elseif not line:match("^done ") then last = line end
  end

  if text:find("done ok", 1, true) then
    local ok = ask_wm({ program = facts.program })

    done(ok, "updated, and opened")
  elseif text:find("done failed", 1, true) then
    update = nil
    facts.kind, facts.said = "install", last or "it did not install"
    said = why.explain(facts)
    show(said.buttons)
  end

  self.dirty = true
  return true
end

print(("launchfail: %s - %s"):format(tostring(facts.program), said.title))
win:run()
