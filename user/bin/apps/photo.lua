-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies picture files
-- kosmos: icon photo
-- kosmos: name Photo Viewer
-- kosmos: section Media & Graphics
-- kosmos: about Your pictures, one at a time
-- kosmos: opens png jpg jpeg gif webp
-- kosmos: image media optional
-- kosmos: folders Photos, Desktop/Trash, neighbours
-- Photo Viewer: a picture, its folder, and its facts (`docs/photos.md`,
-- the window `docs/photos.html`, agreed by Diego on 6 December 2026).
--
--   photo                          the test pattern
--   photo image00.png              a picture the image carries
--   photo /Home/Photos/harbour.jpg a file, and the folder it is in
--   photo --full PATH              the same, full screen
--   photo --full --play 5 PATH     a slideshow, five seconds a picture
--
-- **Steps V1 to V3** (`photos.md` 6): the window to the HIG, the folder
-- browsed and zoomed (V1), the picture's facts and photographs upright by
-- their EXIF (V2), full screen and the slideshow (V3), and a JPEG or a PNG
-- turned and flipped with nothing lost. **Crop, straighten and Save Copy**
-- (V6, V7) are `cropview.lua`'s and Adjust (V5) `adjustview.lua`'s, both in
-- the media image. Export and Edit in Paint are to come; neither is shown
-- until it works (`hig.md`, principle 5).
--
-- **The thinnest layer** (`CLAUDE.md`, kits supply and applications
-- orchestrate). The folder, the order, the zoom's sums and the facts in
-- words are `photos.lua`, held on the Mac by `tools/test_photos.lua`; the
-- EXIF is `gfx.exif`, the one reader (`exif.c`), through
-- `pictures.facts`; a picture's facts kept on the file for Sort by Date
-- Taken are the Library kit's (`library.photo_facts`); the decode is the
-- Graphics Kit's, in this process, through `ui.picture`, and a JPEG comes
-- out of it upright. What is here is which picture, where, and what a
-- press does. No pixel is computed in Lua.
--
-- **Full screen is another start of this program** (`--full`), as Video's
-- is: the window is the screen, and Escape starts the windowed one again
-- on the picture that was showing.
--
-- **The lines it prints are what the suite waits for** (`run_photos.py`):
-- "photo: showing PATH, W × H" for each picture shown, and "photo: picture
-- at X,Y WxH from SX,SY, N%" for where it landed on the screen and which
-- of its pixels is at that corner.

local ui        = use("/Kosmos/Libraries/ui.lua")
local panel     = use("/Kosmos/Libraries/panel.lua")
local files     = use("/Kosmos/Libraries/files.lua")
local filetypes = use("/Kosmos/Libraries/filetypes.lua")
local photos    = use("/Kosmos/Libraries/photos.lua")
local pictures  = use("/Kosmos/Libraries/pictures.lua")
local library   = use("/Kosmos/Libraries/library.lua")
local wmproto   = use("/Kosmos/Libraries/wmproto.lua")
local clock     = use("/Kosmos/Libraries/clock.lua")
local keys      = use("/Kosmos/Libraries/keys.lua")

-- The kit's palette, the one it changes when the look changes.
local theme = ui.theme
local L = ui.layout

local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

--------------------------------------------------------------------------
-- What was asked for.
--------------------------------------------------------------------------

local full, play_every = false, nil
local markup = false             -- --markup: the sheet opens with the picture
local name = nil

do
  local words = files.words(args)
  local i = 1

  while i <= #words do
    local w = words[i]

    if w == "--full" then
      full, i = true, i + 1
    elseif w == "--markup" then
      markup, i = true, i + 1
    elseif w == "--play" and words[i + 1] then
      play_every = tonumber(words[i + 1])
      full, i = true, i + 2
    else
      name, i = name or w, i + 1
    end
  end
end

name = name or "test-pattern.png"

-- An asset may be named without its extension, as before: `.png`, which
-- almost every one is. A path is never guessed at.
if not name:find("/") and not name:match("%.%a+$") then
  name = name .. ".png"
end

local INTERVALS = { 3, 5, 10 }

if play_every and play_every ~= 3 and play_every ~= 5 and play_every ~= 10 then
  play_every = 5
end

local STRIP_H, THUMB_W, THUMB_H, THUMB_GAP = 84, 88, 60, 6
local PANEL_W = 300

local function base(p) return tostring(p):match("([^/]+)$") or tostring(p) end
local function dir_of(p)
  local d = tostring(p):match("^(.*)/[^/]*$")

  return (d == nil or d == "") and "/" or d
end
local function is_file(p) return tostring(p):find("/", 1, true) ~= nil end

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

local screen_w, screen_h = ui.screen()

local W, H

if full then
  W, H = gfx.screen():size()             -- a full screen is not scaled
else
  W = math.max(560, math.min(1180, screen_w - 80))
  H = math.max(420, math.min(740, screen_h - 120))
end

-- "Photo" as before: the Deskbar shows it, and the dock's suite looks for
-- "wm: window Photo at".
local win, err = ui.window{
  title = "Photo", w = W, h = H, x = 110, y = 70,
  drops = not full or nil,
  header = (not full) or nil,
  fullscreen = full or nil,
}

if not win then
  print("photo: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- The state.
--------------------------------------------------------------------------

local folder = nil            -- photos.folder, when what is shown is a file
local current = name          -- what is shown: a path, or an asset's name
local iw, ih = 0, 0           -- its size, upright
local strip_on = not full
local info_on = false
local facts, facts_of = nil, nil

-- Full screen's: the slideshow, the bar, the cross-fade.
local playing = play_every ~= nil
local every = play_every or 5
local shown_at = sys.ticks()
local bar_until = 0
local fade_from, fade_began = nil, 0
local FADE = HZ * 2 // 5      -- 400 ms

local trashed = nil           -- { from, to, until_ } while the banner offers Put Back

local retime = function() end -- the clock's pace, set once the clock is made

--------------------------------------------------------------------------
-- The pieces, laid out by `place` below.
--------------------------------------------------------------------------

local view = ui.view{ x = 0, y = full and 0 or L.head, w = W, h = H }
view.focusable = true

local strip = ui.view{ x = 0, y = H - STRIP_H, w = W, h = STRIP_H, hidden = not strip_on }
local facts_panel = ui.view{ x = W - PANEL_W, y = L.head, w = PANEL_W, h = H, hidden = true }
local banner = ui.view{ x = 0, y = 0, w = 340, h = 64, hidden = true }
local maps_button = ui.button{ text = "Show in Maps", icon = "pin", hidden = true }
local put_back = ui.button{ text = "Put Back" }

facts_panel:add(maps_button)
banner:add(put_back)

local function view_box()
  return view.w, view.h
end

-- The picture being edited, or nil, and whether it is being saved:
-- `change` is what was done (`photoedit.lua`), `part` the tool on the window
-- (`cropview.lua` or `adjustview.lua`) and `tool` its name.
local edit, saving = nil, false

local function place()
  if full then
    view.x, view.y, view.w, view.h = 0, 0, W, H
    return
  end

  view.hidden = edit ~= nil

  if edit then
    strip.hidden, facts_panel.hidden = true, true
    edit.part:place(0, L.head, W, H - L.head)
    return
  end

  local bottom = strip_on and STRIP_H or 0
  local right = info_on and PANEL_W or 0

  view.x, view.y = 0, L.head
  view.w, view.h = W - right, H - L.head - bottom

  strip.x, strip.y, strip.w, strip.h = 0, H - STRIP_H, W, STRIP_H
  strip.hidden = not strip_on

  facts_panel.x, facts_panel.y = W - PANEL_W, L.head
  facts_panel.w, facts_panel.h = PANEL_W, H - L.head - bottom
  facts_panel.hidden = not info_on

  banner.x, banner.y = view.w - banner.w - 18, L.head + 18
  put_back.x, put_back.y = banner.w - put_back.w - 14, (banner.h - put_back.h) // 2
end

--------------------------------------------------------------------------
-- The zoom (`roadmap.md`, *Photo Viewer zooms*, agreed 7 October).
--------------------------------------------------------------------------

local z = use("/Kosmos/Libraries/picturezoom.lua").new(view_box)

-- The zoom of what is shown: Adjust has its own, and Crop none.
local function zoom_now()
  if edit then return edit.part and edit.part.z end
  return z
end

local function to_fit() if zoom_now() then zoom_now():to_fit() end end

-- To `to`, about the view's point (px, py), or its middle.
local function zoom_to(to, px, py)
  local now = zoom_now()

  if not now then return end

  now:to(to, px, py)
  print(("photo: zoom %d%%"):format(now:percent()))
end

local function zoom_by(way, px, py)
  if zoom_now() then zoom_to(photos.zoom_step(zoom_now().scale, way), px, py) end
end

--------------------------------------------------------------------------
-- The header.
--------------------------------------------------------------------------

local header = nil
local back = ui.iconbutton{ icon = "back", name = "previous" }
local forward = ui.iconbutton{ icon = "forward", name = "next" }
local zoom_tool = ui.iconbutton{ icon = "zoom", name = "zoom" }
local info_tool = ui.iconbutton{ icon = "info", name = "info" }
local full_tool = ui.iconbutton{ icon = "fullscreen", name = "full screen" }
local mark_tool = ui.iconbutton{ icon = "markpen", name = "Mark Up" }
local turn_tool = ui.iconbutton{ icon = "rotateleft", name = "Rotate Left" }
local crop_tool = ui.iconbutton{ icon = "crop", name = "Crop" }
local adjust_tool = ui.iconbutton{ icon = "adjust", name = "Adjust" }
local undo_tool = ui.iconbutton{ icon = "undo", name = "Undo", hidden = true }
local redo_tool = ui.iconbutton{ icon = "redo", name = "Redo", hidden = true }
local copy_tool = ui.button{ text = "Save Copy", icon = "savecopy", go = true, hidden = true }
local save_tool = ui.button{ text = "Save", icon = "save", go = true, hidden = true }

local function count() return folder and folder:count() or 1 end
local function where() return folder and folder:where() or "" end

local function describe()
  if iw > 0 then return ("%d × %d"):format(iw, ih) end
  if folder and folder:count() == 0 then return "No pictures here" end
  return is_file(current) and "Can't open this picture" or "Picture not found"
end

local function say_sub()
  if not header then return end

  local parts = {}

  if folder and folder:count() > 1 then parts[#parts + 1] = where() end

  parts[#parts + 1] = describe()

  if iw > 0 and not z.fit then parts[#parts + 1] = z:percent() .. "%" end

  if edit then
    local change = edit.change
    local cut, n = change.frame:cut(), #change.undos

    parts = { "Editing", edit.tool == "crop" and ("%d × %d"):format(cut.w, cut.h)
                         or n == 1 and "1 change" or n .. " changes" }
    if zoom_now() and not zoom_now().fit then parts[#parts + 1] = zoom_now():percent() .. "%" end
    if saving then parts = { "Saving\u{2026}" } end
    undo_tool.disabled = saving or n == 0
    redo_tool.disabled = saving or #change.redos == 0
    copy_tool.disabled = saving or not change:changed()
    save_tool.disabled = copy_tool.disabled
  end

  header.sub = table.concat(parts, " · ")
  header.title = base(current)

  for _, t in ipairs{ mark_tool, info_tool, full_tool } do t.hidden = edit ~= nil end
  zoom_tool.hidden = zoom_now() == nil
  for _, t in ipairs{ undo_tool, redo_tool } do t.hidden = edit == nil end
  copy_tool.hidden = edit == nil or edit.copy ~= nil
  save_tool.hidden = edit == nil or edit.copy == nil

  back.disabled = edit ~= nil or not (folder and folder.index > 1)
  forward.disabled = edit ~= nil or not (folder and folder.index < folder:count())
  turn_tool.disabled = saving or not edit and not (is_file(current) and iw > 0
                                                   and (pictures.can_turn(current) or pictures.can_crop(current)))

  for tool, t in pairs{ crop = crop_tool, adjust = adjust_tool } do
    t.hidden = not pictures.can_crop(current)
    t.disabled = saving or not is_file(current) or iw == 0
    t.ground = edit and edit.tool == tool and theme.line_soft or nil
  end

  info_tool.ground = info_on and theme.line_soft or nil
end

--------------------------------------------------------------------------
-- Showing a picture.
--------------------------------------------------------------------------

-- Its size: a file decoded here, in this process; an asset asked of the
-- window manager, as `ui.image` asked - which the screenshot suite waits on
-- ("wm: decoded test-screen.jpg") for the compositor's budget.
local function size_of(p)
  if is_file(p) then
    local s = ui.picture(p)

    if s then return s:size() end

    return 0, 0
  end

  local s = ui.picture(p)

  if s then
    pcall(fs.send, "/Running/wm", { type = "image_size", asset = p })
    return s:size()
  end

  local got = fs.send("/Running/wm", { type = "image_size", asset = p })

  return got and got.w or 0, got and got.h or 0
end

local function read_facts()
  if not info_on or not is_file(current) or iw == 0 then return end
  if facts_of == current then return end

  local got, why = pictures.facts(current)

  facts, facts_of = got or {}, current

  if not got then print(("photo: no facts for %s: %s"):format(current, tostring(why))) end

  local f = facts

  if f.lat and f.lon then
    print(("photo: facts %s, place %.5f,%.5f"):format(base(current), f.lat, f.lon))
  else
    print(("photo: facts %s, %s"):format(base(current),
          f.orientation and ("orientation " .. f.orientation) or "no EXIF"))
  end
end

-- The neighbours, decoded on a pass of their own, so Right shows the next
-- picture in the frame after the key (`photos.md` 4, *Opening*).
local function ahead()
  if not folder then return end

  local after, before = folder:neighbours()

  for _, e in ipairs({ after or false, before or false }) do
    if e then win:soon(function() ui.picture(e.path) end) end
  end
end

local want_thumbs                         -- the filmstrip's, below

-- What "photo: picture at" last said, so a picture that has not moved is
-- not said again on every frame. Forgotten when another picture is shown:
-- two pictures of one size land in the same place, and the second has to
-- say so too (run_photos.py waits for it).
local said_at = nil

local function show(p, how)
  local was = current

  current = p
  iw, ih = size_of(p)
  z.iw, z.ih = iw, ih

  if full and how == "fade" and was ~= p and iw > 0 then
    fade_from, fade_began = was, sys.ticks()
  else
    fade_from = nil
  end

  to_fit()
  shown_at = sys.ticks()
  said_at = nil

  print(("photo: showing %s, %s"):format(p, describe()))

  win:retitle("Photo - " .. base(p))
  say_sub()
  read_facts()
  ahead()
  if want_thumbs then want_thumbs() end
  retime()
  win.dirty = true
end

local function show_current(how)
  local e = folder and folder:current()

  if e then show(e.path, how) end
end

local function step(by, round)
  if not folder then return false end

  local moved

  if round then moved = folder:step_round(by) else moved = folder:step(by) end

  if moved then show_current(full and "fade" or nil) end

  return moved
end

local function first_or_last(last)
  if folder and folder:go(last and folder:count() or 1) then show_current() end
end

--
-- **A file opens its folder.** The pictures in it by name, the one asked
-- for current; what is not a picture is left out (`photos.folder`).
--
local function open_folder(p)
  if not is_file(p) then
    folder = nil
    return
  end

  local dir = dir_of(p)

  folder = photos.folder(dir, files.entries(dir) or {}, base(p))

  if folder:count() == 0 or not folder:current() or folder:current().path ~= p then
    -- Not a name the folder lists - a picture with a kind it does not
    -- know, say - shown alone.
    folder = nil
  end

  if folder then
    print(("photo: folder %s, %d pictures, %s"):format(dir, folder:count(), folder:where()))

    if not full then
      win:watch_folder(dir, function()
        folder:refresh(files.entries(dir) or {})
        print(("photo: folder changed, %d pictures, %s"):format(folder:count(), folder:where()))

        local e = folder:current()

        -- An edit stays on its picture whatever happens in the folder.
        if e and e.path ~= current and not edit then show(e.path) else say_sub() end
        if want_thumbs then want_thumbs(true) end
        win.dirty = true
      end)
    end
  end
end

local function open_path(p)
  open_folder(p)
  show(p)
end

--------------------------------------------------------------------------
-- The picture.
--------------------------------------------------------------------------

function view:draw(g)
  g:fill(0, 0, self.w, self.h, full and 0xff000000 or theme.console)

  if iw == 0 then
    local words = describe()
    local role = ui.type("small")

    g:text((self.w - gfx.measure(words, role)) // 2, self.h // 2 - 10, words,
           theme.console_text or theme.text_dim, nil, role)
    return
  end

  local fading = fade_from and (sys.ticks() - fade_began) < FADE

  if fading then
    -- The one before, going, and this one over it, coming: the cross-fade.
    local k = (sys.ticks() - fade_began) * 255 // FADE
    local s = ui.picture(fade_from)

    if s then
      local pw, ph = s:size()

      z:draw(g, fade_from, 255 - k, { iw = pw, ih = ph, cx = pw / 2, cy = ph / 2,
                                      scale = photos.fit_scale(pw, ph, self.w, self.h) })
    end

    z:draw(g, current, math.max(1, k))
    return
  end

  fade_from = nil

  local v = z:draw(g, current)

  if v then
    local x, y = (win.origin_x or 0) + self.x + v.dx, (win.origin_y or 0) + self.y + v.dy
    local said = ("%d,%d %dx%d from %d,%d, %d%%"):format(x, y, v.dw, v.dh, v.sx, v.sy,
                                                         z:percent())

    if said ~= said_at then
      said_at = said
      print("photo: picture at " .. said)
    end
  end
end

--
-- A press: the start of a drag when the picture is larger than the view,
-- and a second press soon after toggles Fit and 100% about the pointer.
--
local pressed_at = 0

local bar_up                              -- full screen's, below

function view:mouse(action, x, y)
  if full then bar_up() end

  if action == "press" then
    local now = sys.ticks()

    if now - pressed_at <= ui.double_click_ticks() and iw > 0 then
      pressed_at = 0

      if z.fit then zoom_to(1, x, y) else to_fit() end

      say_sub()
      return true
    end

    pressed_at = now
    z:press(x, y)
  elseif action == "move" then
    z:drag(x, y)
  elseif action == "release" then
    z:release()
  end

  return true
end

--
-- **The wheel**: with Control, the zoom about the point under the pointer;
-- without, the picture moved when it is larger than the view, and the
-- folder stepped when it is not (`photos.md` 2, items 2 and 4).
--
function view:wheel(n, x, y, mods)
  if iw == 0 or n == 0 then return true end

  if (mods or 0) & keys.CTRL ~= 0 then
    zoom_by(n > 0 and 1 or -1, x, y)
    say_sub()
  elseif z:pannable() then
    z:pan(0, n * 3 * 16)
  else
    step(n > 0 and -1 or 1)
  end

  return true
end

--------------------------------------------------------------------------
-- The filmstrip: the folder along the bottom, by `thumb:` names, each made
-- on a pass of its own and kept by the kit (the last 64).
--------------------------------------------------------------------------

local made, making = {}, false

local function thumb_name(e) return ("thumb:%dx%d:%s"):format(THUMB_W, THUMB_H, e.path) end

-- The folder's indices the strip has room for, the current one in the middle.
local function strip_range()
  if not folder or folder:count() == 0 then return 1, 0 end

  local room = math.max(1, (strip.w - 24 + THUMB_GAP) // (THUMB_W + THUMB_GAP))
  local n = folder:count()
  local first = math.max(1, folder.index - room // 2)
  local last = math.min(n, first + room - 1)

  first = math.max(1, last - room + 1)
  return first, last
end

-- With `again`, a picture that could not be read is tried once more: it may
-- have been read while it was being written.
function want_thumbs(again)
  if again then
    for key, ok in pairs(made) do
      if not ok then
        ui.forget_picture(key:match("^thumb:%d+x%d+:(.+)$"))
        made[key] = nil
      end
    end
  end

  if making or not strip_on or not folder then return end

  local first, last = strip_range()

  for i = first, last do
    local e = folder.list[i]
    local key = e and thumb_name(e)

    if key and made[key] == nil then
      making = true

      win:soon(function()
        made[key] = ui.picture(key) ~= nil
        making = false
        win.dirty = true
        want_thumbs()
      end)

      return
    end
  end
end

local function strip_left(first, last)
  local n = last - first + 1
  local width = n * THUMB_W + (n - 1) * THUMB_GAP

  return (strip.w - width) // 2
end

function strip:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, self.w, 1, theme.line_soft)

  if not folder then return end

  local first, last = strip_range()
  local x = strip_left(first, last)
  local y = (self.h - THUMB_H) // 2

  for i = first, last do
    local e = folder.list[i]
    local key = thumb_name(e)
    local here = i == folder.index

    if here then
      g:frame_round(x - 3, y - 3, THUMB_W + 6, THUMB_H + 6, theme.accent, theme.radius.control)
      g:frame_round(x - 2, y - 2, THUMB_W + 4, THUMB_H + 4, theme.accent, theme.radius.control - 1)
    end

    if made[key] then
      g.ops[#g.ops + 1] = {
        op = "image", asset = key, sx = 0, sy = 0, w = THUMB_W, h = THUMB_H,
        x = g.ox + x, y = g.oy + y,
        alpha = (not here) or nil, fade = (not here) and 184 or nil,
      }
    else
      g:fill_round(x, y, THUMB_W, THUMB_H, theme.raised, 5)
    end

    x = x + THUMB_W + THUMB_GAP
  end
end

function strip:mouse(action, x, y)
  if action ~= "press" or not folder then return true end

  local first, last = strip_range()
  local left = strip_left(first, last)
  local i = first + (x - left) // (THUMB_W + THUMB_GAP)
  local within = (x - left) % (THUMB_W + THUMB_GAP) < THUMB_W

  if within and i >= first and i <= last and folder:go(i) then show_current() end

  return true
end

function strip:wheel(n)
  if n ~= 0 then step(n > 0 and -1 or 1) end
  return true
end

--------------------------------------------------------------------------
-- Info: the picture's facts in cards (`hig.md` 7, `docs/photos.html` 5).
--------------------------------------------------------------------------

local panel_top = 0

local function file_facts()
  local attrs = fs.getattr(current) or {}
  local modified = nil

  if tonumber(attrs.modified) then
    local now = (fs.read("/Devices/clock") or {}).epoch

    if now then modified = clock.relative(attrs.modified, now) end
  end

  return {
    kind = filetypes.describe(current, attrs),
    size = attrs.size and files.size(attrs.size) or nil,
    w = iw, h = ih, folder = dir_of(current), modified = modified,
  }
end

function facts_panel:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, 1, self.h, theme.line_soft)

  maps_button.hidden = true

  if not is_file(current) or iw == 0 then return end

  local small, caption, head = ui.type("small"), ui.type("caption"), "heading"
  local row_h = gfx.height(small) + 14
  local x0, cw = 16, self.w - 32
  local y = 14 - panel_top

  for _, card in ipairs(photos.cards(facts or {}, file_facts())) do
    g:text(x0 + 2, y, card.heading, theme.text, nil, head)
    y = y + gfx.height(head) + 8

    local rows = #card.rows
    local h = 8 + rows * row_h + (card.exposure and (gfx.height(head) + gfx.height(caption) + 18) or 0)
              + (card.place and (maps_button.h + 10) or 0)

    g:fill_round(x0, y, cw, h, theme.raised, theme.radius.card)

    local ry = y + 4

    for k, r in ipairs(card.rows) do
      g:text(x0 + 12, ry + 7, r[1], theme.text_dim, nil, small)
      g:text(x0 + 12 + 88, ry + 7, ui.fitted(r[2], cw - 24 - 88, small), theme.text, nil, small)

      if k < rows or card.exposure then
        g:fill(x0 + 12, ry + row_h - 1, cw - 24, 1, theme.line_soft)
      end

      ry = ry + row_h
    end

    if card.exposure then
      local cell = (cw - 24) // 4

      for k, e in ipairs(card.exposure) do
        local cx_ = x0 + 12 + (k - 1) * cell + cell // 2

        g:text(cx_ - gfx.measure(e[1], head) // 2, ry + 10, e[1], theme.text, nil, head)
        g:text(cx_ - gfx.measure(e[2], caption) // 2, ry + 12 + gfx.height(head), e[2],
               theme.text_dim, nil, caption)
      end

      ry = ry + gfx.height(head) + gfx.height(caption) + 18
    end

    if card.place then
      maps_button.hidden = false
      maps_button.fixed_width = true
      maps_button.x, maps_button.y = x0 + 12, ry + 2
      maps_button.w = cw - 24
      maps_button.place = card.place
    end

    y = y + h + 12
  end

  self.content_h = y + panel_top
end

function facts_panel:wheel(n)
  local most = math.max(0, (self.content_h or 0) - self.h)

  panel_top = math.max(0, math.min(most, panel_top - n * 3 * 16))
  return true
end

maps_button.on_click = function(self)
  local p = self.place

  if not p then return end

  local at = ("%.6f,%.6f"):format(p[1], p[2])
  local r = fs.send("/Running/wm", { type = "launch", program = "maps",
                                     args = "--at " .. at, wait = false })

  print(("photo: show in maps %s: %s"):format(at, tostring(r and r.ok)))
end

local function toggle_info()
  info_on = not info_on
  panel_top = 0
  place()

  z:settle()

  read_facts()
  say_sub()
  print("photo: info " .. (info_on and "shown" or "hidden"))
end

local function toggle_strip()
  strip_on = not strip_on
  place()

  z:settle()

  want_thumbs()
  print("photo: filmstrip " .. (strip_on and "shown" or "hidden"))
end

--------------------------------------------------------------------------
-- Doing things with it.
--------------------------------------------------------------------------

local function launch(program, a)
  return fs.send("/Running/wm", { type = "launch", program = program, args = a, wait = false })
end

local function notice(text)
  if win.notice then win:notice(text) end
  print("photo: " .. text)
end

--
-- **Move to Trash, at once, with Put Back** (decision 10). The banner is
-- this window's, over the picture's top right corner as the drawing has
-- it: the system's banners (`notify.lua`) carry no action to press.
--
local BANNER_FOR = 8 * HZ

-- How many turns of each PNG are still being written, by its path.
local turning = {}

local function to_trash()
  if not is_file(current) or not fs.getattr(current) then return end

  -- The turned picture would be written back after the file had gone.
  if turning[current] then
    notice("Still turning this picture")
    return
  end

  if not panel.change(current) then return end

  local from = current
  local to, why = files.to_trash(from)

  if not to then
    notice("Couldn't move " .. base(from) .. " to the Trash: " .. tostring(why))
    return
  end

  print(("photo: moved %s to the Trash as %s"):format(from, to))
  trashed = { from = from, to = to, until_ = sys.ticks() + BANNER_FOR }
  banner.hidden = false
  retime()

  local nxt = folder and folder:removed()

  if nxt then
    show(nxt.path)
  else
    current, iw, ih = from, 0, 0
    say_sub()
  end

  want_thumbs()
end

put_back.on_click = function()
  local t = trashed

  if not t then return end

  local ok, why = files.move(t.to, t.from)

  trashed, banner.hidden = nil, true

  if not ok then
    notice("Couldn't put back " .. base(t.from) .. ": " .. tostring(why))
    return
  end

  print(("photo: put back %s"):format(t.from))
  open_path(t.from)
end

function banner:draw(g)
  g:fill_round(0, 0, self.w, self.h, theme.overlay or theme.window, theme.radius.card)
  g:fill_round(12, (self.h - 40) // 2, 40, 40, theme.raised, theme.radius.control)
  g:line_icon(12 + 10, (self.h - 40) // 2 + 10, "trash", theme.text_dim, 19)

  local text = theme.overlay_text or theme.text
  local room = put_back.x - 64 - 8

  g:text(64, 13, "Moved to the Trash", text, nil, "label")
  g:text(64, 15 + gfx.height("label"), ui.fitted(trashed and base(trashed.from) or "", room,
         ui.type("small")), theme.text_dim, nil, ui.type("small"))
end

local function set_wallpaper()
  if not is_file(current) then
    notice("Only a file can be the wallpaper")
    return
  end

  local ok, why = fs.send("/Running/wm", { type = "wallpaper", path = current })

  notice(ok and "Wallpaper set" or ("Couldn't set the wallpaper: " .. tostring(why)))
end

-- Copy: the picture at full size as a picture, and the file as a file.
win.pastes = ""

function win:on_edit(kind)
  if kind ~= "copy" or iw == 0 then return false end

  local s = ui.picture(current)

  if not s then return false end

  local got, why = wmproto.copy_kinds{ picture = s, files = is_file(current) and { current } or nil }

  print(("photo: copied %s, %s"):format(base(current), got and "done" or tostring(why)))
  return got ~= nil
end

function win:edit_can(kind) return kind == "copy" and iw > 0 end

local function open_one()
  local chooser = panel.open{
    start = is_file(current) and dir_of(current) or "/Home",
    title = "Open",
    endings = photos.endings(),
    on_choose = function(chosen) open_path(chosen) end,
  }

  if chooser then chooser:run() end
end

local function open_with_items()
  local ext = tostring(current):lower():match("%.(%w+)$")
  local out = {}

  for i, program in ipairs(filetypes.openers(ext)) do
    if program ~= "photo" then
      out[#out + 1] = { text = filetypes.app_name(program), hint = (i == 1) and "default" or nil,
                        on_choose = function()
                          launch(program, files.quote(current))
                          print(("photo: opened %s with %s"):format(current, program))
                        end }
    end
  end

  return out
end

--
-- **Sort By** (decision 9): by name, or by the date each was taken - from
-- the facts kept on the files, read once by `pictures.facts` where they
-- are not.
--
local function sort_by(order)
  if not folder then return end

  if order == "taken" then
    folder:sort("taken", function(e)
      return (library.photo_facts(e.path, e.attrs, pictures.facts) or {}).taken
    end)
  else
    folder:sort("name")
  end

  print(("photo: sorted by %s, %s"):format(order, folder:where()))
  say_sub()
  want_thumbs()
end

--------------------------------------------------------------------------
-- Full screen and the slideshow.
--------------------------------------------------------------------------

-- Starting again, full screen or windowed, on what is showing.
local function again(how)
  local a = how .. files.quote(current)
  local r, why = launch("photo", a)

  if r and r.ok then
    win:close()
    return
  end

  notice("Couldn't start again: " .. tostring(r and r.error or why))
end

local function go_full(play)
  again(play and ("--full --play " .. every .. " ") or "--full ")
end

local fsbar = ui.view{ w = 10, h = 46, hidden = true }
local fs_prev = ui.iconbutton{ icon = "back", name = "previous", w = 34, h = 34, glyph = 19 }
local fs_play = ui.iconbutton{ icon = playing and "pause" or "play", name = "play", w = 34, h = 34, glyph = 19 }
local fs_next = ui.iconbutton{ icon = "forward", name = "next", w = 34, h = 34, glyph = 19 }
local fs_every = ui.button{ text = ("Every %d seconds"):format(every), chevron = true }
local fs_exit = ui.iconbutton{ icon = "exitfull", name = "leave full screen", w = 34, h = 34, glyph = 19 }

local function interval_words() return ("Every %d seconds"):format(every) end

local function set_playing(on)
  playing = on
  shown_at = sys.ticks()
  fs_play.icon = playing and "pause" or "play"
  print("photo: slideshow " .. (playing and "playing" or "paused"))
  retime()
end

local function lay_bar()
  local ink = theme.overlay_text or theme.text

  for _, b in ipairs({ fs_prev, fs_play, fs_next, fs_exit }) do b.ink = ink end

  fs_every.text = interval_words()
  fs_every:fit()

  local count_w = gfx.measure(("%d of %d"):format(count(), count())) + 16
  local x = 10

  fs_prev.x, fs_play.x, fs_next.x = x, x + 40, x + 80
  x = x + 120
  fsbar.count_x = x
  x = x + count_w
  fs_every.x = x
  x = x + fs_every.w + 12
  fsbar.gap_x = x - 6
  fs_exit.x = x
  fsbar.w = x + 34 + 10

  for _, b in ipairs({ fs_prev, fs_play, fs_next, fs_exit }) do b.y = 6 end

  fs_every.y = (fsbar.h - fs_every.h) // 2
  fsbar.x, fsbar.y = (W - fsbar.w) // 2, H - fsbar.h - 22
end

function fsbar:draw(g)
  g:fill_round(0, 0, self.w, self.h, theme.overlay or theme.window, theme.radius.card)
  g:text(self.count_x + 8, (self.h - gfx.height()) // 2,
         where() ~= "" and where() or "1 of 1", theme.text_dim)
  g:fill(self.gap_x, 13, 1, 20, theme.line_soft)
end

for _, b in ipairs({ fs_prev, fs_play, fs_next, fs_every, fs_exit }) do fsbar:add(b) end

fs_prev.on_click = function() step(-1, true); shown_at = sys.ticks() end
fs_next.on_click = function() step(1, true); shown_at = sys.ticks() end
fs_play.on_click = function() set_playing(not playing) end
fs_exit.on_click = function() again("") end

fs_every.on_click = function(self)
  local items = {}

  for _, s in ipairs(INTERVALS) do
    items[#items + 1] = { text = ("Every %d seconds"):format(s), mark = s == every,
                          on_choose = function()
                            every = s
                            lay_bar()
                            print(("photo: slideshow every %d seconds"):format(s))
                          end }
  end

  win:open_app_menu(self, items)
end

--------------------------------------------------------------------------
-- The clock: the banner's time, the bar's, the slideshow's, the fade's.
-- Fast only while something moves; otherwise it asks for no passes.
--------------------------------------------------------------------------

local ticker = ui.view{ w = 0, h = 0 }

--
-- **As long as until the next thing changes**: every pass the clock
-- brings is a whole window painted, a full-screen photograph stretched
-- again, so it comes when the banner goes, the bar goes, or the next
-- slide is due - and thirty times a second only through a cross-fade.
--
local function rate()
  if fade_from then return HZ // 30 end

  local now, soonest = sys.ticks(), HZ * 3600

  if trashed then soonest = math.min(soonest, trashed.until_ - now) end
  if full and bar_until > 0 then soonest = math.min(soonest, bar_until - now) end
  if full and playing then soonest = math.min(soonest, shown_at + every * HZ - now) end

  return math.max(HZ // 30, soonest)
end

retime = function() win.tick_every = rate() end

function ticker:tick()
  local now = sys.ticks()

  if trashed and now > trashed.until_ then
    trashed, banner.hidden = nil, true
  end

  if full then
    if bar_until > 0 and now > bar_until then
      bar_until = 0
      fsbar.hidden = true
      print("photo: bar hidden")
    end

    if playing and not fade_from and now - shown_at >= every * HZ then
      step(1, true)
    end
  end

  retime()
end

-- The bar up for two more seconds; true when it was not up, and so the
-- window has something new to draw.
function bar_up()
  if not full then return false end

  local was = fsbar.hidden

  if was then
    fsbar.hidden = false
    lay_bar()
    print("photo: bar shown")
  end

  bar_until = sys.ticks() + 2 * HZ
  retime()
  return was
end

if full then
  -- A move that brings the bar paints; one while it is up only keeps it.
  win.on_hover = function() return bar_up() end

  wmproto.track(win.handle, true)
end

--------------------------------------------------------------------------
-- The three dots (`docs/photos.html` 2): tiles for what is used most,
-- then Picture, File and View. Crop and Adjust, and
-- Save Copy, Export, Revert and Edit in Paint, come with the steps that
-- make them work (`photos.md` V5 to V8). Copy is the kit's, in its Edit
-- group, as every window's is (`docs/clipboard.md` C2).
--------------------------------------------------------------------------

--
-- **Mark Up** (`docs/screenshot.md` S6): Box, Arrow, Pen and Hide on
-- `annotate.lua`, written over the file on Done. PNG files only, since
-- Done writes a PNG.
--
local marking = nil

local function markable()
  return is_file(current) and iw > 0 and current:lower():match("%.png$") ~= nil
end

local function mark_up()
  if marking or not markable() then return end

  local path = current
  local picture = pictures.from(path)

  if not picture then
    print("photo: could not read " .. path)
    return
  end

  local function close_mark()
    marking:close()
    marking = nil
    picture:free()
    win:focus_on(view)
    win.dirty = true
  end

  marking = use("/Kosmos/Libraries/annotate.lua").sheet{
    win = win, picture = picture, say = print,
    on_done = function(marked, n)
      local ok, why = fs.write(path, gfx.encode_png(marked))
      local mw, mh = marked:size()

      marked:free()
      close_mark()

      if ok then
        ui.forget_picture(path)
        print(("photo: marked up %s, %d marks, %dx%d"):format(path, n, mw, mh))
        show(path)
      else
        print("photo: couldn't write the marked picture: " .. tostring(why))
      end
    end,
    on_cancel = function()
      print("photo: mark up cancelled")
      close_mark()
    end }

  win:add(marking)
  print("photo: marking up " .. path)
end

--
-- **Turned and flipped** (`docs/photos.md`, decision 3): written to the file
-- at once with no quality lost. A JPEG changes by a few bytes, in the window;
-- a PNG is written again by the window's worker, since a large one takes
-- seconds.
--
local TURN_PNG = [[
local a = ...
local ok, why = use("/Kosmos/Libraries/pictures.lua").turn(a.path, a.to)
if ok and a.recipe then use("/Kosmos/Libraries/photosave.lua").turned(a.path, a.recipe, a.how) end
return ok, why
]]

-- The pixels from which a PNG's turn is long enough to be said.
local SLOW_TURN = 4000000

local TURNS = {
  { how = "left", text = "Rotate Left", line = "rotateleft", hint = "Ctrl [" },
  { how = "right", text = "Rotate Right", line = "rotateright", hint = "Ctrl ]" },
  { how = "across", text = "Flip Horizontal", line = "fliph" },
  { how = "over", text = "Flip Vertical", line = "flipv" },
}

local start_edit                 -- below

-- A picture that cannot be turned where it is, without loss, is turned as an
-- edit, and Save Copy keeps it.
local function turnable()
  return is_file(current) and iw > 0 and (pictures.can_turn(current) or pictures.can_crop(current))
end

local function turn(how)
  if not edit and turnable() and not pictures.can_turn(current) then start_edit("crop") end

  if edit then
    if not saving then edit.change:turn(how) end
    return
  end

  if marking or not turnable() or not panel.change(current) then return end

  local path = current
  local recipe = photos.recipe(fs.getattr(path))
  local was, no = pictures.facts(path)
  local to = was and photos.turned(was.orientation, how)

  local function turned(ok, why)
    if turning[path] then turning[path] = turning[path] > 1 and turning[path] - 1 or nil end

    if not ok then
      print(("photo: could not turn %s: %s"):format(path, tostring(why)))
      notice("Couldn't turn this picture: " .. tostring(why))
      return
    end

    ui.forget_picture(path)
    print(("photo: turned %s %s, orientation %d"):format(path, how, to))

    if current == path then
      facts_of = nil
      show(path)
    end
  end

  if not to then
    turned(nil, no)
  elseif path:lower():match("%.png$") then
    turning[path] = (turning[path] or 0) + 1
    if iw * ih >= SLOW_TURN then notice("Turning the picture…") end
    win:ask(TURN_PNG, { path = path, to = to, recipe = recipe, how = how }, turned, "turn")
  else
    local ok, why = pictures.turn(path, to)

    if ok and recipe then use("/Kosmos/Libraries/photosave.lua").turned(path, recipe, how) end
    turned(ok, why)
  end
end

--
-- **Crop and Adjust** (`docs/photos.md` V5 to V7): the window is theirs
-- until the edit is saved or left, and one edit goes from one to the other.
-- An edited copy opens as its original with what was done to it. The worker
-- writes every file (`photosave.lua`).
--
local SAVE_COPY = [[ return use("/Kosmos/Libraries/photosave.lua").copy(...) ]]
local EXPORT = [[ return use("/Kosmos/Libraries/photosave.lua").export(...) ]]
local REPLACE = [[ return use("/Kosmos/Libraries/photosave.lua").replace(...) ]]

local asking = nil               -- the sheet that asks before changes are lost

local function editable()
  return not full and is_file(current) and iw > 0 and pictures.can_crop(current)
end

-- The original of the edited copy at `path` and its recipe, or nil: a
-- picture that is no copy, or - and why - one whose original has gone or
-- was changed.
local function edited_from(path)
  local recipe = photos.recipe(fs.getattr(path))

  if not recipe then return nil end

  local original = recipe.original:find("/", 1, true) and recipe.original
                   or files.join(dir_of(path), recipe.original)

  panel.again(original)

  local now = fs.getattr(original)

  if not now then return nil, "The original isn't there. This edits the copy." end

  if now.size ~= recipe.was.bytes
     or ((pictures.facts(original) or {}).orientation or 1) ~= recipe.was.orientation then
    return nil, "The original has changed. This edits the copy."
  end

  return original, recipe
end

local TOOLS = { crop = "/Kosmos/Libraries/cropview.lua", adjust = "/Kosmos/Libraries/adjustview.lua" }

-- The edit goes on with `tool`.
local function use_tool(tool)
  if edit.part then edit.part:close() end

  edit.tool = tool
  edit.change:seal()
  edit.part = use(TOOLS[tool]).new{ win = win, edit = edit.change, on_zoom = function() say_sub() end,
                                    picture = function() return ui.picture(edit.from) end }
  win:add(edit.part.view)
  win:add(edit.part.panel)
  place()
  say_sub()
  win:focus_on(edit.part.view)
  win.dirty = true
end

start_edit = function(tool)
  if edit or marking or turning[current] or not editable() then return end

  local original, recipe = edited_from(current)
  local from = original or current
  local was = original and recipe.was or { w = iw, h = ih }

  if not ui.picture(from) then
    notice("Couldn't read " .. base(from))
    return
  end

  edit = { from = from, copy = original and current,
           orientation = original and was.orientation or (pictures.facts(from) or {}).orientation }
  edit.change = use("/Kosmos/Libraries/photoedit.lua").new{
    w = was.w, h = was.h, frame = original and recipe.frame,
    recipe = original and use("/Kosmos/Libraries/develop.lua").read(recipe.look),
    on_change = function()
      say_sub()
      win.dirty = true
    end }
  use_tool(tool)
  print(("photo: %s %s%s"):format(tool == "crop" and "cropping" or "adjusting", from,
                                  original and " again, for " .. current or ""))
  if not original and recipe then notice(recipe) end
end

local function end_edit()
  edit.part:close()
  edit = nil
  place()
  to_fit()
  say_sub()
  win:focus_on(view)
  win.dirty = true
  print("photo: edit closed")
end

local function leave_edit()
  if not edit or saving or asking then return end
  if not edit.change:changed() then return end_edit() end

  local function close_sheet()
    asking:close()
    asking = nil
    win:focus_on(edit.part.view)
    win.dirty = true
  end

  asking = ui.sheet{ title = "Discard your changes?", w = 420,
                     sub = base(current) .. " stays as it was." }
  asking:foot{ { "Discard", function() close_sheet(); end_edit() end, true }, { "Cancel", close_sheet } }
  asking.on_cancel = close_sheet
  win:add(asking)
  win.dirty = true
  print("photo: asking before losing the edit")
end

-- A tool's button or key: to that tool, or away from it when it is on.
local function press_tool(tool)
  if not edit then start_edit(tool)
  elseif edit.tool == tool then leave_edit()
  elseif not saving and not asking then use_tool(tool) end
end

-- One of the worker's calls, the edit held still meanwhile. `done` is given
-- its answer when it worked.
local function write_edit(source, args, done)
  local frame = edit.change.frame

  panel.keep(edit.from)

  args.from, args.frame = edit.from, frame:cut()
  args.look = use("/Kosmos/Libraries/develop.lua").line(edit.change.recipe)
  args.w, args.h, args.orientation = frame.was_w, frame.was_h, edit.orientation
  saving, edit.part.busy = true, true
  say_sub()

  win:ask(source, args, function(ok, why)
    saving, edit.part.busy = false, false

    if not ok then
      say_sub()
      notice("Couldn't save it: " .. tostring(why))
      print("photo: not saved: " .. tostring(why))
      return
    end

    end_edit()
    done(ok)
  end, "save an edited picture")
end

local function save_to(to)
  write_edit(SAVE_COPY, { to = to }, function()
    print(("photo: saved %s"):format(to))
    ui.forget_picture(to)
    if to == current then
      facts_of = nil
      show(to)
    else
      open_path(to)
    end
    notice("Saved as " .. base(to))
  end)
end

local function can_save_as() return edit and not saving and not asking and edit.change:edited() end

local function save_as()
  if not can_save_as() then return end

  local dir = dir_of(edit.from)
  local name_ = files.free_name(dir, photos.edited_name(base(edit.from)))

  if not name_ then return end

  local kind = name_:lower():match("%.(%a+)$")

  if kind == "jpeg" then kind = "jpg" end

  local chooser = use("/Kosmos/Libraries/panel.lua").save{
    start = dir, name = name_, as_value = kind,
    as = { { "jpg", "JPEG", "jpg" }, { "png", "PNG, full quality", "png" },
           { "webp", "WebP", "webp" } },
    on_choose = function(path, as)
      local ext = path:lower():match("%.(%a+)$")

      if ext ~= "png" and ext ~= "jpg" and ext ~= "jpeg" and ext ~= "webp" then
        path = path .. "." .. (as or "png")
      end

      if can_save_as() then save_to(path) end
    end }

  if chooser then chooser:run() end
end

-- Save, on an edited copy; Save Copy, on any other picture. Where Photo
-- Viewer may not write beside the picture, it asks where the copy goes.
local function save_edit()
  if not edit or saving or asking or not edit.change:changed() then return end

  local dir = dir_of(edit.from)
  local free, why = nil, nil

  if not edit.copy then free, why = files.free_name(dir, photos.edited_name(base(edit.from))) end

  local to = edit.copy or free and files.join(dir, free)

  if not to then return notice("Couldn't save a copy: " .. tostring(why)) end
  if panel.change(to) then save_to(to) else save_as() end
end

local function replace_original()
  if not can_save_as() or not panel.change(edit.from) then return end
  if edit.copy and not panel.change(edit.copy) then return end

  write_edit(REPLACE, { copy = edit.copy }, function(to)
    print(("photo: replaced %s"):format(to))
    ui.forget_picture(to)
    facts_of = nil
    open_path(to)
    notice("Saved as " .. base(to) .. ". The original is in the Trash.")
  end)
end

-- The Export sheet: over the edit when there is one, which stays open, or
-- over the picture as it is.
local function export()
  if asking or saving or marking or not editable() then return end

  local from = edit and edit.from or current
  local facts = pictures.facts(from) or {}
  local cropframe = use("/Kosmos/Libraries/cropframe.lua")
  local cut = (edit and edit.change.frame or cropframe.new(iw, ih)):cut()
  local look = edit and use("/Kosmos/Libraries/develop.lua").line(edit.change.recipe) or ""
  local jpeg = from:lower():match("%.jpe?g$")
  local stem = base(current):match("^(.+)%.[^.]+$") or base(current)
  local sheet

  local function ask(to, finish, done)
    win:ask(EXPORT, { from = from, to = to, frame = cut, look = look, finish = finish }, done, "export a picture")
  end

  sheet = use("/Kosmos/Libraries/exportsheet.lua").open{
    win = win, name = stem, folder = dir_of(current), w = cut.w, h = cut.h,
    place = not (jpeg and not facts.lat),
    kept = use("/Kosmos/Libraries/prefs.lua").open("photo", use("/Kosmos/Libraries/exportsheet.lua").DEFAULTS),
    count = function(finish, done) ask(nil, finish, done) end,
    closed = function()
      asking = nil
      win:focus_on(edit and edit.part.view or view)
      win.dirty = true
    end,
    export = function(to, finish)
      notice("Exporting " .. base(to) .. "\u{2026}")
      ask(to, finish, function(made, why)
        if made then notice(("Exported %s, %s"):format(base(to), files.size(made.bytes)))
        else notice("Couldn't export it: " .. tostring(why)) end
      end)
    end }
  asking = sheet.view
end

local function edit_items()
  local busy = saving or nil
  local same = busy or (not edit.change:changed()) or nil
  local whole = busy or (not edit.change:edited()) or nil

  return {
    { heading = true, text = "Picture" },
    { text = edit.copy and "Save" or "Save Copy", line = edit.copy and "save" or "savecopy", hint = "Ctrl S",
      disabled = same, on_choose = save_edit },
    { text = "Save As Copy\u{2026}", line = "saveas", hint = "Shift Ctrl S", disabled = whole, on_choose = save_as },
    { text = "Replace Original", line = "swap", disabled = whole, on_choose = replace_original },
    { text = "Export\u{2026}", line = "export", hint = "Shift Ctrl E", disabled = busy, on_choose = export },
    { text = "Undo", line = "undo", hint = "Ctrl Z", disabled = busy or #edit.change.undos == 0 or nil,
      on_choose = function() edit.change:undo() end },
    { text = "Redo", line = "redo", hint = "Shift Ctrl Z", disabled = busy or #edit.change.redos == 0 or nil,
      on_choose = function() edit.change:redo() end },
    { text = edit.copy and "Revert to Original" or "Reset All", line = "revert",
      disabled = whole, on_choose = function() edit.change:reset() end },
    { text = "Cancel", line = "close", hint = "Escape", disabled = busy, on_choose = leave_edit },
    ui.shortcuts_foot(),
  }
end

local function turn_items()
  local items = {}

  for i, t in ipairs(TURNS) do
    items[i] = { text = t.text, line = t.line, hint = t.hint, disabled = (not turnable()) or nil,
                 on_choose = function() turn(t.how) end }
  end

  return items
end

local function zoom_items()
  local none = iw == 0 or nil
  local now = zoom_now()

  if not now then return {} end

  return {
    { text = "Zoom", line = "zoom", value = function() return now:percent() .. "%" end,
      less = function() zoom_by(-1); say_sub(); win.dirty = true end,
      more = function() zoom_by(1); say_sub(); win.dirty = true end },
    { text = "Actual Size", line = "actual", hint = "Ctrl 0", disabled = none,
      mark = (not now.fit and now.scale == 1) or nil,
      on_choose = function() zoom_to(1); say_sub() end },
    { text = "Zoom to Fit", line = "fit", hint = "Ctrl 9", disabled = none, mark = now.fit,
      on_choose = function() to_fit(); say_sub() end },
  }
end

local dots = ui.dots(function()
  if edit then
    local items = edit_items()

    if zoom_now() then
      table.insert(items, #items, { heading = true, text = "View" })
      for _, it in ipairs(zoom_items()) do table.insert(items, #items, it) end
    end

    return items
  end

  local file = is_file(current) and iw > 0
  local with = file and open_with_items() or {}
  local items = {
    { tile = true, text = "Open\u{2026}", line = "open", on_choose = open_one },
    { tile = true, text = "Slideshow", line = "slides", on_choose = function() go_full(true) end },
    { tile = true, text = "Full Screen", line = "fullscreen", on_choose = function() go_full(false) end },

    { heading = true, text = "Picture" },
  }

  for _, it in ipairs(turn_items()) do items[#items + 1] = it end

  if pictures.can_crop(current) then
    items[#items + 1] = { text = "Crop", line = "crop", hint = "C", disabled = (not editable()) or nil,
                          on_choose = function() start_edit("crop") end }
    items[#items + 1] = { text = "Adjust", line = "adjust", hint = "A", disabled = (not editable()) or nil,
                          on_choose = function() start_edit("adjust") end }

    local original = editable() and edited_from(current)

    items[#items + 1] = { text = "Revert to Original", line = "revert", disabled = (not original) or nil,
                          on_choose = function()
                            start_edit("crop")
                            if edit and edit.change:edited() then edit.change:reset() end
                          end }
  end

  for _, it in ipairs({
    { heading = true, text = "File" },
    { text = "Open With", line = "openwith", submenu = with, disabled = (#with == 0) or nil },
    { text = "Export\u{2026}", line = "export", hint = "Shift Ctrl E", disabled = (not editable()) or nil,
      on_choose = export },
    { text = "Mark Up", line = "markpen", disabled = (not markable()) or nil, on_choose = mark_up },
    { text = "Set as Wallpaper", line = "wallpaper", disabled = (not file) or nil,
      on_choose = set_wallpaper },
    { text = "Move to Trash", line = "trash", hint = "Delete", disabled = (not file) or nil,
      on_choose = to_trash },

    { heading = true, text = "View" },
  }) do
    items[#items + 1] = it
  end

  for _, it in ipairs(zoom_items()) do items[#items + 1] = it end

  items[#items + 1] = { text = "Filmstrip", line = "pictures", hint = "F", mark = strip_on,
                        disabled = (not folder) or nil, on_choose = toggle_strip }
  items[#items + 1] = { text = "Info", line = "info", hint = "I", mark = info_on,
                        disabled = (not is_file(current)) or nil, on_choose = toggle_info }
  items[#items + 1] = { text = "Sort By", line = "sort", disabled = (not folder) or nil, submenu = {
    { text = "Name", mark = folder and folder.order == "name", on_choose = function() sort_by("name") end },
    { text = "Date Taken", mark = folder and folder.order == "taken",
      on_choose = function() sort_by("taken") end },
  } }
  items[#items + 1] = ui.shortcuts_foot()

  return items
end)

back.on_click = function() step(-1) end
forward.on_click = function() step(1) end
info_tool.on_click = function() toggle_info() end
full_tool.on_click = function() go_full(false) end
mark_tool.on_click = function() mark_up() end
turn_tool.on_click = function() turn("left") end
crop_tool.on_click = function() press_tool("crop") end
adjust_tool.on_click = function() press_tool("adjust") end
undo_tool.on_click = function() edit.change:undo() end
redo_tool.on_click = function() edit.change:redo() end
copy_tool.on_click = save_edit
save_tool.on_click = save_edit
zoom_tool.on_click = function(self) win:open_app_menu(self, zoom_items()) end

if not full then
  header = ui.header{ x = 0, y = 0, w = W, title = base(name), sub = "",
                      left = { back, forward },
                      right = { undo_tool, redo_tool, ui.tool_gap(), turn_tool, crop_tool, adjust_tool, mark_tool,
                                ui.tool_gap(), zoom_tool, ui.tool_gap(), info_tool, full_tool,
                                ui.tool_gap(), copy_tool, save_tool, dots },
                      title_bar = true }
end

--------------------------------------------------------------------------
-- Keys.
--------------------------------------------------------------------------

local function zoom_key(k, mods)
  if mods ~= keys.CTRL and mods ~= keys.CTRL | keys.SHIFT then return false end
  if iw == 0 then return false end

  if k == 48 then zoom_to(1)                                -- Ctrl 0
  elseif k == 57 then to_fit()                              -- Ctrl 9
  elseif k == 61 or k == 43 then zoom_by(1)                 -- Ctrl + (=)
  elseif k == 45 then zoom_by(-1)                           -- Ctrl -
  else return false end

  say_sub()
  return true
end

function win:on_key(c)
  local k, mods = keys.parts(c)

  if marking then
    marking:key(c)
    return true
  end

  if asking then
    if k == keys.ESCAPE then asking.on_cancel() end
    return true
  end

  if (k == 101 or k == 69) and mods == keys.CTRL | keys.SHIFT then export() return true end

  if edit then
    if k == keys.ESCAPE then leave_edit() return true end
    if (k == 99 or k == 67) and mods == 0 then press_tool("crop") return true end
    if (k == 97 or k == 65) and mods == 0 then press_tool("adjust") return true end
    if c == 26 and not saving then edit.change:undo() return true end              -- Ctrl Z
    if c == 25 and not saving then edit.change:redo() return true end              -- Ctrl Y

    if (k == 122 or k == 90) and mods == keys.CTRL | keys.SHIFT then
      if not saving then edit.change:redo() end
      return true
    end

    if c == 19 then save_edit() return true end                                    -- Ctrl S
    if (k == 115 or k == 83) and mods == keys.CTRL | keys.SHIFT then save_as() return true end

    if mods == keys.CTRL and (k == 91 or k == 93) then
      turn(k == 91 and "left" or "right")
      return true
    end

    if zoom_now() and zoom_key(k, mods) then
      win.dirty = true
      return true
    end

    return edit.part:key(k, mods)
  end

  if full then
    bar_up()

    if k == keys.ESCAPE or c == keys.F[11] then again("") return true end
    if k == keys.SPACE and mods == 0 then set_playing(not playing) return true end
    if k == keys.RIGHT and mods == 0 then step(1, true); shown_at = sys.ticks() return true end
    if k == keys.LEFT and mods == 0 then step(-1, true); shown_at = sys.ticks() return true end

    return zoom_key(k, mods)
  end

  if mods == 0 then
    if k == keys.RIGHT then step(1) return true end
    if k == keys.LEFT then step(-1) return true end
    if k == keys.HOME then first_or_last(false) return true end
    if k == keys.END then first_or_last(true) return true end
    if k == keys.DELETE then to_trash() return true end
    if c == keys.F[11] then go_full(false) return true end
    if k == 102 or k == 70 then toggle_strip() return true end    -- F
    if k == 105 or k == 73 then toggle_info() return true end     -- I
    if k == 99 or k == 67 then start_edit("crop") return true end       -- C
    if k == 97 or k == 65 then start_edit("adjust") return true end      -- A
  end

  if (k == 70 or k == 102) and mods == keys.SHIFT then toggle_strip() return true end
  if (k == 73 or k == 105) and mods == keys.SHIFT then toggle_info() return true end

  if mods == keys.CTRL and (k == 91 or k == 93) then              -- Ctrl [ and ]
    turn(k == 91 and "left" or "right")
    return true
  end

  return zoom_key(k, mods)
end

-- Dropped from Tracker, one path a line: the first opens, with its folder.
function win:on_drop(kind, payload)
  if kind ~= "files" or edit then return false end

  local first = payload:match("^[^\n]+")

  if not first then return false end

  open_path(first)
  return true
end

function win:on_resize(w, h)
  W, H = w, h
  place()

  if not edit then
    z:settle()
  end

  if full then lay_bar() end

  want_thumbs()
end

--------------------------------------------------------------------------
-- Together, and the first picture.
--------------------------------------------------------------------------

-- The picture first, so the strip, the panel and the header are drawn
-- over the part of a scaled pixel it may draw past its edge.
win:add(view)

if full then
  win:add(fsbar)
  lay_bar()
else
  win:add(strip)
  win:add(facts_panel)
  win:add(header)
  win:add(banner)
end

win:add(ticker)
place()

if is_file(name) then
  open_path(name)
else
  show(name)
end

if full then
  print(("photo: full screen %dx%d%s"):format(W, H,
        playing and (", slideshow every " .. every .. " seconds") or ""))

  if playing then print("photo: slideshow playing") end
end

retime()
win:focus_on(view)
if markup and not full then mark_up() end
win:run()
