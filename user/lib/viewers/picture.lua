-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/picture: a picture, for `preview.lua`. The kit's `ui.image` reads
-- and draws it, fitted and never enlarged.

local ui = use("/Kosmos/Libraries/ui.lua")

local viewer = {}

function viewer.open(view, path)
  local image = ui.image{ x = 0, y = 0, w = view.w, h = view.h, contain = true, centre = true,
                          ground = ui.theme.window, follow = { "left", "right", "top", "bottom" } }

  if not image:set(path) then return nil end

  view:add(image)

  local o = { facts = { ("%d x %d"):format(image.image_w, image.image_h) } }

  function o:close()
    view:remove(image)
    if image.release then image:release() end
  end

  return o
end

return viewer
