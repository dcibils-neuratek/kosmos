-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/picture: a picture, for `preview.lua`: fitted, zoomed and moved.

local ui = use("/Kosmos/Libraries/ui.lua")
local picturezoom = use("/Kosmos/Libraries/picturezoom.lua")

local viewer = {}

function viewer.open(view, path)
  local surface = ui.picture(path)

  if not surface then return nil, "it would not open" end

  local w, h = surface:size()
  local z = picturezoom.new(function() return view.w, view.h end)
  local o = { facts = { ("%d \u{d7} %d"):format(w, h) } }

  z:set(w, h)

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

  function o:draw(g) z:draw(g, path) end
  function o:close() end

  return o
end

return viewer
