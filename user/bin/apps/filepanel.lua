-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon tracker
-- kosmos: name Open and Save
-- kosmos: section none
-- The Open and Save window, for the program that asked (`panel.lua`). This
-- program reads all of `/Home`; the one that asked gets what the person
-- chooses, as a capability to that path alone (`docs/confine.md` C6). The
-- window manager starts it and says who asked and for what.

local view = use("/Kosmos/Libraries/panelview.lua")

local WM = "/Running/wm"
local q, err = fs.send(WM, { type = "panel_asked" })

if not q then
  print("filepanel: " .. tostring(err))
  return
end

-- What a name has to end with, or nil for any.
local function endings(list)
  if type(list) ~= "table" or #list == 0 then return nil end

  return function(name)
    local ending = name:lower():match("%.([^.]+)$")

    for _, e in ipairs(list) do if ending == e then return true end end
    return false
  end
end

local answered = false

-- Hands `path` to the program that asked. One held to its folders gets a
-- capability to it, unless it reaches it already.
local function hand(path, as)
  local answer, cap = { type = "panel_answer", chosen = path, as = as }, nil
  local held, why = fs.held(q.asker)

  if held == nil then
    print("filepanel: " .. tostring(why))
    answer.chosen = nil
  elseif held and path:sub(1, 6) == "/Home/" and fs.reaches(held, path) ~= "w" then
    cap, answer.given = fs.narrow({ "w" .. path })

    if not cap or not fs.narrow_for(cap, q.asker) then
      print("filepanel: couldn't hand over the file: " .. tostring(answer.given))
      answer.chosen, answer.given, cap = nil, nil, nil
    end
  end

  answered = true

  local ok, no = fs.send(WM, answer, cap)

  if not ok then print("filepanel: " .. tostring(no)) end
end

local start = type(q.start) == "string" and q.start:sub(1, 1) == "/" and fs.getattr(q.start) and q.start

local win, why = view.show({
  start = start or "/Home", title = q.title, name = q.name, button = q.button, program = q.program,
  filter = endings(q.endings), opens_folder = endings(q.folders), as = q.as, as_value = q.as_value,
  x = q.x, y = q.y, on_choose = hand,
}, q.mode)

if not win then
  print("filepanel: " .. tostring(why))
  return
end

-- Closes when the program that asked has ended, looked at once a second.
local SECOND = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local looked = sys.ticks()

function win:on_frame()
  if sys.ticks() - looked < SECOND then return end

  looked = sys.ticks()
  if not fs.send(WM, { type = "panel_asked" }) then self:close() end
end

-- Where the panel's own part begins, for whoever drives it from outside.
print(("panel: %s at %d,%d for %s, in %s"):format(q.mode, win.origin_x or 0,
      (win.origin_y or 0) + (win.head_h or 0), tostring(q.program), start or "/Home"))
win:run()

-- Closed with nothing chosen.
if not answered then fs.send(WM, { type = "panel_answer" }) end
