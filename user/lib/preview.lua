-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A file, shown: the view Quick Look puts in its panel.
--
--   local preview = use("/Kosmos/Libraries/preview.lua")
--   local p = preview.new{ x = 0, y = 0, w = 600, h = 400 }
--   p:show("/Home/Photos/harbour.jpg", attrs)      -- the entry's attributes
--   p.facts        "JPEG picture · 2.4 MB · 4032 x 3024"
--   p.opener       "Photo", the application that opens it, or nil
--   p:release()    -- what it shows given back
--
-- `formats.lua` says what kind a file is, and `viewers/` has a file for each
-- kind it can show (`docs/preview.md`). Anything else is its icon, large,
-- and what is known about it.
--
-- A viewer has `open(view, path, named)`, which answers nil and why, or an
-- object: `facts`, `draw(g)` and `close()`, and where they apply `wheel(n)`,
-- `tick()`, `page_shown()`, `player()` and `controls()`. `named` begins the
-- names of the surfaces it lends.
--
-- A song or a film plays as soon as it is shown, and stops when another
-- file is or the view is released. Whoever holds the view calls `p:tick()`
-- often while `p:sounding()`.

local ui       = use("/Kosmos/Libraries/ui.lua")
local files    = use("/Kosmos/Libraries/files.lua")
local types    = use("/Kosmos/Libraries/filetypes.lua")
local formats  = use("/Kosmos/Libraries/formats.lua")
local clock    = use("/Kosmos/Libraries/clock.lua")
local controls = use("/Kosmos/Libraries/playcontrols.lua")

local theme = ui.theme

local preview = {}

-- Each viewer, read when the first file of its kind is shown.
local VIEWERS = {
  picture = function() return use("/Kosmos/Libraries/viewers/picture.lua") end,
  pdf     = function() return use("/Kosmos/Libraries/viewers/pdf.lua") end,
  song    = function() return use("/Kosmos/Libraries/viewers/song.lua") end,
  film    = function() return use("/Kosmos/Libraries/viewers/film.lua") end,
}

local views = 0                 -- how many were made, for the lent names

-- What a file shows as here: a kind with a viewer, or "facts".
function preview.kind(path, attrs)
  local kind = formats.kind(path, attrs)

  return VIEWERS[kind] and kind or "facts"
end

local function name_of(path)
  return tostring(path):match("([^/]+)$") or tostring(path)
end

local function folder_of(path)
  local dir = tostring(path):match("^(.*)/[^/]+$")
  return (dir == nil or dir == "") and "/" or dir
end

-- When it was last changed, in words, or nil when the disk does not say.
local function modified(attrs)
  local m = attrs and attrs.modified

  if math.type(m) ~= "integer" or m <= 0 then return nil end
  return clock.long_string(clock.at(m, clock.offset()))
end

function preview.new(spec)
  local v = ui.view(spec)
  local open = nil              -- what a viewer opened

  views = views + 1
  v.path, v.attrs, v.facts, v.opener = nil, nil, "", nil

  local named = "preview" .. views .. ":page"

  function v:release()
    if open then open:close() end
    open = nil
  end

  -- What plays, or nil when what is shown has no sound.
  local function playing_now() return open and open.player and open:player() or nil end

  -- Seconds heard or seen of what is shown, or nil.
  function v:song_position()
    local p = playing_now()

    return p and p.at or nil
  end

  -- Whether something is playing and wants feeding.
  function v:sounding()
    local p = playing_now()

    return p ~= nil and p.on
  end

  -- Feeding it: true while it plays.
  function v:tick() return open ~= nil and open.tick ~= nil and open:tick() end

  -- The page at the top and how many there are, or nil without pages.
  function v:page_shown()
    if open and open.page_shown then return open:page_shown() end
  end

  function v:wheel(n) return open ~= nil and open.wheel ~= nil and open:wheel(n) end

  function v:mouse(action, x, y)
    local p = playing_now()

    if action ~= "press" or not p then return false end

    local did = controls.press(open:controls(), p, x, y)

    if did == "play" or did == "pause" then
      print(("preview: %s %s"):format(p.on and "paused" or "playing", tostring(self.path)))
      if self.on_sound then self.on_sound(not p.on) end
    end

    return did ~= nil
  end

  -- Shows a file. True when it was shown as itself, false when as its icon
  -- and its facts.
  function v:show(path, attrs)
    attrs = attrs or (fs.getattr(path) or {})
    self:release()
    self.path, self.attrs = path, attrs

    local opener = types.opener(path, attrs)

    self.opener = opener and types.app_name(opener) or nil
    self.kind = preview.kind(path, attrs)

    local said = { types.describe(path, attrs) }

    if attrs.kind ~= "directory" and attrs.size then
      said[#said + 1] = files.size(attrs.size)
    end

    if self.kind ~= "facts" then
      local why

      open, why = VIEWERS[self.kind]().open(self, path, named)

      if open then
        for _, fact in ipairs(open.facts) do said[#said + 1] = fact end
      else
        self.kind, said[#said + 1] = "facts", why
      end
    end

    self.facts = table.concat(said, " · ")
    if self.on_sound then self.on_sound(self:sounding()) end
    return self.kind ~= "facts"
  end

  function v:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)

    if open then
      if open.draw then open:draw(g) end
      return
    end

    if not self.path then return end

    -- Anything it cannot show: the icon, large, and what is known.
    local size = 128
    local x = (self.w - size) // 2
    local y = math.max(12, self.h // 2 - size - 10)
    local attrs = self.attrs or {}

    files.icon(g, x, y, { name = name_of(self.path), kind = attrs.kind, attrs = attrs },
               self.path, size)

    local rows = { { "Kind", types.describe(self.path, attrs) } }

    if attrs.kind ~= "directory" and attrs.size then
      rows[#rows + 1] = { "Size", files.size(attrs.size) }
    end

    if modified(attrs) then rows[#rows + 1] = { "Modified", modified(attrs) } end
    rows[#rows + 1] = { "Where", folder_of(self.path) }

    local ty = y + size + 18
    local mid = self.w // 2

    for _, r in ipairs(rows) do
      g:text(mid - 8 - gfx.measure(r[1]), ty, r[1], theme.text_dim)
      g:text(mid + 8, ty, ui.fitted(r[2], self.w - mid - 24), theme.text)
      ty = ty + gfx.font.h + 6
    end
  end

  return v
end

return preview
