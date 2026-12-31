-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon automations
-- kosmos: name Automations
-- kosmos: section none
-- kosmos: folders none
-- The question a person is asked the first time an automation, or a program
-- from outside /Kosmos, uses an application (`docs/automations.md` A5). The
-- window manager opens it (`wm/consent.lua`), says what is asked and takes
-- the answer from this process alone.

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = ui.theme

local q, err = fs.send("/Running/wm", { type = "drive_asked" })

if not q or not q.ok then
  print("allowdrive: " .. tostring(err or (q and q.error)))
  return
end

local W, PAD, FOOT = 420, 20, 58

-- What the step is about to do, in words.
local function doing()
  local kind, name = tostring(q.control or ""):match("^([^/]+)/(.+)$")

  if q.what == "press" and kind == "button" then return ("press %s's %s button"):format(q.app, name) end
  if q.what == "press" and kind == "menu" then
    return ("choose %s in %s's menu"):format(name:match("[^/]+$"), q.app)
  end
  if q.what == "press" and name then return ("press %s in %s"):format(name:match("[^/]+$"), q.app) end
  if q.what == "write" and name then return ("change %s in %s"):format(name:match("[^/]+$"), q.app) end
  if q.what == "keys" then return ("press keys in %s"):format(q.app) end
  if q.what == "close" then return ("close %s"):format(q.app) end
  return ("click in %s"):format(q.app)
end

local title = ("Let %s use %s?"):format(q.because and ("\"%s\""):format(q.because) or q.driver, q.app)
local first = ("It is about to %s."):format(doing())
local rest = q.runner
  and ("Any automation can then press %s's buttons, choose its menu items and type into its fields, until you take it back in Preferences."):format(q.app)
  or ("%s can then press %s's buttons, choose its menu items and type into its fields, until you take it back in Preferences."):format(q.driver, q.app)

local room = W - 2 * PAD
local win, why = ui.window{ title = "Automations", w = W, h = 162, centre = true }

if not win then
  print("allowdrive: " .. tostring(why))
  return
end

-- Measured once the window is open, which is when its fonts are here.
local head = ui.wrapped(title, room, "heading")
local body = ui.wrapped(first .. " " .. rest, room, "ui")
local H = PAD + #head * (gfx.height("heading") + 2) + 8 + #body * (gfx.height("ui") + 4) + FOOT

win:resize(W, H)

local words = ui.view{ x = 0, y = 0, w = W, h = H - FOOT }

function words:draw(g)
  local y = PAD

  g:fill(0, 0, self.w, self.h, theme.window)

  for _, line in ipairs(head) do
    g:text(PAD, y, line, theme.text, theme.window, "heading")
    y = y + gfx.height("heading") + 2
  end

  y = y + 8

  for _, line in ipairs(body) do
    g:text(PAD, y, line, theme.text_dim, theme.window, "ui")
    y = y + gfx.height("ui") + 4
  end
end

win:add(words)

local function answer(on)
  local r, no = fs.send("/Running/wm", { type = "drive_answer", on = on })

  if not (r and r.ok) then print("allowdrive: answer refused: " .. tostring(no or (r and r.error))) end
  win:close()
end

local allow = ui.button{ text = "Allow", go = true, on_click = function() answer(true) end }
local deny = ui.button{ text = "Don't Allow", on_click = function() answer(false) end }

allow.x, allow.y = W - PAD - allow.w, H - FOOT + 14
deny.x, deny.y = allow.x - 10 - deny.w, allow.y
win:add(deny)
win:add(allow)

function win:on_key(c)
  if c == 27 then answer(false) return true end
  return false
end

print(("allowdrive: asks at %d,%d and %d,%d"):format(deny.x + deny.w // 2, deny.y + deny.h // 2,
      allow.x + allow.w // 2, allow.y + allow.h // 2))
win:run()
