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

local q, err = fs.send("/Running/wm", { type = "drive_asked" })

if not q or not q.ok then
  print("allowdrive: " .. tostring(err or (q and q.error)))
  return
end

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

local win, why = use("/Kosmos/Libraries/question.lua").show("Automations", title, first .. " " .. rest, function(on)
  local r, no = fs.send("/Running/wm", { type = "drive_answer", on = on })

  if not (r and r.ok) then print("allowdrive: answer refused: " .. tostring(no or (r and r.error))) end
end, "allowdrive")

if win then win:run() else print("allowdrive: " .. tostring(why)) end
