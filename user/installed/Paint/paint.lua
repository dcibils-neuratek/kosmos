-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies picture
-- kosmos: pastes picture
-- kosmos: icon paint
-- kosmos: name Kosmos Paint
-- kosmos: section Media & Graphics
-- kosmos: about Layered pictures, in 8 or 16 bits
-- kosmos: image media
-- kosmos: depends media
-- Kosmos Paint: a layered picture in a window (`docs/photoedit.md`, the
-- window `docs/photoedit.html`'s *Full*, agreed by Diego).
--
--   /Kosmos/Apps/Paint/paint.lua /Home/Photos/harbour.jpg   a picture, as a layer
--   /Kosmos/Apps/Paint/paint.lua /Home/Photos/Harbour.paint a document
--   ... --layer PICTURE        another picture placed over it, as a layer
--   ... --blend MODE           and that layer's blend mode, by name
--   ... --save-as FOLDER.paint  and the document saved there, once open
--
-- (`paint` at the prompt is the demo Paint until it retires - decision 12 -
-- and then this.)
--
-- **Step P3** (`photoedit.md` 7): a picture or a `.paint` opened onto the
-- canvas, fit, zoomed and moved; the layers panel - add, hide, opacity,
-- blend, reorder, group, remove; and the document saved and opened again.
-- The tools, Simple's Develop view, adjustments, selections and Export are
-- P4 and after; none of them is shown until it works (`hig.md`, principle
-- 5).
--
-- **The thinnest layer** (`CLAUDE.md`, kits supply and applications
-- orchestrate): the document is `paintdoc.lua`'s, the pixels and their
-- compositing the Canvas Kit's, every picture format the Picture Kit's -
-- both in `media.elf`, as `/Kosmos/Kits/canvas` and `/Kosmos/Kits/picture`.
-- What is here is which layer, where, and what a press does. No pixel is
-- computed in Lua: the canvas is composited by the kit into a surface this
-- window lends its painter (`ui.lend_picture`), at the pyramid's level for
-- the zoom, and the compositor scales the rest.
--
-- **The lines it prints are what the suite waits for** (`run_paint.py`):
-- "paint: opened PATH, W × H, D-bit, N layers", "paint: layer ID NAME,
-- BLEND OPACITY%", "paint: canvas at X,Y WxH, level L, N%", "paint: saved
-- PATH, N layer files" and "paint: stack N entries".

local ui       = use("/Kosmos/Libraries/ui.lua")
local panel    = use("/Kosmos/Libraries/panel.lua")
local files    = use("/Kosmos/Libraries/files.lua")
local keys     = use("/Kosmos/Libraries/keys.lua")
local paintdoc = use("/Kosmos/Libraries/paintdoc.lua")
local undo     = use("/Kosmos/Libraries/undo.lua")
local wmproto  = use("/Kosmos/Libraries/wmproto.lua")
local inspector = use("/Kosmos/Libraries/inspector.lua")
local picture  = use("/Kosmos/Kits/picture")
local canvas   = use("/Kosmos/Kits/canvas")

local theme = ui.theme
local L = ui.layout

--------------------------------------------------------------------------
-- What was asked for.
--------------------------------------------------------------------------

local name, extra, extra_blend, save_as_path = nil, nil, nil, nil

do
  local words = files.words(args)
  local i = 1

  while i <= #words do
    local w = words[i]

    if w == "--layer" and words[i + 1] then
      extra, i = words[i + 1], i + 2
    elseif w == "--blend" and words[i + 1] then
      extra_blend, i = words[i + 1], i + 2
    elseif w == "--save-as" and words[i + 1] then
      save_as_path, i = words[i + 1], i + 2
    else
      name, i = name or w, i + 1
    end
  end
end

local LAYERS_W, INSPECT_W, TOOLS_H, STATUS_H = 268, 286, 40, 28
local ROW_H, THUMB_W, THUMB_H = 44, 40, 28

-- What the Picture Kit reads, by a file's extension (`picture.kinds`).
local PICTURES = { png = true, jpg = true, jpeg = true, webp = true, avif = true,
                   tif = true, tiff = true, gif = true, bmp = true, svg = true }

local function is_picture(n) return PICTURES[(n:lower():match("%.(%w+)$")) or ""] == true end

local function base(p) return tostring(p):match("([^/]+)$") or tostring(p) end
local function dir_of(p)
  local d = tostring(p):match("^(.*)/[^/]*$")

  return (d == nil or d == "") and "/" or d
end
local function stem(p) return (base(p):gsub("%.[^.]*$", "")) end

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

local screen_w, screen_h = ui.screen()

local W = math.max(900, math.min(1240, screen_w - 60))
local H = math.max(560, math.min(780, screen_h - 100))

local win, err = ui.window{ title = "Kosmos Paint", w = W, h = H, x = 60, y = 50,
                            drops = true, header = true }

if not win then
  print("paint: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- The document.
--------------------------------------------------------------------------

local doc, cv = nil, nil        -- paintdoc's, and the Canvas Kit's
local path = nil                -- the .paint it is saved as, or nil
local title = "Untitled"
local selected = nil            -- a layer's id
local dirty = false

local scale, fit = 1, true      -- the zoom, and whether it is Fit

-- The tool, the brush's settings, the stroke being painted and the undo
-- list of strokes (`docs/photoedit.md` P7b).
local tool = "move"             -- "move", "brush" or "eraser"
local brush = { size = 24, hardness = 80, opacity = 100, colour = inspector.COLOURS[1][1] }
local stroke = nil              -- { s = the kit's stroke, layer = id }
local history = nil
local cx, cy = 0, 0             -- the document's pixel at the view's middle

local thumbs = {}               -- id -> surface
local thumbs_stale = {}         -- id -> true: to be made again
local function thumb_name(id) return "paint-thumb-" .. id end

local function free_thumbs()
  for id in pairs(thumbs) do ui.lend_picture(thumb_name(id), nil) end

  thumbs, thumbs_stale = {}, {}
end

local function layer_words(l)
  if l.kind == "group" then
    local n = #l.children

    return ("Group · %d layer%s"):format(n, n == 1 and "" or "s")
  end

  if l.source and cv then
    return "Photograph · " .. ("%d × %d"):format(doc.w, doc.h)
  end

  local full = cv and cv:tiles(l.id) or 0

  return ("Pixels · %d tile%s"):format(full, full == 1 and "" or "s")
end

local function blend_words(l)
  for i, n in ipairs(paintdoc.BLENDS) do
    if n == l.blend then
      local words = paintdoc.BLEND_NAMES[i]

      if l.opacity < 1 then words = ("%s %d%%"):format(words, math.floor(l.opacity * 100 + 0.5)) end

      return words
    end
  end

  return l.blend
end

local function say_layer(l)
  print(("paint: layer %d %s, %s %d%%"):format(l.id, l.name, l.blend,
                                               math.floor(l.opacity * 100 + 0.5)))
end

-- The stack to the canvas, after every change.
local canvas_dirty = true

local function restack()
  if not cv then return end

  local stack = doc:describe()
  local ok, why = cv:set(stack)

  if not ok then print("paint: the stack was refused: " .. tostring(why)) end

  print(("paint: stack %d entries"):format(#stack))
  canvas_dirty = true
  win.dirty = true
end

local function changed()
  dirty = true
  restack()
end

--------------------------------------------------------------------------
-- Opening.
--------------------------------------------------------------------------

local header                    -- below

local function say_sub()
  if not header then return end

  if not doc then
    header.title, header.sub = "Kosmos Paint", "No picture"
    return
  end

  local n = doc:count()

  header.title = title .. (dirty and " (edited)" or "")
  header.sub = ("%d × %d · %d-bit · %s · %d layer%s"):format(doc.w, doc.h, doc.depth, doc.profile,
                                                             n, n == 1 and "" or "s")
end

local function to_fit()
  local vw, vh = 10, 10

  if win.canvas_view then vw, vh = win.canvas_view.w - 24, win.canvas_view.h - 24 end

  fit = true
  scale = doc and math.min(1, vw / doc.w, vh / doc.h) or 1
  cx, cy = doc and doc.w / 2 or 0, doc and doc.h / 2 or 0
  canvas_dirty = true
end

local function begin(d, c)
  if cv then cv:free() end

  free_thumbs()
  doc, cv = d, c
  selected = nil
  history = undo.new{
    apply = function(step, way)
      local ok, why = (way == "undo" and cv.undo or cv.redo)(cv, step.id)

      if not ok then print("paint: " .. tostring(why)) end
      doc:touched(step.layer)
      canvas_dirty = true
      win.dirty = true
    end,
    drop = function(step) cv:forget(step.id) end,
  }

  local rows = doc:rows()

  if rows[1] then selected = rows[1].layer.id end
end

-- A decoded picture or a surface as a layer called `called`, in the middle
-- of `doc`, above `above` or at the top.
local function lay(pic, called, source, above)
  local l = assert(doc:add_layer{ kind = "pixels", name = called, source = source, above = above })
  local ok, why = cv:plane(l.id, 4)

  if ok then
    local pw, ph = pic:size()

    ok, why = cv:place(l.id, pic, (doc.w - pw) // 2, (doc.h - ph) // 2)
  end

  if not ok then
    doc:remove(l.id)
    return nil, why
  end

  doc:touched(l.id)
  return l
end

-- An SVG file drawn with its longer side at 2048, as the Picture Kit gives a
-- picture: the pixels, and their width, height and depth.
local function drawing(p)
  local s, why = use("/Kosmos/Libraries/pictures.lua").sized(p, 2048)

  if not s then return nil, why end

  local w, h = s:size()

  return s, { width = w, height = h, depth = 8 }
end

local function is_drawing(p) return p:lower():match("%.svg$") ~= nil end

-- A picture file as a layer of `doc`.
local function place_picture(p, above)
  local pic, facts

  if is_drawing(p) then pic, facts = drawing(p)
  else pic, facts = picture.read(p, { depth = doc.depth }) end

  if not pic then return nil, facts end

  local l, why = lay(pic, base(p), p, above)

  pic:free()
  return l, why
end

local function open_picture(p)
  local facts, why

  if is_drawing(p) then
    local s

    s, facts = drawing(p)
    if not s then return nil, facts end
    s:free()
  else
    facts, why = picture.probe(p)
  end

  if not facts then return nil, why end

  local depth = facts.depth > 8 and 16 or 8
  local d = assert(paintdoc.new{ w = facts.width, h = facts.height, depth = depth,
                                 profile = "sRGB" })
  local c, cwhy = canvas.open(d.w, d.h, d.depth)

  if not c then return nil, cwhy end

  begin(d, c)

  local l, lwhy = place_picture(p)

  if not l then return nil, lwhy end

  assert(doc:set(l.id, "locked", true))
  selected = l.id
  title, path = stem(p), nil
  return true
end

local function open_document(folder)
  local d, why = paintdoc.open(folder)

  if not d then return nil, why end

  local c, cwhy = canvas.open(d.w, d.h, d.depth)

  if not c then return nil, cwhy end

  local failed = nil

  d:each(function(l)
    if failed or l.kind ~= "pixels" then return end

    local ok, lwhy = c:read_layer(l.id, paintdoc.layer_path(folder, l.id))

    if not ok then failed = ("layer %d: %s"):format(l.id, tostring(lwhy)) end
  end)

  if failed then
    c:free()
    return nil, failed
  end

  begin(d, c)
  d.touched_ids = {}
  title, path = stem(folder), folder
  return true
end

local function open_path(p)
  local ok, why

  if p:lower():match("%.paint/?$") then
    ok, why = open_document((p:gsub("/$", "")))
  else
    ok, why = open_picture(p)
  end

  if not ok then
    print(("paint: can't open %s: %s"):format(p, tostring(why)))
    win:notice(("Couldn't open %s: %s"):format(base(p), tostring(why)))
    return false
  end

  dirty = false
  to_fit()
  restack()
  say_sub()
  print(("paint: opened %s, %d × %d, %d-bit, %d layers"):format(p, doc.w, doc.h, doc.depth,
                                                                doc:count()))

  for _, r in ipairs(doc:rows()) do say_layer(r.layer) end

  win:retitle("Kosmos Paint - " .. title)
  return true
end

--------------------------------------------------------------------------
-- The pieces.
--------------------------------------------------------------------------

local tools = ui.view{ x = 0, y = L.head, w = W, h = TOOLS_H }
local layers = ui.view{ x = 0, y = L.head + TOOLS_H, w = LAYERS_W, h = 100 }
local view = ui.view{ x = LAYERS_W, y = L.head + TOOLS_H, w = 100, h = 100 }
local inspect = ui.view{ x = 0, y = L.head + TOOLS_H, w = INSPECT_W, h = 100 }
local status = ui.view{ x = 0, y = 0, w = W, h = STATUS_H }

view.focusable = true
win.canvas_view = view

-- Layers' head: the selected layer's blend mode and opacity.
local blend_choices = {}

for i, n in ipairs(paintdoc.BLENDS) do blend_choices[i] = { n, paintdoc.BLEND_NAMES[i] } end

local blend_drop = ui.dropdown{ choices = blend_choices, value = "normal", w = 124, name = "blend" }
local opacity = ui.slider{ w = 100, max = 100, value = 100, name = "opacity" }

local add_button = ui.button{ text = "Layer", icon = "plus", name = "add layer" }
local group_button = ui.button{ text = "Group", name = "group" }
local more_button = ui.iconbutton{ icon = "more", name = "layer menu" }

layers:add(blend_drop)
layers:add(opacity)
layers:add(add_button)
layers:add(group_button)
layers:add(more_button)

-- The inspector's: the same two, for the layer as a whole (the mockup's
-- *Layer* section), and its visibility.
local i_blend = ui.dropdown{ choices = blend_choices, value = "normal", w = INSPECT_W - 120,
                             name = "inspector blend" }
local i_opacity = ui.slider{ w = INSPECT_W - 150, max = 100, value = 100, name = "inspector opacity" }

inspect:add(i_blend)
inspect:add(i_opacity)

local zoom_out = ui.iconbutton{ icon = "minus", name = "zoom out" }
local zoom_in = ui.iconbutton{ icon = "plus", name = "zoom in" }
local fit_tool = ui.iconbutton{ icon = "fit", name = "zoom to fit" }
local actual_tool = ui.iconbutton{ icon = "actual", name = "actual size" }

for _, b in ipairs({ zoom_out, zoom_in, fit_tool, actual_tool }) do tools:add(b) end

-- The tools, each with its key, and the brush's options after them.
local TOOLS = { { "move", "hand", "V" }, { "brush", "brush", "B" }, { "eraser", "eraser", "E" } }
local tool_buttons = {}

for i, t in ipairs(TOOLS) do
  tool_buttons[i] = ui.iconbutton{ icon = t[2], name = t[1] .. " tool" }
  tools:add(tool_buttons[i])
end

local colour_choices = {}

for i, c in ipairs(inspector.COLOURS) do colour_choices[i] = { c[1], c[2] } end

local size_slider = ui.slider{ w = 90, max = 300, value = brush.size, name = "brush size" }
local hard_slider = ui.slider{ w = 70, max = 100, value = brush.hardness, name = "brush hardness" }
local opacity_slider = ui.slider{ w = 70, max = 100, value = brush.opacity, name = "brush opacity" }
local colour_drop = ui.dropdown{ choices = colour_choices, value = brush.colour, w = 100,
                                 name = "brush colour" }

for _, c in ipairs({ size_slider, hard_slider, opacity_slider, colour_drop }) do tools:add(c) end

-- What the options are called, drawn before each by `tools:draw`.
local OPTION_WORDS = { { size_slider, "Size" }, { hard_slider, "Hardness" },
                       { opacity_slider, "Opacity" }, { colour_drop, "Colour" } }

local HEAD_ROWS = 42                  -- the layers pane's title
local LHEAD = 44                      -- its blend and opacity
local LFOOT = 44                      -- its buttons

local function place()
  local top = L.head + TOOLS_H
  local mid_h = H - top - STATUS_H

  tools.x, tools.y, tools.w = 0, L.head, W
  layers.x, layers.y, layers.w, layers.h = 0, top, LAYERS_W, mid_h
  inspect.x, inspect.y, inspect.w, inspect.h = W - INSPECT_W, top, INSPECT_W, mid_h
  view.x, view.y, view.w, view.h = LAYERS_W, top, W - LAYERS_W - INSPECT_W, mid_h
  status.x, status.y, status.w = 0, H - STATUS_H, W

  local x = 12

  for _, b in ipairs(tool_buttons) do
    b.x, b.y = x, (TOOLS_H - b.h) // 2
    x = x + b.w + 4
  end

  x = x + 14

  for _, o in ipairs(OPTION_WORDS) do
    x = x + gfx.measure(o[2], ui.type("small")) + 8
    o[1].x, o[1].y = x, (TOOLS_H - o[1].h) // 2
    x = x + o[1].w + 16
  end

  x = W - 12

  for i = 4, 1, -1 do
    local b = ({ zoom_out, zoom_in, fit_tool, actual_tool })[i]

    x = x - b.w
    b.x, b.y = x, (TOOLS_H - b.h) // 2
    x = x - 4
  end

  blend_drop.x, blend_drop.y = 12, HEAD_ROWS + (LHEAD - blend_drop.h) // 2
  opacity.x = blend_drop.x + blend_drop.w + 12
  opacity.w = LAYERS_W - opacity.x - 14
  opacity.y = HEAD_ROWS + (LHEAD - opacity.h) // 2

  add_button.x, add_button.y = 12, mid_h - LFOOT + (LFOOT - add_button.h) // 2
  group_button.x, group_button.y = add_button.x + add_button.w + 8, add_button.y
  more_button.x, more_button.y = LAYERS_W - more_button.w - 12, mid_h - LFOOT + (LFOOT - more_button.h) // 2

  i_blend.x, i_blend.y = 100, 0
  i_opacity.x, i_opacity.y = 100, 0
end

--------------------------------------------------------------------------
-- The zoom: Fit, or a step from the list, about a point.
--------------------------------------------------------------------------

local ZOOMS = { 0.03125, 0.0625, 0.125, 0.25, 1 / 3, 0.5, 2 / 3, 1, 1.5, 2, 3, 4, 6, 8 }

local function percent() return math.floor(scale * 100 + 0.5) end

local function clamp()
  if not doc then return end

  local vw, vh = view.w, view.h
  local hw, hh = vw / 2 / scale, vh / 2 / scale

  if doc.w * scale <= vw then cx = doc.w / 2 else cx = math.max(hw, math.min(doc.w - hw, cx)) end
  if doc.h * scale <= vh then cy = doc.h / 2 else cy = math.max(hh, math.min(doc.h - hh, cy)) end
end

local function zoom_to(to, px, py)
  if not doc then return end

  px, py = px or view.w / 2, py or view.h / 2

  -- The document's pixel under (px, py) stays there.
  local ux = cx + (px - view.w / 2) / scale
  local uy = cy + (py - view.h / 2) / scale

  scale, fit = math.max(ZOOMS[1], math.min(ZOOMS[#ZOOMS], to)), false
  cx = ux - (px - view.w / 2) / scale
  cy = uy - (py - view.h / 2) / scale
  clamp()
  canvas_dirty = true
  print(("paint: zoom %d%%"):format(percent()))
  win.dirty = true
end

local function zoom_by(way, px, py)
  local to = scale

  if way > 0 then
    for _, z in ipairs(ZOOMS) do if z > scale + 1e-6 then to = z break end end
  else
    for i = #ZOOMS, 1, -1 do if ZOOMS[i] < scale - 1e-6 then to = ZOOMS[i] break end end
  end

  zoom_to(to, px, py)
end

--------------------------------------------------------------------------
-- The canvas: composited by the kit at the level the zoom wants.
--------------------------------------------------------------------------

local CANVAS = "paint-canvas"
local surface, surface_w, surface_h = nil, 0, 0
local shown = nil               -- what the surface holds: { level, x, y, w, h, dx, dy, dw, dh }
local said_at = nil

local function level_for(s)
  local l = 0

  while s <= 0.5 + 1e-9 and l < cv:levels() - 1 do
    s = s * 2
    l = l + 1
  end

  return l
end

--
-- Where the document lands in the view, and which of its pixels at which
-- level: the visible part only, composited at the level's own pixels. The
-- level is the one the screen's own pixels want, at any scale of the desktop.
--
local function frame()
  local level = level_for(scale * (win.pct or 100) / 100)
  local k = 1 << level                          -- level pixels to document pixels
  local s = scale * k                           -- screen pixels for one level pixel
  local lw, lh = (doc.w + k - 1) // k, (doc.h + k - 1) // k

  -- The document's corner on the view, in screen pixels.
  local ox = math.floor(view.w / 2 - cx * scale + 0.5)
  local oy = math.floor(view.h / 2 - cy * scale + 0.5)

  -- The level pixels visible.
  local x0 = math.max(0, math.floor(-ox / s))
  local y0 = math.max(0, math.floor(-oy / s))
  local x1 = math.min(lw, math.ceil((view.w - ox) / s))
  local y1 = math.min(lh, math.ceil((view.h - oy) / s))

  if x1 <= x0 or y1 <= y0 then return nil end

  return {
    level = level, x = x0, y = y0, w = x1 - x0, h = y1 - y0,
    dx = ox + math.floor(x0 * s + 0.5), dy = oy + math.floor(y0 * s + 0.5),
    dw = math.floor((x1 - x0) * s + 0.5), dh = math.floor((y1 - y0) * s + 0.5),
  }
end

local function composite()
  local f = frame()

  if not f then
    shown = nil
    return
  end

  if not surface or surface_w < f.w or surface_h < f.h then
    if surface then ui.lend_picture(CANVAS, nil) end

    surface_w, surface_h = math.max(f.w, view.w), math.max(f.h, view.h)
    surface = gfx.surface{ w = surface_w, h = surface_h }
  end

  local ok, why = cv:render(surface, f.level, f.x, f.y, f.w, f.h, 0, 0)

  if not ok then print("paint: the canvas could not be composited: " .. tostring(why)) end

  ui.lend_picture(CANVAS, surface)
  shown = f
  canvas_dirty = false
end

function view:draw(g)
  g:fill(0, 0, self.w, self.h, theme.console)

  if not doc then
    local words, role = "Open a picture or a .paint document", ui.type("small")

    g:text((self.w - gfx.measure(words, role)) // 2, self.h // 2 - 10, words,
           theme.console_text or theme.text_dim, nil, role)
    return
  end

  if canvas_dirty then composite() end

  local f = shown

  if not f then return end

  -- The surface's top-left f.w by f.h, drawn at its screen size: crop
  -- through `lent`'s source size by lending only that part is the kit's;
  -- the surface is at least that large, so the source is its corner.
  g.ops[#g.ops + 1] = {
    op = "image", asset = CANVAS, sx = 0, sy = 0, w = f.w, h = f.h,
    x = g.ox + f.dx, y = g.oy + f.dy,
    dw = (f.dw ~= f.w or f.dh ~= f.h) and f.dw or nil,
    dh = (f.dw ~= f.w or f.dh ~= f.h) and f.dh or nil,
    smooth = (f.dw * (win.pct or 100) ~= f.w * 100 and f.dw * (win.pct or 100) < f.w * 200) or nil,
  }

  local x, y = (win.origin_x or 0) + self.x + f.dx, (win.origin_y or 0) + self.y + f.dy
  local said = ("%d,%d %dx%d, level %d, %d%%"):format(x, y, f.dw, f.dh, f.level, percent())

  if said ~= said_at then
    said_at = said
    print("paint: canvas at " .. said)
  end
end

local from_x, from_y, was_cx, was_cy = nil, nil, 0, 0
local pressed_at = 0

-- The document's pixel under the view's point.
local function doc_point(x, y)
  return cx + (x - view.w / 2) / scale, cy + (y - view.h / 2) / scale
end

-- A press with the brush or the eraser: a stroke on the selected pixel layer.
local function stroke_begin(x, y)
  local l = selected and doc:find(selected)

  if not l or l.kind ~= "pixels" then
    win:notice("Choose a pixel layer to paint on")
    return
  end

  local s, why = cv:stroke{
    plane = l.id, size = math.max(1, brush.size), hardness = brush.hardness / 100,
    opacity = brush.opacity / 100, colour = 0xff000000 | tonumber(brush.colour:sub(2), 16),
    erase = tool == "eraser",
  }

  if not s then
    print("paint: " .. tostring(why))
    return
  end

  stroke = { s = s, layer = l.id, name = l.name }
  s:to(doc_point(x, y))
  canvas_dirty = true
  win.dirty = true
end

local function stroke_end()
  local step = stroke.s:finish()
  local what = tool == "eraser" and "Eraser" or "Brush"

  history:push{ name = ("%s on \"%s\""):format(what, stroke.name), id = step, layer = stroke.layer }
  doc:touched(stroke.layer)
  print(("paint: %s stroke on layer %d"):format(tool, stroke.layer))
  stroke = nil
  thumbs_stale[selected] = true
  dirty = true
  say_sub()
  canvas_dirty = true
  win.dirty = true
end

function view:mouse(action, x, y)
  if not doc then return true end

  if tool ~= "move" then
    if action == "press" then
      stroke_begin(x, y)
    elseif action == "move" and stroke then
      stroke.s:to(doc_point(x, y))
      canvas_dirty = true
      win.dirty = true
    elseif action == "release" and stroke then
      stroke_end()
    end

    return true
  end

  if action == "press" then
    local now = sys.ticks()

    if now - pressed_at <= ui.double_click_ticks() then
      pressed_at = 0

      if fit then zoom_to(1, x, y) else to_fit() end

      say_sub()
      return true
    end

    pressed_at = now
    from_x, from_y, was_cx, was_cy = x, y, cx, cy
  elseif action == "move" and from_x then
    cx = was_cx - (x - from_x) / scale
    cy = was_cy - (y - from_y) / scale
    clamp()
    canvas_dirty = true
    win.dirty = true
  elseif action == "release" then
    from_x = nil
  end

  return true
end

function view:wheel(n, x, y, mods)
  if not doc or n == 0 then return true end

  if (mods or 0) & keys.CTRL ~= 0 then
    zoom_by(n > 0 and 1 or -1, x, y)
  else
    cy = cy - n * 48 / scale
    clamp()
    canvas_dirty = true
    win.dirty = true
  end

  return true
end

--------------------------------------------------------------------------
-- The layers panel.
--------------------------------------------------------------------------

local function selected_layer() return selected and doc and doc:find(selected) or nil end

local function sync_controls()
  local l = selected_layer()

  for _, c in ipairs({ blend_drop, opacity, i_blend, i_opacity, group_button, more_button }) do
    c.disabled = l == nil
  end

  if l then
    blend_drop.value, i_blend.value = l.blend, l.blend
    opacity.value = math.floor(l.opacity * 100 + 0.5)
    i_opacity.value = opacity.value
  end

  add_button.disabled = doc == nil
end

local function thumb_for(l)
  if l.kind ~= "pixels" or not cv then return nil end

  local s = thumbs[l.id]

  if not s then
    s = gfx.surface{ w = THUMB_W, h = THUMB_H }
    thumbs[l.id] = s
    thumbs_stale[l.id] = true
  end

  if thumbs_stale[l.id] then
    cv:thumb(l.id, s)
    ui.lend_picture(thumb_name(l.id), s)
    thumbs_stale[l.id] = nil
  end

  return thumb_name(l.id)
end

local layers_top = 0

local function eye(g, x, y, color, on)
  g:frame_round(x, y + 3, 14, 9, color, 4)

  if on then g:fill_round(x + 5, y + 5, 5, 5, color, 2) end
end

function layers:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)

  local head, small, caption = "heading", ui.type("small"), ui.type("caption")

  g:text(14, (HEAD_ROWS - gfx.height(head)) // 2, "Layers", theme.text, nil, head)

  if doc then
    local tiles = 0

    doc:each(function(l) if l.kind == "pixels" then tiles = tiles + (cv:tiles(l.id) or 0) end end)

    local words = ("%d · %d tiles"):format(doc:count(), tiles)

    g:text(self.w - 14 - gfx.measure(words, small), (HEAD_ROWS - gfx.height(small)) // 2, words,
           theme.text_dim, nil, small)
  end

  g:fill(0, HEAD_ROWS + LHEAD - 1, self.w, 1, theme.line_soft)
  g:fill(0, self.h - LFOOT, self.w, 1, theme.line_soft)

  if not doc then return end

  local top = HEAD_ROWS + LHEAD
  local room = self.h - top - LFOOT
  local y = top - layers_top

  for _, r in ipairs(doc:rows()) do
    local l = r.layer

    if y + ROW_H > top and y < top + room then
      local on = l.id == selected
      local ink = on and theme.text_on or theme.text
      local dim = on and theme.text_on or theme.text_dim
      local indent = r.depth * 14

      if on then g:fill(0, y, self.w - 1, ROW_H, theme.accent) end

      g:fill(0, y + ROW_H - 1, self.w - 1, 1, theme.line_soft)
      eye(g, 12, y + (ROW_H - 15) // 2, l.visible and ink or dim, l.visible)

      local tx = 34 + indent
      local ty = y + (ROW_H - THUMB_H) // 2
      local tn = thumb_for(l)

      if tn then
        g:lent(tx, ty, THUMB_W, THUMB_H, tn, THUMB_W, THUMB_H)
      else
        g:fill_round(tx, ty, THUMB_W, THUMB_H, theme.raised, 4)
        g:text(tx + (THUMB_W - gfx.measure("▾")) // 2, ty + (THUMB_H - gfx.height()) // 2, "▾", dim)
      end

      g:frame_round(tx, ty, THUMB_W, THUMB_H, theme.line_soft, 4)

      local nx = tx + THUMB_W + 10
      local mode = l.kind == "group" and (l.pass_through and "Pass" or "Group") or blend_words(l)
      local mw = gfx.measure(mode, caption)
      local room_w = self.w - nx - mw - 22
      local label = (l.clip and "↳ " or "") .. l.name .. (l.locked and " · locked" or "")

      g:text(nx, y + 6, ui.fitted(label, room_w, small), ink, nil, small)
      g:text(nx, y + 8 + gfx.height(small), ui.fitted(layer_words(l), room_w, caption), dim, nil, caption)
      g:text(self.w - 14 - mw, y + (ROW_H - gfx.height(caption)) // 2, mode, dim, nil, caption)
    end

    y = y + ROW_H
  end
end

local function row_at(y)
  if not doc then return nil end

  local top = HEAD_ROWS + LHEAD

  if y < top or y >= layers.h - LFOOT then return nil end

  local i = (y - top + layers_top) // ROW_H + 1
  local r = doc:rows()[i]

  return r and r.layer or nil
end

local function select_layer(id)
  selected = id
  sync_controls()
  win.dirty = true

  local l = selected_layer()

  if l then say_layer(l) end
end

function layers:mouse(action, x, y)
  if action ~= "press" then return true end

  local l = row_at(y)

  if not l then return true end

  if x < 32 then
    assert(doc:set(l.id, "visible", not l.visible))
    print(("paint: layer %d %s"):format(l.id, l.visible and "shown" or "hidden"))
    changed()
  else
    select_layer(l.id)
  end

  return true
end

function layers:wheel(n)
  if not doc then return true end

  local most = math.max(0, #doc:rows() * ROW_H - (self.h - HEAD_ROWS - LHEAD - LFOOT))

  layers_top = math.max(0, math.min(most, layers_top - n * ROW_H))
  win.dirty = true
  return true
end

local function set_property(key, value)
  local l = selected_layer()

  if not l then return end

  local ok, why = doc:set(l.id, key, value)

  if not ok then
    print("paint: " .. tostring(why))
    return
  end

  say_layer(l)
  sync_controls()
  changed()
  say_sub()
end

blend_drop.on_change = function(_, v) set_property("blend", v) end
i_blend.on_change = function(_, v) set_property("blend", v) end
opacity.on_change = function(_, v) set_property("opacity", v / 100) end
i_opacity.on_change = function(_, v) set_property("opacity", v / 100) end

local function add_layer()
  if not doc then return end

  local l, why = doc:add_layer{ kind = "pixels", name = ("Layer %d"):format(doc.next_id),
                                above = selected }

  if not l then
    print("paint: " .. tostring(why))
    return
  end

  local ok, pwhy = cv:plane(l.id, 4)

  if not ok then
    doc:remove(l.id)
    print("paint: " .. tostring(pwhy))
    return
  end

  print(("paint: added layer %d"):format(l.id))
  selected = l.id
  sync_controls()
  changed()
  say_sub()
end

local function group_selected()
  local l = selected_layer()

  if not l then return end

  local g = assert(doc:group{ l.id })

  print(("paint: grouped %d into %d"):format(l.id, g.id))
  selected = g.id
  sync_controls()
  changed()
  say_sub()
end

-- Up or down one place in its list; out of a group at either end.
local function move_selected(way)
  local l, list, i, group = doc:find(selected)

  if not l then return end

  local to = i + way

  if to < 1 or to > #list then
    if not group then return end

    local _, _, gi, gparent = doc:find(group.id)

    doc:move(l.id, gparent and gparent.id or nil, way > 0 and gi + 1 or gi)
    print(("paint: layer %d out of group %d"):format(l.id, group.id))
  else
    local next_ = list[to]

    if next_.children and way ~= 0 then
      doc:move(l.id, next_.id, way > 0 and 1 or #next_.children + 1)
      print(("paint: layer %d into group %d"):format(l.id, next_.id))
    else
      doc:move(l.id, group and group.id or nil, to)
      print(("paint: layer %d moved %s"):format(l.id, way > 0 and "up" or "down"))
    end
  end

  changed()
end

local function remove_selected()
  local l = selected_layer()

  if not l or l.locked then return end

  doc:remove(l.id)

  if l.kind == "pixels" then cv:delete_plane(l.id) end

  print(("paint: removed layer %d"):format(l.id))

  local rows = doc:rows()

  selected = rows[1] and rows[1].layer.id or nil
  sync_controls()
  changed()
  say_sub()
end

local function layer_items()
  local l = selected_layer()
  local none = (l == nil) or nil

  return {
    { text = "Move Up", hint = "Ctrl ]", disabled = none, on_choose = function() move_selected(1) end },
    { text = "Move Down", hint = "Ctrl [", disabled = none, on_choose = function() move_selected(-1) end },
    { text = l and l.visible and "Hide" or "Show", disabled = none,
      on_choose = function() set_property("visible", not l.visible) end },
    { text = "Clip to Layer Below", mark = l and l.clip or nil, disabled = (none or l.kind ~= "pixels") or nil,
      on_choose = function() set_property("clip", not l.clip) end },
    { text = "Pass Through", mark = l and l.pass_through or nil,
      disabled = (none or l.kind ~= "group") or nil,
      on_choose = function() set_property("pass_through", not l.pass_through) end },
    { text = "Lock", mark = l and l.locked or nil, disabled = none,
      on_choose = function() set_property("locked", not l.locked) end },
    { text = "Remove", hint = "Delete", disabled = (none or (l and l.locked)) or nil,
      on_choose = remove_selected },
  }
end

add_button.on_click = add_layer
group_button.on_click = group_selected
more_button.on_click = function(self) win:open_app_menu(self, layer_items()) end

--------------------------------------------------------------------------
-- The inspector: the selected layer.
--------------------------------------------------------------------------

function inspect:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, 1, self.h, theme.line_soft)

  local head, small = "heading", ui.type("small")
  local l = selected_layer()

  i_blend.hidden, i_opacity.hidden = l == nil, l == nil

  if not l then return end

  g:text(16, (HEAD_ROWS - gfx.height(head)) // 2, ui.fitted(l.name, self.w - 32, head), theme.text, nil, head)

  local y = HEAD_ROWS
  local rows = { { "Blend", i_blend }, { "Opacity", i_opacity } }

  g:text(16, y + 6, "Layer", theme.text_dim, nil, small)
  y = y + 30

  for _, r in ipairs(rows) do
    g:text(16, y + (32 - gfx.height(small)) // 2, r[1], theme.text_dim, nil, small)
    r[2].x, r[2].y = 100, y + (32 - r[2].h) // 2
    y = y + 38
  end

  local pct = ("%d%%"):format(math.floor(l.opacity * 100 + 0.5))

  g:text(self.w - 16 - gfx.measure(pct, small), i_opacity.y + (i_opacity.h - gfx.height(small)) // 2,
         pct, theme.text, nil, small)

  y = y + 10
  g:fill(16, y, self.w - 32, 1, theme.line_soft)
  y = y + 12
  g:text(16, y, "Info", theme.text_dim, nil, small)
  y = y + 26

  local facts = {
    { "Kind", l.kind == "group" and "Group" or "Pixels" },
    { "Shown", l.visible and "Yes" or "No" },
    { "Clipped", l.clip and "To the layer below" or "No" },
    { "Locked", l.locked and "Yes" or "No" },
  }

  if l.kind == "pixels" and cv then
    local full, uniform = cv:tiles(l.id)

    facts[#facts + 1] = { "Tiles", ("%d full, %d one colour"):format(full or 0, uniform or 0) }
  end

  if l.source then facts[#facts + 1] = { "From", base(l.source) } end

  for _, f in ipairs(facts) do
    g:text(16, y, f[1], theme.text_dim, nil, small)
    g:text(100, y, ui.fitted(f[2], self.w - 116, small), theme.text, nil, small)
    y = y + gfx.height(small) + 10
  end
end

--------------------------------------------------------------------------
-- The tools' row and the status line.
--------------------------------------------------------------------------

function tools:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, self.h - 1, self.w, 1, theme.line_soft)

  local small = ui.type("small")

  for _, o in ipairs(OPTION_WORDS) do
    local words = o[2]

    g:text(o[1].x - gfx.measure(words, small) - 8, (self.h - gfx.height(small)) // 2, words,
           tool == "move" and theme.line or theme.text_dim, nil, small)
  end
end

-- The tool chosen: its button shown pressed, and the brush's options live.
local function choose_tool(name)
  tool = name

  for i, t in ipairs(TOOLS) do tool_buttons[i].ground = t[1] == name and theme.line_soft or nil end
  for _, o in ipairs(OPTION_WORDS) do o[1].disabled = name == "move" end

  print("paint: tool " .. name)
  win.dirty = true
end

for i, t in ipairs(TOOLS) do tool_buttons[i].on_click = function() choose_tool(t[1]) end end

size_slider.on_change = function(_, v) brush.size = math.max(1, v) end
hard_slider.on_change = function(_, v) brush.hardness = v end
opacity_slider.on_change = function(_, v) brush.opacity = v end
colour_drop.on_change = function(_, v) brush.colour = v end

-- Undo and redo of the strokes: the step's name in the status line.
local function step_back(way)
  if not history or stroke then return end

  local name = way == "undo" and history:undo() or history:redo()

  if name then print(("paint: %s %s"):format(way == "undo" and "undid" or "redid", name)) end
  dirty = true
  say_sub()
end

function status:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, self.w, 1, theme.line_soft)

  if not doc then return end

  local small = ui.type("small")
  local st = cv:stats()
  local level = shown and shown.level or 0
  local parts = {
    ("%d%% · level %d of %d"):format(percent(), level, cv:levels()),
    ("tiles %d · %s"):format(st.full, files.size(st.resident)),
    ("spilled %d"):format(st.spilled),
  }
  local x = 14

  for _, p in ipairs(parts) do
    g:text(x, (self.h - gfx.height(small)) // 2, p, theme.text_dim, nil, small)
    x = x + gfx.measure(p, small) + 22
  end

  local right = path and ("Saved as " .. base(path)) or "Not saved"

  g:text(self.w - 14 - gfx.measure(right, small), (self.h - gfx.height(small)) // 2, right,
         theme.text_dim, nil, small)
end

zoom_in.on_click = function() zoom_by(1) say_sub() end
zoom_out.on_click = function() zoom_by(-1) say_sub() end
fit_tool.on_click = function() to_fit() win.dirty = true end
actual_tool.on_click = function() zoom_to(1) end

--------------------------------------------------------------------------
-- Saving and opening.
--------------------------------------------------------------------------

-- `after` runs once the document is written.
local function save_to(folder, after)
  local n, why = paintdoc.save(doc, folder, cv)

  if not n then
    print(("paint: can't save %s: %s"):format(folder, tostring(why)))
    win:notice("Couldn't save: " .. tostring(why))
    return
  end

  path, title, dirty = folder, stem(folder), false
  print(("paint: saved %s, %d layer files"):format(folder, n))
  say_sub()
  win:retitle("Kosmos Paint - " .. title)
  win.dirty = true
  if after then after() end
end

local function save_as(after)
  if not doc then return end

  local chooser = panel.save{
    start = path and dir_of(path) or "/Home/Photos",
    name = title .. ".paint",
    on_choose = function(p)
      if not p:lower():match("%.paint$") then p = p .. ".paint" end
      save_to(p, after)
    end,
  }

  if chooser then chooser:run() end
end

local function save(after)
  if not doc then return end
  if path then save_to(path, after) else save_as(after) end
end

win:ask_before_closing{
  changed = function() return doc ~= nil and dirty end,
  name = function() return title end,
  save = save,
}

local function open_one()
  local chooser = panel.open{
    start = path and dir_of(path) or "/Home/Photos",
    title = "Open",
    filter = function(n)
      return n:lower():match("%.paint$") ~= nil or is_picture(n)
    end,
    opens_folder = function(n) return n:lower():match("%.paint$") ~= nil end,
    on_choose = function(p) win:before_replacing(function() open_path(p) end) end,
  }

  if chooser then chooser:run() end
end

-- What a new layer needs once it is laid.
local function layer_added(l, from)
  selected = l.id
  print(("paint: placed %s as layer %d"):format(from, l.id))
  sync_controls()
  changed()
  say_sub()
end

local function place_one()
  if not doc then return end

  local chooser = panel.open{
    start = "/Home/Photos", title = "Place Picture",
    filter = is_picture,
    on_choose = function(p)
      local l, why = place_picture(p, selected)

      if not l then
        win:notice("Couldn't place it: " .. tostring(why))
        return
      end

      layer_added(l, p)
    end,
  }

  if chooser then chooser:run() end
end

--------------------------------------------------------------------------
-- The clipboard: the whole picture out, and a picture in as a new layer.
--------------------------------------------------------------------------

local function copy_picture()
  local s = gfx.surface{ w = doc.w, h = doc.h }
  local ok, why = cv:render(s, 0, 0, 0, doc.w, doc.h, 0, 0, true)

  if ok then ok, why = wmproto.copy_kinds{ picture = s } end
  if not ok then win:notice("Couldn't copy it: " .. tostring(why)) end

  print("paint: copied the picture, " .. (ok and "done" or tostring(why)))
end

-- A picture pasted with nothing open begins a new one its size.
local function paste_picture()
  local got, why = wmproto.paste_into("picture")

  if not got then
    if why then win:notice("Couldn't paste it: " .. tostring(why)) end
    return
  end

  local l

  if not doc then
    local d = assert(paintdoc.new{ w = got.w, h = got.h, depth = 8, profile = "sRGB" })
    local c, cwhy = canvas.open(d.w, d.h, d.depth)

    why = cwhy

    if c then
      begin(d, c)
      title, path = "Pasted Picture", nil
    end
  end

  if doc then l, why = lay(got.surface, "Pasted Picture", nil, selected) end

  use("/Kosmos/Libraries/regions.lua").free(got.region)

  if not l then
    win:notice("Couldn't paste it: " .. tostring(why))
    return
  end

  layer_added(l, "the clipboard")
  if fit then to_fit() end
end

win.pastes = "picture"

function win:edit_can(kind) return kind == "paste" or (kind == "copy" and doc ~= nil) end

function win:on_edit(kind)
  if not self:edit_can(kind) then return false end

  if kind == "copy" then copy_picture() else paste_picture() end
  return true
end

local dots = ui.dots(function()
  local none = (doc == nil) or nil

  return {
    { tile = true, text = "Open\u{2026}", line = "open", on_choose = open_one },
    { tile = true, text = "Save", line = "save", disabled = none, on_choose = function() save() end },

    { heading = true, text = "File" },
    { text = "Save As\u{2026}", line = "saveall", hint = "Ctrl Shift S", disabled = none,
      on_choose = function() save_as() end },
    { text = "Place Picture\u{2026}", line = "insert", disabled = none, on_choose = place_one },

    { heading = true, text = "Layer" },
    { text = "New Layer", line = "plus", disabled = none, on_choose = add_layer },
    { text = "Group", disabled = (none or not selected) or nil, on_choose = group_selected },

    { heading = true, text = "View" },
    { text = "Zoom", line = "zoom", value = function() return percent() .. "%" end,
      less = function() zoom_by(-1) end, more = function() zoom_by(1) end },
    { text = "Actual Size", line = "actual", hint = "Ctrl 0", disabled = none, mark = (not fit and scale == 1) or nil,
      on_choose = function() zoom_to(1) end },
    { text = "Zoom to Fit", line = "fit", hint = "Ctrl 9", disabled = none, mark = fit,
      on_choose = function() to_fit() win.dirty = true end },
    ui.shortcuts_foot(),
  }
end)

header = ui.header{ x = 0, y = 0, w = W, title = "Kosmos Paint", sub = "",
                    right = { dots }, title_bar = true }

--------------------------------------------------------------------------
-- Keys, drops, the size.
--------------------------------------------------------------------------

function win:on_key(c)
  local k, mods = keys.parts(c)

  -- Control and a letter arrive as one control character.
  if c == 19 then save() return true end                          -- Ctrl S
  if c == 15 then open_one() return true end                      -- Ctrl O
  if c == 26 then step_back("undo") return true end               -- Ctrl Z
  if c == 25 then step_back("redo") return true end               -- Ctrl Y

  if mods == keys.CTRL then
    if k == 48 then zoom_to(1) return true end                    -- 0
    if k == 57 then to_fit() win.dirty = true return true end     -- 9
    if k == 61 or k == 43 then zoom_by(1) return true end         -- +
    if k == 45 then zoom_by(-1) return true end                   -- -
    if k == 93 then move_selected(1) return true end              -- ]
    if k == 91 then move_selected(-1) return true end             -- [
  end

  if mods == keys.CTRL | keys.SHIFT and (k == 115 or k == 83) then save_as() return true end

  if mods == 0 or mods == keys.SHIFT then
    for _, t in ipairs(TOOLS) do
      if k == t[3]:byte() or k == t[3]:lower():byte() then choose_tool(t[1]) return true end
    end
  end
  if mods == 0 and k == keys.DELETE then remove_selected() return true end

  return false
end

function win:on_drop(kind, payload)
  if kind ~= "files" then return false end

  local first = payload:match("^[^\n]+")

  if not first then return false end

  win:before_replacing(function()
    open_path(first)
    sync_controls()
  end)
  return true
end

function win:on_resize(w, h)
  W, H = w, h
  header.w = W
  place()

  if fit and doc then to_fit() else clamp() end

  canvas_dirty = true
end

--------------------------------------------------------------------------
-- Together, and the first document.
--------------------------------------------------------------------------

win:add(view)
win:add(tools)
win:add(layers)
win:add(inspect)
win:add(status)
win:add(header)
place()

if name then
  local p = files.abs(name)

  if open_path(p) and extra then
    local l, why = place_picture(files.abs(extra), selected)

    if l then
      if extra_blend then
        local ok, why2 = doc:set(l.id, "blend", extra_blend)

        if not ok then print("paint: " .. tostring(why2)) end
      end

      selected = l.id
      print(("paint: placed %s as layer %d"):format(extra, l.id))
      say_layer(l)
      changed()
      say_sub()
    else
      print(("paint: can't place %s: %s"):format(extra, tostring(why)))
    end
  end
end

if doc and save_as_path then save_to(files.abs(save_as_path)) end

say_sub()
sync_controls()
choose_tool("move")
win:focus_on(view)
win:run()
