-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon image
-- kosmos: name Preview
-- kosmos: section Work
-- kosmos: about Any file, shown
-- kosmos: opens png jpg jpeg gif webp pdf mp3 wav mp4 m4v mov md txt docx zip
-- kosmos: image media optional
-- Preview: any file, shown in a window (`docs/preview.md`).
--
--   preview                       an empty window, and Open
--   preview /Home/harbour.jpg     a file, and the folder it is in
--   preview --at 3 FILE           from a PDF's page, or a song's second
--
-- What a file looks like is `preview.lua`'s, the view Quick Look shows in
-- Tracker. Here are the window round it, the folder, and the menu.
--
-- It prints "preview: showing NAME - kind, facts" for each file shown.

local ui        = use("/Kosmos/Libraries/ui.lua")
local files     = use("/Kosmos/Libraries/files.lua")
local filetypes = use("/Kosmos/Libraries/filetypes.lua")
local photos    = use("/Kosmos/Libraries/photos.lua")
local formats   = use("/Kosmos/Libraries/formats.lua")
local preview   = use("/Kosmos/Libraries/preview.lua")
local panel     = use("/Kosmos/Libraries/panel.lua")
local keys      = use("/Kosmos/Libraries/keys.lua")

local theme, L = ui.theme, ui.layout
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local RESTS = HZ * 15 // 100    -- arrows closer than this are one held down

local path, place = nil, nil

do
  local words = files.words(args)
  local i = 1

  while i <= #words do
    if words[i] == "--at" then
      place, i = tonumber(words[i + 1]), i + 2
    else
      path, i = path or words[i], i + 1
    end
  end
end

local screen_w, screen_h = 1280, 800

do
  local s = gfx.screen()

  if s then screen_w, screen_h = s:size() end
end

local W = math.max(480, math.min(900, screen_w - 80))
local H = math.max(360, math.min(640, screen_h - 120))
local win, err = ui.window{ title = "Preview", w = W, h = H, x = 130, y = 64,
                            header = true, drops = true }

if not win then
  print("preview: " .. tostring(err))
  return
end

local function name_of(p) return tostring(p):match("([^/]+)$") or tostring(p) end

local function launch(program, words)
  local r, why = fs.send("/Running/wm", { type = "launch", program = program, args = words })

  if not (r and r.ok) then win:notice("Couldn't open it: " .. tostring(why or r and r.error)) end
  return r and r.ok
end

--------------------------------------------------------------------------
-- The file, and the folder it is in.
--------------------------------------------------------------------------

local folder = nil              -- `photos.folder`, of every file
local header, open_in, empty    -- made below
local view = preview.new{ x = 0, y = L.head, w = W, h = H - L.head,
                          follow = { "left", "right", "top", "bottom" } }
local feeder = view:feeder()
local waiting = false           -- a file named in the header and not shown yet
local stepped_at = -RESTS

view.focusable = true
function view.on_page(at, of) print(("preview: page %d of %d"):format(at, of)) end
view.hidden = true

-- The program other than this one that opens a file, or nil.
local function other_opener(e)
  local kind = filetypes.kind_of(e.path, e.attrs)
  local now = kind and filetypes.current(kind)

  if now and now ~= "preview" then return now end

  for _, program in ipairs(kind and filetypes.openers(kind) or {}) do
    if program ~= "preview" then return program end
  end
end

-- What opening a file there is called: Tracker unpacks an archive.
local function open_words(e, program)
  return formats.kind(e.path, e.attrs) == "archive" and program == "tracker" and "Extract"
         or "Open in " .. filetypes.app_name(program)
end

local function current() return folder and folder:current() end

-- The header, from what is known of the file by its name.
local function name_it()
  local e = current()
  local program = e and other_opener(e)

  header.title = e and name_of(e.path) or "Preview"
  header.sub = ""
  open_in.hidden = program == nil
  open_in.text = program and open_words(e, program) or ""
  open_in:fit()
  win:retitle(e and "Preview - " .. name_of(e.path) or "Preview")
  win.dirty = true
end

local function show()
  local e = current()

  waiting, feeder.hurry = false, false
  if not e then return end

  view.hidden, empty.hidden = false, true
  win:focus_on(view)
  view:show(e.path, e.attrs, place)
  place = nil
  header.sub = view.brief
  feeder:pace(view:sounding())
  win.dirty = true
  print(("preview: showing %s - %s, %s; %s"):format(name_of(e.path), view.kind, view.brief,
                                                    folder:where()))
end

-- The next file, or the one before. Held down, an arrow names each file as
-- it goes past, and the one it stops at is shown.
local function step(by)
  if not folder or not folder:step(by) then return false end

  local now = sys.ticks()
  local held = now - stepped_at < RESTS

  stepped_at = now
  name_it()

  if held then
    waiting, feeder.hurry = true, true
    feeder:pace(true)
  else
    show()
  end

  return true
end

function feeder:on_tick()
  if waiting and sys.ticks() - stepped_at >= RESTS then show() end
  if view:sounding() then win.dirty = true end
end

local function open_path(p)
  local dir, name = files.parent(p), name_of(p)

  folder = photos.folder(dir, files.entries(dir) or {}, name, function() return true end)

  -- A file its folder does not list, as in one that cannot be read.
  if not current() or current().name ~= name then
    folder = photos.folder(dir, { { name = name, kind = "file", attrs = fs.getattr(p) or {} } },
                           name, function() return true end)
  end

  win:watch_folder(dir, function()
    local was = current()

    folder:refresh(files.entries(dir) or {})

    local e = current()

    if not e then
      view:release()
      view.hidden, empty.hidden = true, false
    end

    if (e and e.path) ~= (was and was.path) then
      name_it()
      show()
    end
  end)

  name_it()
  show()
end

-- A link in a document: a page of the web in the browser, a file beside it
-- here when it can be shown, and in what opens it otherwise.
function view.on_link(address)
  print("preview: link " .. address)

  if address:match("^https?://") then
    win:ask_with("/Kosmos/Libraries/weblink.lua", "open", address, function(ok, why)
      if not ok then win:notice("Couldn't open it: " .. tostring(why)) end
    end)
    return
  end

  local name = address:gsub("#.*$", "")
  local to = files.abs(name, files.parent(current().path))
  local attrs = name ~= "" and fs.getattr(to)

  if name == "" then return end
  if not attrs then return win:notice("There is no file " .. name) end
  if attrs.kind == "directory" then return launch("tracker", files.quote(to)) end
  if formats.kind(to, attrs) then return open_path(to) end

  local program = filetypes.opener(to, attrs)

  if program then launch(program, files.quote(to)) else win:notice("Nothing opens " .. name) end
end

local function open_one()
  local chooser = panel.open{ start = path and files.parent(path) or "/Home", on_choose = open_path }

  if chooser then chooser:run() end
end

-- In its full application, from the same second of a film.
local function open_there()
  local e = current()
  local program = e and other_opener(e)

  if not program then return end

  local at = view.kind == "film" and view:place()
  local words = files.quote(e.path)

  if at then words = ("--at %.2f %s"):format(at, words) end
  if launch(program, words) then print(("preview: opened %s with %s"):format(e.path, program)) end
end

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

local back = ui.iconbutton{ icon = "back", name = "previous", on_click = function() step(-1) end }
local forward = ui.iconbutton{ icon = "forward", name = "next", on_click = function() step(1) end }
local out = ui.iconbutton{ icon = "minus", name = "zoom out", fold = 1,
                           on_click = function() view:zoom_by(-1) end }
local into = ui.iconbutton{ icon = "plus", name = "zoom in", fold = 1,
                            on_click = function() view:zoom_by(1) end }
local percent = ui.view{ w = 44, h = 20, fold = 1 }
local gap = ui.tool_gap()

open_in = ui.button{ text = "Open in", hidden = true, on_click = open_there }

local function zoom_words()
  local scale, fit = view:zoom()

  return fit and "Fit" or scale and ("%d%%"):format(math.floor(scale * 100 + 0.5)) or ""
end

function percent:draw(g)
  local words, role = zoom_words(), ui.type("small")

  g:text((self.w - gfx.measure(words, role)) // 2, (self.h - gfx.height(role)) // 2, words,
         theme.text_dim, nil, role)
end

local dots = ui.dots(function()
  local e = current()
  local program = e and other_opener(e)
  local zooms = view:can_zoom()
  local items = {
    { text = "Open\u{2026}", line = "open", hint = "Ctrl O", on_choose = open_one },
    { text = program and open_words(e, program) or "Open in\u{2026}",
      line = "openwith", hint = "Return", disabled = not program or nil, on_choose = open_there },
    { text = "Show in Tracker", line = "folder", disabled = not e or nil,
      on_choose = function() launch("tracker", files.quote(files.parent(e.path))) end },
    { separator = true },
    { text = "Previous File", line = "back", hint = "Left",
      disabled = not (e and folder.index > 1) or nil, on_choose = function() step(-1) end },
    { text = "Next File", line = "forward", hint = "Right",
      disabled = not (e and folder.index < folder:count()) or nil,
      on_choose = function() step(1) end },
    { separator = true },
  }

  for _, it in ipairs(zooms and {
    { text = "Zoom In", line = "plus", hint = "Ctrl +", on_choose = function() view:zoom_by(1) end },
    { text = "Zoom Out", line = "minus", hint = "Ctrl -", on_choose = function() view:zoom_by(-1) end },
    { text = "Fit", line = "fit", hint = "Ctrl 0", mark = select(2, view:zoom()) or nil,
      on_choose = function() view:zoom_to(nil) end },
    { separator = true },
  } or {}) do
    items[#items + 1] = it
  end

  items[#items + 1] = { text = "Info", line = "info", disabled = not e or nil,
                        on_choose = function() launch("info", files.quote(e.path)) end }
  items[#items + 1] = ui.shortcuts_foot()
  return items
end)

header = ui.header{ x = 0, y = 0, w = W, title = "Preview", sub = "", title_bar = true,
                    left = { back, forward },
                    right = { out, percent, into, gap, open_in, dots } }

local measure = header.measure

function header:measure()
  local zooms = view:can_zoom()

  back.disabled = not (folder and folder.index > 1)
  forward.disabled = not (folder and folder.index < folder:count())
  for _, t in ipairs({ out, percent, into, gap }) do t.hidden = not zooms end
  return measure(self)
end

-- Nothing opened yet.
empty = ui.view{ x = 0, y = L.head, w = W, h = H - L.head,
                 follow = { "left", "right", "top", "bottom" } }
local open_here = ui.button{ text = "Open\u{2026}", go = true, on_click = open_one }

empty:add(open_here)

function empty:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)

  local words = folder and "This folder has no files" or "Open a file to see it here"

  g:text((self.w - gfx.measure(words, "label")) // 2, self.h // 2 - 30, words, theme.text, nil,
         "label")
  open_here.x, open_here.y = (self.w - open_here.w) // 2, self.h // 2
end

function win:on_key(c)
  local k, mods = keys.parts(c)

  if mods & keys.CTRL ~= 0 then
    if k == 111 then open_one() return true end                          -- O
    if k == 48 then view:zoom_to(nil) win.dirty = true return true end   -- 0
    if k == 61 or k == 43 then view:zoom_by(1) win.dirty = true return true end
    if k == 45 then view:zoom_by(-1) win.dirty = true return true end
    return false
  end

  if mods ~= 0 then return false end

  if k == keys.RIGHT then step(1) return true end
  if k == keys.LEFT then step(-1) return true end
  if k == keys.SPACE then return view:play_or_pause() end
  if k == keys.ESCAPE then win:close() return true end
  if k == 10 or k == keys.ENTER then open_there() return true end

  -- Up and Down move through a document that scrolls, else through the folder.
  if k == keys.DOWN then return view:scroll(60) or step(1) end
  if k == keys.UP then return view:scroll(-60) or step(-1) end
  if k == keys.PAGEDOWN then return view:scroll(view.h - 60) end
  if k == keys.PAGEUP then return view:scroll(60 - view.h) end

  return false
end

-- Dropped from Tracker, one path a line: the first opens.
function win:on_drop(kind, payload)
  local first = kind == "files" and payload:match("^[^\n]+")

  if not first then return false end

  open_path(first)
  return true
end

-- The view first, so the keyboard is its from the start.
win:add(view)
win:add(empty)
win:add(header)
win:add(feeder)

if path then open_path(path) end

win:run()
view:release()
