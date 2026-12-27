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
  if not view.waits then song:play() end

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

  -- The cover beside the names; over them where the view is narrow.
  local function layout()
    local w, h = view.w, view.h

    if w < 420 then
      local tw = math.min(w - 32, 300)
      local side = math.max(64, math.min(tw, h - 130))
      local x, y = (w - tw) // 2, math.max(8, (h - side - 104) // 2)
      local names = y + side + 14

      return { side = side, x = (w - side) // 2, y = y, tx = x, tw = tw, names = names,
               controls = controls.at(x, names + 2 * gfx.font.h + 14, tw) }
    end

    local side = math.max(96, math.min(220, h - 80, (w - 80) // 2))
    local x = math.max(24, (w - side - 26 - math.min(360, w - side - 90)) // 2)
    local tx = x + side + 26
    local tw = math.max(120, math.min(360, w - tx - 24))
    local y = (h - side) // 2

    return { side = side, x = x, y = y, tx = tx, tw = tw, names = y + side // 2 - 2 * gfx.font.h - 8,
             controls = controls.at(tx, y + side // 2 + 6, tw) }
  end

  function o:controls() return layout().controls end

  function o:draw(g)
    local at = layout()

    if cover then
      g:picture(at.x, at.y, at.side, at.side, cover)
    else
      g:fill_round(at.x, at.y, at.side, at.side, theme.raised, theme.radius.card)
      local icon = math.min(96, at.side)

      files.icon(g, at.x + (at.side - icon) // 2, at.y + (at.side - icon) // 2,
                 { name = name, kind = "file", attrs = view.attrs or {} }, path, icon)
    end

    local who = tags.artist or "Unknown artist"

    if tags.album then who = who .. " \u{b7} " .. tags.album end

    g:text(at.tx, at.names, ui.fitted(tags.title or name, at.tw),
           theme.text, nil, "heading")
    g:text(at.tx, at.names + gfx.font.h + 2, ui.fitted(who, at.tw), theme.text_dim)
    controls.draw(g, at.controls, self:player())
  end

  function o:close() song:close() end

  return o
end

return viewer
