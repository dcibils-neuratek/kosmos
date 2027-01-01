-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The App Access window: what each application reaches, and a switch to take
-- it back.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon appaccess
-- kosmos: name App Access
-- kosmos: section System
-- kosmos: about What each application reaches, and a way to take it back
-- kosmos: needs permissions answers
-- kosmos: words security privacy permission allow folders camera sandbox
-- kosmos: place files | Files Applications Reach | folders privacy
-- kosmos: place camera | Applications That Use the Camera | camera privacy
-- kosmos: place other | Applications That Use Others | automation control
-- kosmos: place activity | What You Allowed | activity history
-- kosmos: folders all
--
--   appaccess [files | camera | other | activity | PROGRAM]
--
-- `docs/security.md` D7, drawn in `docs/appaccess.html`. Everything is asked
-- on the window's worker, through `appaccess.lua`. Only a person may use this
-- window: the window manager refuses every script here (`wm/panels.lua`).

local ui = use("/Kosmos/Libraries/ui.lua")
local access = use("/Kosmos/Libraries/appaccess.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local files = use("/Kosmos/Libraries/files.lua")

local L = ui.layout
local W, H, SIDE = 760, 690, 200

local PAGES = { { id = "apps", name = "Applications", icon = "apps" }, { gap = true },
                { id = "files", name = "Files", icon = "folder" },
                { id = "camera", name = "Camera", icon = "camera" },
                { id = "other", name = "Other Applications", icon = "useapps" }, { gap = true },
                { id = "activity", name = "Activity", icon = "activity" } }
local NAME = {}

for _, p in ipairs(PAGES) do if p.id then NAME[p.id] = p.name end end

local LINES = { camera = "camera", midi = "music", bluetooth = "bluetooth", tiles = "map", discovery = "network",
                sandboxes = "system", models = "memory", gpu = "display", wifi = "wifi" }

local words = files.words(args or "")
local page = NAME[words[1]] and words[1] or "apps"
local chosen = not NAME[words[1]] and words[1] or nil       -- the program whose page is shown

local win, err = ui.window{ title = "App Access", w = W, h = H, x = 180, y = 80, header = true }

if not win then
  print("appaccess: " .. tostring(err))
  return
end

local now, trouble                  -- what `look` last said, or why it said nothing
local changing = 0                  -- changes sent and not yet answered
local rebuild

local function go_back() rebuild("apps") end

local back = ui.iconbutton{ icon = "back", name = "Back", on_click = go_back, hidden = true }
local header = ui.header{ x = 0, y = 0, w = W, title = "App Access", title_bar = true, left = { back },
                          right = { ui.dots(function()
                            local items = { { heading = true, text = "Show" } }

                            for _, p in ipairs(PAGES) do
                              if p.id then
                                items[#items + 1] = { text = p.name, line = p.icon,
                                                      mark = page == p.id and not chosen,
                                                      on_choose = function() rebuild(p.id) end }
                              end
                            end

                            items[#items + 1] = ui.shortcuts_foot()
                            return items
                          end) } }

local cards = ui.cards{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head, width = 480, scrolls = true }
local side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2, name = "Pages",
                         items = PAGES, selected = page, follow = { "left", "top", "bottom" },
                         on_select = function(_, id) rebuild(id) end }
local ground = ui.view{ x = 0, y = 0, w = SIDE, h = H, follow = { "left", "top", "bottom" } }

function ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, "line_soft")
end

win:add(ground)
win:add(side)
win:add(cards)
win:add(header)

--------------------------------------------------------------------------
-- Asking.
--------------------------------------------------------------------------

local LOOK = [[return use("/Kosmos/Libraries/appaccess.lua").look(...)]]
local ACT = [[return use("/Kosmos/Libraries/appaccess.lua").act(table.unpack(...))]]

local function look()
  win:ask(LOOK, chosen, function(st, why)
    if changing > 0 then return end

    now, trouble = st or now, not st and tostring(why or "no answer") or nil
    rebuild()
  end, "look")
end

-- One change: `access[call]`, drawn first by whoever calls this. `kept` is
-- what to say when the application has it until it closes.
local function act(kept, call, ...)
  changing = changing + 1
  win:ask(ACT, { chosen or false, call, ... }, function(st, why)
    changing = changing - 1

    if not st then
      print("appaccess: it did not change: " .. tostring(why))
      win:notice("Nothing changed: " .. tostring(why) .. ".")
      look()
    elseif changing == 0 then
      now = st
      if st.kept and kept then win:notice(kept) end
      print("appaccess: changed " .. call .. (st.kept and ", until it closes" or ""))
      rebuild()
    end
  end, call)
end

--------------------------------------------------------------------------
-- The pages.
--------------------------------------------------------------------------

local function button(text, name, on_click)
  local b = ui.button{ text = text, on_click = on_click }

  b.name = name
  b:fit()
  return b
end

local function app_of(program)
  for _, a in ipairs(now.apps) do
    if a.program:lower() == program or a.program == program then return a end
    if (a.program:match("([^/]+)%.lua$") or "") == program then return a end
  end
end

-- The application a record belongs to: its file, or the folder it is in.
local function app_in(unit)
  for _, a in ipairs(now.apps) do
    local program = a.program:gsub("^/Kosmos/Apps/([^/]+/)", "/Home/System/Apps/%1")

    if a.program == unit or program:sub(1, #unit + 1) == unit .. "/" then return a end
  end
end

local function show(app)
  chosen = app.program
  rebuild()
end

local function switch(app, want, name)
  return ui.switch{ on = want.on, name = name, on_change = function(_, on)
    want.on = on
    act(("%s %s when you close it and open it again."):format(app.name, on and "gets this" or "loses this"),
        "set", app.program, want.want, on)
  end }
end

-- What an application reaches, in a line.
local function in_words(app)
  local out = {}

  if app.changed then return "Its files changed, so it lost what you allowed" end

  for _, want in ipairs(app.wants) do
    if want.on then out[#out + 1] = access.in_words(want.want) end
  end

  if #app.files > 0 then
    out[#out + 1] = #app.files == 1 and "1 file you opened" or ("%d files you opened"):format(#app.files)
  end

  local said = #out > 0 and table.concat(out, ", ") or "nothing of yours"

  return said:sub(1, 1):upper() .. said:sub(2)
end

local function app_rows(pick, row)
  local rows = {}

  for _, app in ipairs(now.apps) do
    if pick(app) then rows[#rows + 1] = row(app) end
  end

  return rows
end

local function apps()
  local function row(app)
    return { icon = app.icon, label = app.name, note = in_words(app), go = function() show(app) end }
  end

  local out = { { name = "Installed", rows = app_rows(function(a) return a.from ~= "person" end, row) } }
  local own = app_rows(function(a) return a.from == "person" end, row)

  if #own > 0 then out[2] = { name = "Not from Packages", rows = own } end

  out[#out].note = "Each application also has a folder and settings of its own, which no switch takes away."
  return out
end

local function where_from(app)
  return app.from == "kosmos" and "Part of Kosmos"
         or app.from == "packages" and "From Packages" .. (app.version and ", version " .. app.version or "")
         or app.program
end

local function one(app)
  local out = { { banner = { picture = app.icon, title = app.name, note = where_from(app),
                             control = app.running and not app.part and button("Stop", "Stop", function()
                               act(nil, "stop", app.program)
                             end) or nil } } }
  local folders, devices = {}, {}

  if app.changed then
    out[1].note = "Its files changed, so it lost what you allowed. Open it and Kosmos asks you again."
    return out
  end

  for _, want in ipairs(app.wants) do
    local list = (want.folder or want.all) and folders or devices
    local note = want.folder and ("/Home/%s, %s"):format(want.folder, want.read and "read" or "read and change")
                 or want.all and "Every folder in /Home"
                 or app.from == "person" and not want.asked and "Never asked" or nil

    list[#list + 1] = { line = list == folders and "folder" or LINES[want.want] or "system",
                        label = want.words, note = app.part or note,
                        value = app.part and "Part of Kosmos" or nil,
                        control = not app.part and switch(app, want) or nil }
  end

  for _, f in ipairs(app.files) do
    local name = f.path:match("([^/]+)$")

    folders[#folders + 1] = { line = "document", label = name, note = "You opened it, in " .. f.path:match("^(.*)/"),
                              control = button("Take Back", "Take Back " .. name, function()
                                act(app.name .. " keeps this file until you close it.",
                                    "forget_file", app.program, f.path)
                              end) }
  end

  if #folders == 0 then folders[1] = { label = "Nothing of yours" } end

  out[2] = { name = "Files", rows = folders }
  if #devices > 0 then out[3] = { name = "This computer", rows = devices } end
  return out
end

local function file_page()
  local all, some, opened = {}, {}, {}

  for _, app in ipairs(now.apps) do
    for _, want in ipairs(app.wants) do
      if want.all then
        all[#all + 1] = { icon = app.icon, label = app.name, note = app.part,
                          value = app.part and "Part of Kosmos" or nil,
                          control = not app.part and switch(app, want) or nil }
      elseif want.folder then
        some[#some + 1] = { icon = app.icon, label = app.name,
                            note = want.folder .. (want.read and ", read" or ""),
                            control = switch(app, want, app.name .. " " .. want.folder) }
      end
    end

    if #app.files > 0 then
      opened[#opened + 1] = { icon = app.icon, label = app.name,
                              note = #app.files == 1 and "1 file" or #app.files .. " files",
                              control = button("Show", "Show " .. app.name, function() show(app) end) }
    end
  end

  local out = {}

  for _, g in ipairs{ { "All your files", all }, { "Some folders", some }, { "Files you opened", opened } } do
    if #g[2] > 0 then out[#out + 1] = { name = g[1], rows = g[2] } end
  end

  return out
end

local function camera()
  local rows = {}

  for _, app in ipairs(now.apps) do
    for _, want in ipairs(app.wants) do
      if want.want == "camera" then
        rows[#rows + 1] = { icon = app.icon, label = app.name, control = switch(app, want) }
      end
    end
  end

  if #rows == 0 then rows[1] = { label = "No application uses the camera" } end
  return { { rows = rows } }
end

local function other()
  local out, groups = {}, {}

  for _, a in ipairs(now.uses) do
    local g = groups[a.driver]

    if not g then
      g = { name = ("%s may use"):format(a.driver_name or a.driver), rows = {} }
      groups[a.driver], out[#out + 1] = g, g
    end

    g.rows[#g.rows + 1] = { label = a.app_name or a.app, control = ui.switch{ on = a.on == true,
      on_change = function(_, on)
        a.on = on
        act(nil, "use", a.driver, a.app, on)
      end } }
  end

  if #out == 0 then out[1] = { rows = { { label = "No application uses another" } } } end
  out[#out].note = "Kosmos asks you the first time an application presses another one's buttons or types into it."
  return out
end

local SAID = { y = "You allowed it", n = "You didn't allow it" }

local function event_row(e)
  local app = app_in(e.unit)
  local name = app and app.name or e.unit:match("([^/]+)$"):gsub("%.lua$", "")
  local row = { lead = e.at > 0 and clock.time_string(clock.at(e.at)) or "" }

  if e.kind == "c" then
    row.label, row.note = name .. " has changed", "It lost what you allowed"
  elseif e.kind == "k" then
    row.label, row.note = name .. " has changed", "You allowed it again"
  else
    row.label, row.note = ("%s and %s"):format(name, access.in_words(e.what)), SAID[e.kind] or ""
  end

  if app then row.control = button("Show", "Show " .. name, function() show(app) end) end
  return row
end

local function activity()
  local out, day = {}, nil

  for _, e in ipairs(now.events) do
    local d = e.at > 0 and clock.day_word(e.at, now.now) or "before the clock knew the time"

    if d ~= day then
      day = d
      out[#out + 1] = { name = d:sub(1, 1):upper() .. d:sub(2), rows = {} }
    end

    out[#out].rows[#out[#out].rows + 1] = event_row(e)
  end

  if #out == 0 then
    out[1] = { rows = { { label = "Nothing yet" } } }
  else
    out[#out + 1] = { actions = { button("Clear", "Clear", function()
      now.events = {}
      act(nil, "clear")
      rebuild()
    end) } }
  end

  return out
end

local PAGE = { apps = apps, files = file_page, camera = camera, other = other, activity = activity }

rebuild = function(id)
  if id then page, chosen = id, nil end

  local app = now and chosen and app_of(chosen)

  if app then page = "apps" end
  if id or app and cards.showing ~= app.program then cards.scroll = 0 end

  cards.showing = app and app.program or page
  side.selected = page
  back.hidden = not app
  header.sub = app and app.name or NAME[page]
  cards:set(now and (app and one(app) or PAGE[page]()) or { { banner = { icon = trouble and "warning" or "shield",
    ink = trouble and "bad" or "accent",
    title = trouble and "Couldn't read what you allowed" or "Looking at your applications\u{2026}",
    note = trouble or "" } } })
  win.dirty = true

  if now then
    print(("appaccess: %s, %d applications, %d events"):format(app and app.name or page, #now.apps, #now.events))
  end
end

function win:on_key(c)
  if c == 27 and chosen then
    go_back()
    return true
  end
end

rebuild()
look()
win:run()
