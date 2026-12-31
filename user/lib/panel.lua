-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Open and Save window, the same in every application (USB step 6d).
--
-- BeOS called this a BFilePanel and Tracker provided it, so that every
-- application's open-and-save looked the same because it *was* the same.
-- Here it is a library rather than a service for one reason: a panel served
-- by another process would have to draw into this application's window or
-- open one of its own, and the second is a window the application cannot
-- place, size, or close when it goes away. Running here, it also sees
-- exactly what this application can see, and nothing more.
--
-- **It is drawn in `drives.html`**: the same sidebar as Tracker, from
-- `/Kosmos/Libraries/sidebar.lua` - the path as a trail, and the folder as
-- Name, Size and Kind. What the application is handed is the file
-- at its real place, so no application has to know that MyPhotos exists.
--
-- **One click selects; a second click, or Enter, opens** - a folder is
-- entered and a file chosen - as in Tracker and its sidebar (`ui.md`
-- 16.8c). The button at the bottom right does the same to the selection.
--
-- **The keyboard is where the panel's work is, from the moment it opens**:
-- on the list when opening, so the arrows and Return choose without a
-- click first; on the name when saving, so typing names the file and
-- Return saves it. The first thing added - the trail - had it until 4
-- October 2026, and Return did nothing until something was clicked.
--
--   panel.open{ start = "/Home/roms/snes", title = "Open ROM",
--               filter = function(name) return name:match("%.sfc$") end,
--               opens_folder = function(name) ... end,  -- a document kept as a folder
--               on_choose = function(path) ... end }
--   panel.save{ start = "/Home", name = "untitled.lua",
--               on_choose = function(path) ... end }
--   panel.folder{ start = "/Home", title = "Share a folder", button = "Share",
--                 on_choose = function(path) ... end }
--
-- **What it is saved as, when there is a choice** (JetSki's Save page as,
-- `docs/webkit.html`): `as` lists them - a value, the words, the extension -
-- and an *As* row under the name chooses one, the name's extension
-- following it. `on_choose` is handed the value beside the path.
--
--   panel.save{ start = "/Home/Downloads", name = "Saturn.mhtml",
--               as = { { "complete", "A web page, complete - one file, with its pictures", "mhtml" },
--                      { "html", "The page's HTML only", "html" } },
--               on_choose = function(path, as) ... end }
--
-- **A folder is chosen as a file is opened** (`docs/sharing.md` N12c-2, the
-- Servers window's Share a folder of /Home): only folders are listed, a
-- second click or Return goes into one, and the button chooses the one
-- selected - or, with none to select, the folder the list is showing.
--
-- The callback gets a whole path or is never called: Cancel closes the
-- window and calls `on_cancel`, for a caller that wants to know. `filter`
-- hides files it answers false for; folders always show, because a folder
-- is how you reach the files.

local ui      = use("/Kosmos/Libraries/ui.lua")
local files   = use("/Kosmos/Libraries/files.lua")
local types   = use("/Kosmos/Libraries/filetypes.lua")
local sidebar = use("/Kosmos/Libraries/sidebar.lua")
local placelib = use("/Kosmos/Libraries/places.lua")

local theme = ui.theme

local panel = {}

local W, H   = 640, 420
local SIDE_W = 190
local TOP    = 34                     -- the trail above, the panes below
local FOOT   = 72                     -- the name, the buttons, the status

-- A name cut to fit its column - `ui.fitted`, which began here.
local fitted = ui.fitted

local function open(spec, mode)
  -- Taller by a row when saving offers a choice of what as.
  local choices = mode == "save" and spec.as and #spec.as > 0 and spec.as or nil
  local FOOT = choices and FOOT + 40 or FOOT
  local H = choices and H + 40 or H
  local as = choices and (spec.as_value or choices[1][1]) or nil

  local win, err = ui.window{
    title = spec.title or (mode == "save" and "Save" or mode == "folder" and "Choose a folder"
                           or "Open"),
    w = W, h = H,
    x = spec.x or 200, y = spec.y or 120,
  }

  if not win then return nil, err end

  local where   = spec.start or "/Home"
  local entries = {}
  local pane_h  = H - TOP - FOOT
  local name

  local status = ui.label{ x = 12, y = H - 24, w = W - 24, text = "" }
  local trail  = ui.trail{ x = 12, y = 10, w = W - 24, text = where }
  --
  -- **Tracker's sidebar** (`sidebar.lua`, `docs/openpanel.md` O2): Home,
  -- Desktop, the places a person keeps, what they pinned, the Trash, the
  -- drives and the network, the same rows from the same code. It was a tree
  -- of Places, System and Drives until 7 December 2026, while Tracker drew
  -- the drawing's list.
  --
  local side   = sidebar.new{ network = sidebar.network_listed }
  local place_items, place_by_id = side.items()
  local tree   = ui.sidebar{ x = 12, y = TOP, w = SIDE_W, h = pane_h,
                             items = place_items }

  -- Where Size ends and Kind begins, from the list's own width, so the
  -- header and the rows are measured against the same numbers.
  local list_x = 12 + SIDE_W + 6
  local list_w = W - list_x - 12
  local SIZE_R = list_w - 150
  local KIND_X = list_w - 136

  local header = ui.view{ x = list_x, y = TOP, w = list_w, h = gfx.font.h + 4 }

  function header:draw(g)
    g:text(6, 2, "Name", theme.text_dim)
    g:text(SIZE_R - gfx.measure("Size"), 2, "Size", theme.text_dim)
    g:text(KIND_X, 2, "Kind", theme.text_dim)
  end

  local listing = ui.list{ x = list_x, y = TOP + header.h, w = list_w,
                           h = pane_h - header.h, items = {} }

  function listing:draw_item(g, e, x, y, _, on)
    -- White on the accent where a look fills a chosen row with it; a flat
    -- look marks the row with a pale fill and keeps the words' own colours.
    local lit = on and not theme.flat
    local fg  = lit and theme.text_on or theme.text
    local dim = lit and theme.text_on or theme.text_dim
    local kind = (e.kind == "directory") and "folder"
                 or (types.kind_of(e.name, e.attrs) or "file")

    if e.kind ~= "directory" then
      local size = files.size(e.size)

      g:text(SIZE_R - gfx.measure(size), y, size, dim)
      g:text(x, y, fitted(e.name, SIZE_R - gfx.measure(size) - x - 12), fg)
    else
      g:text(x, y, fitted(e.name, SIZE_R - x - 12), fg)
    end

    g:text(KIND_X, y, fitted(kind, list_w - KIND_X - 16), dim)
  end

  -- In folder mode, for whoever drives the window from outside: where it
  -- is, what is selected, and where its button is in the window.
  local function told()
    if mode ~= "folder" or not panel.button_at then return end

    local e = entries[listing.selected]

    print(("panel: %s at %s, %s selected; button at %d,%d"):format(
          spec.title or "Choose a folder", where, e and e.name or "nothing",
          panel.button_at.x, (win.head_h or 0) + panel.button_at.y))
  end

  local function show(path)
    local found, why = files.entries(path)

    if not found then
      status.text = tostring(why)
      return
    end

    local shown = {}

    for _, e in ipairs(placelib.files_only(path, found)) do
      if e.kind == "directory"
         or (mode ~= "folder" and (not spec.filter or spec.filter(e.name))) then
        shown[#shown + 1] = e
      end
    end

    where, entries = path, shown
    trail.text       = path
    tree.selected    = side.chosen(place_by_id, path)
    listing.items    = shown
    listing.selected = 1
    listing.top      = 1
    status.text      = (#shown == 0) and (mode == "folder" and "No folders" or "Empty folder")
                       or ""
    told()
  end

  local function finish(path)
    win:close()

    if spec.on_choose then spec.on_choose(path, as) end
  end

  -- A folder is entered; a file is chosen when opening, and its name offered
  -- when saving - which is the whole difference between the two modes and
  -- the reason they are one function.
  local function act(e)
    if not e then return end

    if e.kind == "directory" and not (mode == "open" and spec.opens_folder
                                      and spec.opens_folder(e.name)) then
      show(files.join(where, e.name))
    elseif mode == "save" then
      name.text = e.name
    else
      finish(files.join(where, e.name))
    end
  end

  listing.on_select = function(_, e)
    if mode == "save" and e and e.kind ~= "directory" then name.text = e.name end
    told()
  end

  -- In folder mode the arrows report where they are, for the button's
  -- sake: `on_select` there only tells, and chooses nothing.
  listing.arrows_choose = mode == "folder"
  listing.on_open  = function(_, e) act(e) end
  trail.on_visit   = function(path) show(path) end
  tree.on_select   = function(_, id)
    local it = place_by_id[id]

    if it and it.path then show(it.path) end
  end

  win:add(trail)
  win:add(tree)
  win:add(header)
  win:add(listing)

  local bx = W - 12 - 96

  if mode == "save" then
    -- The name typed, saved where the list is - by the button, or by
    -- Return in the name.
    local asking

    local function save()
      local chosen = tostring(name.text or ""):match("^%s*(.-)%s*$")

      if chosen == "" then
        status.text = "Type a name"
        return
      end

      if chosen:find("/") then
        status.text = "A name can't contain /"
        return
      end

      local target = files.join(where, chosen)
      local there = fs.getattr(target)

      --
      -- **A name that is already taken asks first** (`docs/texteditor-review.md`
      -- b3), for every application that saves through this window: a
      -- slip of the list - a click on the wrong row puts its name here -
      -- was a file silently written over.
      --
      if type(there) == "table" and there.kind == "directory" then
        status.text = chosen .. " is a folder"
        return
      end

      if there and not asking then
        local SW, SH = 420, 150
        local s = ui.sheet{ title = ("Replace %s?"):format(chosen), w = SW, h = SH }

        s:put(ui.label{ x = 18, y = 50, role = "ui", color = "text_dim",
                        text = "There is already a file with that name. If you" })
        s:put(ui.label{ x = 18, y = 70, role = "ui", color = "text_dim",
                        text = "replace it, you lose what is in it." })

        local function done()
          s:close()
          asking = nil
          win.dirty = true
        end

        local yes = ui.button{ x = SW - 18 - 100, y = SH - 50, w = 100, text = "Replace",
                               go = true, name = "Replace",
                               on_click = function() done() finish(target) end }
        local no = ui.button{ x = yes.x - 10 - 90, y = SH - 50, w = 90, text = "Cancel",
                              name = "Cancel", on_click = done }

        s:put(no)
        s:put(yes)
        asking = s
        win:add(s)
        local top = (win.head_h or 0) + s.panel.y

        print(("panel: replace %s? replace %d,%d cancel %d,%d"):format(chosen,
              s.panel.x + yes.x + yes.w // 2, top + yes.y + yes.h // 2,
              s.panel.x + no.x + no.w // 2, top + no.y + no.h // 2))
        return
      end

      if asking then return end

      finish(target)
    end

    name = ui.field{ x = 12, y = H - FOOT + 10, w = W - 24 - 2 * 104, h = 24,
                     text = spec.name or "Untitled",
                     on_enter = function() save() end }
    win:add(name)

    -- As: the choice under the name, and the name's extension with it.
    if choices then
      local list = {}

      for _, c in ipairs(choices) do list[#list + 1] = { c[1], c[2] } end

      win:add(ui.label{ x = 12, y = H - FOOT + 50, w = 30, h = 24, text = "As" })
      win:add(ui.dropdown{
        x = 44, y = H - FOOT + 44, choices = list, value = as,
        on_change = function(_, value)
          local from, to

          for _, c in ipairs(choices) do
            if c[1] == as then from = c[3] end
            if c[1] == value then to = c[3] end
          end

          as = value

          local typed = tostring(name.text or "")
          local stem = from and typed:match("^(.*)%." .. from:gsub("%W", "%%%0") .. "$")

          if to and stem then name:set_text(stem .. "." .. to) end
          print(("panel: saving as %s"):format(tostring(value)))
        end,
      })
    end

    win:add(ui.button{
      x = bx, y = H - FOOT + 10, w = 96, h = 24, text = "Save",
      on_click = function() save() end,
    })
  elseif mode == "folder" then
    -- The folder selected, or the one shown when there is none in it.
    local chooser = ui.button{
      x = bx, y = H - FOOT + 10, w = 96, h = 24, text = spec.button or "Choose",
      on_click = function()
        local e = entries[listing.selected]

        finish(e and files.join(where, e.name) or where)
      end,
    }

    win:add(chooser)
    panel.button_at = { x = chooser.x + chooser.w // 2, y = chooser.y + chooser.h // 2 }
  else
    -- What opening means here, when the caller says - Preferences' "Use as
    -- wallpaper" - wider than 96 when the words are.
    local said = spec.button or "Open"
    local bw = math.max(96, gfx.measure(said) + 24)

    win:add(ui.button{
      x = bx + 96 - bw, y = H - FOOT + 10, w = bw, h = 24, text = said,
      on_click = function() act(entries[listing.selected]) end,
    })
    panel.button_at = { x = bx + 96 - bw // 2, y = H - FOOT + 22 }
  end

  win:add(ui.button{
    x = bx - 104 - math.max(0, gfx.measure(spec.button or "") + 24 - 96), y = H - FOOT + 10,
    w = 96, h = 24, text = "Cancel",
    on_click = function()
      win:close()

      if spec.on_cancel then spec.on_cancel() end
    end,
  })

  win:add(status)
  show(where)
  win:focus_on(mode == "save" and name or listing)

  return win
end

function panel.save(spec)  return open(spec, "save") end
function panel.open(spec)  return open(spec, "open") end
function panel.folder(spec) return open(spec, "folder") end

return panel
