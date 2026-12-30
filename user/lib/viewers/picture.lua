-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/picture: a picture, for `preview.lua`: fitted, zoomed and moved.

local ui = use("/Kosmos/Libraries/ui.lua")
local picturezoom = use("/Kosmos/Libraries/picturezoom.lua")
local pictures = use("/Kosmos/Libraries/pictures.lua")

-- The longest side a drawing is drawn at. Past it, it is stretched.
local MOST = 2048

local viewer = {}

function viewer.open(view, path)
  local surface = ui.picture(path)

  if not surface then return nil, "it would not open" end

  local w, h = surface:size()
  local z = picturezoom.new(function() return view.w, view.h end)
  -- A drawing has no size in pixels to say.
  local o = { facts = { not pictures.is_drawing(path) and ("%d \u{d7} %d"):format(w, h) or nil } }

  z:set(w, h)
  z.clear = not path:lower():match("%.jpe?g$")

  -- A drawing is drawn again at the size it is shown.
  local function redrawn(g)
    local scale = math.min(z.scale, MOST / math.max(z.iw, z.ih))
    local dw, dh = math.max(1, math.floor(z.iw * scale + 0.5)), math.max(1, math.floor(z.ih * scale + 0.5))

    z:draw(g, pictures.drawn(path, dw, dh), nil,
           { iw = dw, ih = dh, scale = scale == z.scale and 1 or z.scale / scale,
             cx = z.cx * dw / z.iw, cy = z.cy * dh / z.ih })
  end

  function o:zoom() return z.scale, z.fit end
  function o:zoom_to(scale, x, y) if scale then z:to(scale, x, y) else z:to_fit() end end
  function o:resized() z:settle() end

  function o:mouse(action, x, y)
    if action == "press" then return z:press(x, y) end
    if action == "move" then z:drag(x, y) else z:release() end
    return true
  end

  function o:wheel(turns)
    if not z:pannable() then return false end
    z:pan(0, turns * 60)
    return true
  end

  function o:draw(g)
    if pictures.is_drawing(path) then redrawn(g) else z:draw(g, path) end
  end
  function o:close() end

  return o
end

return viewer
