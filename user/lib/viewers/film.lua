-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/film: a film playing above its controls, for `preview.lua`.
--
-- `media.lua` hands it to `video.lua`, as the Video Player opens one. Each
-- tick draws a frame into a surface that is lent to the painter by name.

local ui = use("/Kosmos/Libraries/ui.lua")
local media = use("/Kosmos/Libraries/media.lua")
local controls = use("/Kosmos/Libraries/playcontrols.lua")

local BELOW = 50                -- the controls' height

local viewer = {}

function viewer.open(view, path, named, place)
  local film, why = media.open(path)

  if not film then return nil, "it would not play: " .. tostring(why) end

  local surface, x, y, w, h

  named = named .. "film"

  -- A surface of the size the film fits the view at. Nil and why without one.
  local function lay()
    local fx, fy, fw, fh = film:fit(view.w - 48, view.h - BELOW - 24)

    if fw <= 0 or fh <= 0 then return nil, "it has no picture" end

    local ok, made = pcall(gfx.surface, { w = fw, h = fh })

    if not ok or not made then return nil, "no memory for its picture" end

    made:fill(0, 0, fw, fh, 0xff000000)
    ui.lend_picture(named, made)
    if surface then surface:free() end

    surface, x, y, w, h = made, 24 + fx, 12 + fy, fw, fh
    return true
  end

  local laid, wrong = lay()

  if not laid then
    film:close()
    return nil, "it would not play: " .. wrong
  end

  if view.waits then
    film:seek(place or 0)
    film:draw(surface, film:position(), 0, 0, w, h)
  else
    film:play(place or 0)
  end

  local seconds = film.duration or 0
  local o = { facts = { ("%d \u{d7} %d"):format(film.width or 0, film.height or 0),
                        controls.clock(seconds) } }

  function o:player()
    return { on = film:playing(), at = film:position(), total = seconds,
             play = function() film:play() end, pause = function() film:pause() end,
             seek = function(t) film:seek(t) end }
  end

  function o:place() return film:position() end

  function o:resized()
    if lay() then film:draw(surface, film:position(), 0, 0, w, h) end
  end

  -- True while it plays. At its end it goes back to the start, paused.
  function o:tick()
    if not film:playing() then return false end

    film:tick()

    local at = film:position()

    if seconds > 0 and at >= seconds then
      film:pause()
      film:seek(0)
      return false
    end

    film:draw(surface, at, 0, 0, w, h)
    return true
  end

  function o:controls() return controls.at(24, view.h - BELOW + 6, view.w - 48) end

  function o:draw(g)
    g:fill_round(x - 1, y - 1, w + 2, h + 2, 0xff000000, 4)
    g:lent(x, y, w, h, named, w, h)
    controls.draw(g, self:controls(), self:player())
  end

  function o:close()
    film:close()
    ui.lend_picture(named, nil)
    surface:free()
  end

  return o
end

return viewer
