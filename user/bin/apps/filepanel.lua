-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon tracker
-- kosmos: name Open and Save
-- kosmos: section none
-- kosmos: folders all
-- kosmos: needs blocks usb sandboxes models answers permissions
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

-- Hands over the files a person dropped or pasted, each "r" or "w" and its
-- path, those the program does not reach already.
local function hand_all(paths)
  local held, wanted = fs.held(q.asker), {}
  local answer, cap = { type = "panel_answer" }, nil

  for _, p in ipairs(held and paths or {}) do
    local has = fs.reaches(held, p:sub(2))

    if has ~= "w" and has ~= p:sub(1, 1) then wanted[#wanted + 1] = p end
  end

  if wanted[1] then
    cap, answer.given = fs.narrow(wanted)

    if not cap or not fs.narrow_for(cap, q.asker) then
      print("filepanel: couldn't hand over the files: " .. tostring(answer.given))
      answer.given, cap = nil, nil
    end
  end

  fs.send(WM, answer, cap)
end

if q.mode == "given" then return hand_all(q.paths) end

-- Hands `path` to the program that asked. One held to its folders gets a
-- capability to it, to change unless `how` is "r", or none when it reaches it
-- already. One that steps through folders gets the file's folder to read.
local function hand(path, as, how)
  local answer, cap = { type = "panel_answer", chosen = path, as = as }, nil
  local held, why = fs.held(q.asker)

  if held == nil then
    print("filepanel: " .. tostring(why))
    answer.chosen = nil
  elseif held and path:sub(1, 6) == "/Home/" and fs.reaches(held, path) ~= "w" then
    local folder = q.mode ~= "folder" and q.mode ~= "allow" and fs.beside(q.program, path) or nil

    cap, answer.given = fs.narrow({ (how or "w") .. path, folder })

    if not cap or not fs.narrow_for(cap, q.asker) then
      print("filepanel: couldn't hand over the file: " .. tostring(answer.given))
      answer.chosen, answer.given, cap = nil, nil, nil
    end
  end

  answered = true

  local ok, no = fs.send(WM, answer, cap)

  if not ok then print("filepanel: " .. tostring(no)) end
end

--------------------------------------------------------------------------
-- What each program was given, for Open Recent another day: a line a file,
-- "r" or "w" and its path, newest first. No program held to its folders
-- reaches these lists.
--------------------------------------------------------------------------

local LISTS, MOST = "/Answers/files", 64

local function list_of(program)
  return ("%s/%s.txt"):format(LISTS, tostring(program):sub(2):gsub("/", "-"))
end

local function handed()
  local list = {}

  -- What its files were then is what was trusted (`docs/security.md` D7).
  if not fs.permit_same(q.program) then return list end

  local text = fs.read(list_of(q.program))

  for how, path in (type(text) == "string" and text or ""):gmatch("([rw])(/Home/[^\n]+)") do
    list[#list + 1] = { how = how, path = path }
  end

  return list
end

-- Remembers a file the program reaches now, unless its own folders reach it.
local function keep(path)
  local held, own = fs.held(q.asker), fs.folders_of(q.program)
  local how = held and fs.reaches(held, path)

  if not how or own and fs.reaches(own, path) == how then return end

  local lines = { how .. path }

  for _, e in ipairs(handed()) do
    if e.path ~= path and #lines < MOST then lines[#lines + 1] = e.how .. e.path end
  end

  fs.permit_remember(q.program)

  for _, folder in ipairs({ "/Answers", LISTS }) do
    fs.send(folder, { type = "mkdir" })         -- refused when it is there
  end

  local ok, why = fs.write(list_of(q.program), table.concat(lines, "\n") .. "\n")

  print(("filepanel: %s for %s: %s"):format(ok and "remembered" or "couldn't remember", q.program,
        ok and path or tostring(why)))
end

-- Gives back a file the program had before.
local function again(path)
  for _, e in ipairs(handed()) do
    if e.path == path and fs.getattr(path) then
      print(("filepanel: gave %s back to %s"):format(path, q.program))
      return hand(path, nil, e.how)
    end
  end

  fs.send(WM, { type = "panel_answer" })
end

if q.mode == "keep" or q.mode == "again" then
  local path = tostring(q.start)

  if path:match("^/Home/.") and not (path .. "/"):find("/%.%.?/") then
    if q.mode == "keep" then keep(path) else again(path) end
  end

  return
end

-- A place a person's documents go is made the first time one is saved.
if q.mode == "save" and q.start == "/Home/Documents" and not fs.getattr(q.start) then
  fs.send(q.start, { type = "mkdir" })
end

-- Asks whether the program may change the folder a file is in. Only one that
-- steps through folders may ask.
if q.mode == "allow" then
  local folder = fs.beside(q.program, tostring(q.start))
  local win

  if folder and not (q.start .. "/"):find("/%.%.?/") then
    local short = folder:match("([^/]+)$")
    local title = (fs.getattr(q.program) or {}).title or q.program:match("([^/]+)%.lua$") or q.program

    win = use("/Kosmos/Libraries/question.lua").show(title, ("Let %s change %s?"):format(title, short),
      ("%s can read the files in this folder. If you allow it, it can also change, add and delete files "
       .. "there, and in the folders inside it, until you close %s."):format(title, title),
      function(on) if on then hand(folder:sub(2)) end end, "filepanel")
  end

  if win then win:run() end
  if not answered then fs.send(WM, { type = "panel_answer" }) end
  return
end

local start = type(q.start) == "string" and q.start:sub(1, 1) == "/" and fs.getattr(q.start) and q.start

local win, why = view.show({
  start = start or "/Home", title = q.title, name = q.name, button = q.button, program = q.program,
  filter = endings(q.endings), opens_folder = endings(q.folders), as = q.as, as_value = q.as_value,
  with = q.endings,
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
