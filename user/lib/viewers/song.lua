-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/song: a song playing, with its cover and its names, for
-- `preview.lua`. `media.lua` plays it, as Music does.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local media = use("/Kosmos/Libraries/media.lua")
local controls = use("/Kosmos/Libraries/playcontrols.lua")
local theme = ui.theme

local viewer = {}

function viewer.open(view, path, _, place)
  local song, why = media.open(path)

  if not song then return nil, "it would not play: " .. tostring(why) end

  local tags, cover = media.tags(path) or {}, media.cover(path)
  local seconds = song.info.seconds or 0
  local name = tostring(path):match("([^/]+)$") or tostring(path)
  local o = { facts = { controls.clock(seconds) } }

  if place then song:seek(place) end
  song:play()

  function o:player()
    return { on = song.playing, at = song:position(), total = seconds,
             play = function() song:play() end, pause = function() song:pause() end,
             seek = function(t) song:seek(t) end }
  end

  function o:place() return song:position() end

  -- True while it plays. At its end it goes back to the start, paused.
  function o:tick()
    song:tick()

    if song.error then
      print(("preview: %s stopped: %s"):format(tostring(path), tostring(song.error)))
      song.playing = false
    elseif song:finished() then
      song:pause()
      song:seek(0)
    end

    return song.playing
  end

  local function layout()
    local w, h = view.w, view.h
    local side = math.max(96, math.min(220, h - 80, (w - 80) // 2))
    local x = math.max(24, (w - side - 26 - math.min(360, w - side - 90)) // 2)
    local tx = x + side + 26
    local tw = math.max(120, math.min(360, w - tx - 24))
    local y = (h - side) // 2

    return { side = side, x = x, y = y, tx = tx, tw = tw,
             controls = controls.at(tx, y + side // 2 + 6, tw) }
  end

  function o:controls() return layout().controls end

  function o:draw(g)
    local at = layout()

    if cover then
      g:picture(at.x, at.y, at.side, at.side, cover)
    else
      g:fill_round(at.x, at.y, at.side, at.side, theme.raised, theme.radius.card)
      files.icon(g, at.x + (at.side - 96) // 2, at.y + (at.side - 96) // 2,
                 { name = name, kind = "file", attrs = view.attrs or {} }, path, 96)
    end

    local who = tags.artist or "Unknown artist"

    if tags.album then who = who .. " \u{b7} " .. tags.album end

    g:text(at.tx, at.y + at.side // 2 - 2 * gfx.font.h - 8, ui.fitted(tags.title or name, at.tw),
           theme.text, nil, "heading")
    g:text(at.tx, at.y + at.side // 2 - gfx.font.h - 6, ui.fitted(who, at.tw), theme.text_dim)
    controls.draw(g, at.controls, self:player())
  end

  function o:close() song:close() end

  return o
end

return viewer
