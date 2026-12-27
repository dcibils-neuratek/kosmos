-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A file, shown: the view Quick Look puts in its panel.
--
--   local preview = use("/Kosmos/Libraries/preview.lua")
--   local p = preview.new{ x = 0, y = 0, w = 600, h = 400 }
--   p:show("/Home/Photos/harbour.jpg", attrs)      -- the entry's attributes
--   p.facts        "JPEG picture · 2.4 MB · 4032 × 3024"
--   p.brief        the same without its size on the disk
--   p.details      { "JPEG picture", "4032 × 3024" }, the same in pieces
--   p.wrong        why it would not open, when only its facts are shown
--   p.opener       "Photo", the application that opens it, or nil
--   p:place()      -- the page or the second it is at, for `show`'s third
--   p:zoom_by(1)   -- and zoom_to(1), zoom_to(nil) for the whole of it
--   p:release()    -- what it shows given back
--
-- `formats.lua` says what kind a file is, and `viewers/` has a file for each
-- kind it can show (`docs/preview.md`). Anything else is its icon, large,
-- and what is known about it.
--
-- A viewer has `open(view, path, named, place)`, which answers nil and why,
-- or an object: `facts`, `draw(g)` and `close()`, and where they apply
-- `wheel(n)`, `scroll(by)`, `mouse(action, x, y)`, `resized()`, `tick()`,
-- `place()`, `page_shown()`, `zoom()`, `zoom_to(scale, x, y)`, `player()`
-- and `controls()`. `named` begins the names of the surfaces it lends.
--
-- A song or a film plays as soon as it is shown - or waits for its play
-- button in a view made with `waits` - and stops when another file is shown
-- or the view is released. `p:feeder()` is a view for the window,
-- added before the first `show`, that keeps it playing.

local ui       = use("/Kosmos/Libraries/ui.lua")
local files    = use("/Kosmos/Libraries/files.lua")
local types    = use("/Kosmos/Libraries/filetypes.lua")
local formats  = use("/Kosmos/Libraries/formats.lua")
local photos   = use("/Kosmos/Libraries/photos.lua")
local clock    = use("/Kosmos/Libraries/clock.lua")
local keys     = use("/Kosmos/Libraries/keys.lua")
local controls = use("/Kosmos/Libraries/playcontrols.lua")

local theme = ui.theme

local preview = {}

-- Each viewer, read when the first file of its kind is shown.
local function text() return use("/Kosmos/Libraries/viewers/text.lua") end

local VIEWERS = {
  picture = function() return use("/Kosmos/Libraries/viewers/picture.lua") end,
  pdf     = function() return use("/Kosmos/Libraries/viewers/pdf.lua") end,
  song    = function() return use("/Kosmos/Libraries/viewers/song.lua") end,
  film    = function() return use("/Kosmos/Libraries/viewers/film.lua") end,
  word    = function() return use("/Kosmos/Libraries/viewers/word.lua") end,
  archive = function() return use("/Kosmos/Libraries/viewers/archive.lua") end,
  markdown = text, text = text, code = text,
}

-- Whether a kind of file is shown here, by its viewer.
function preview.shows(kind) return VIEWERS[kind] ~= nil end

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

preview.modified = modified

function preview.new(spec)
  local v = ui.view(spec)
  local open = nil              -- what a viewer opened
  local laid_w, laid_h          -- the size it was opened or laid out at

  views = views + 1
  v.path, v.attrs, v.facts, v.opener = nil, nil, "", nil
  v.brief = ""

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

  -- Where it is: a PDF's page, a song's or a film's second. Nil for the rest.
  function v:place() return open and open.place and open:place() or nil end

  -- With Control it zooms about the pointer, else it scrolls.
  function v:wheel(n, x, y, mods)
    if (mods or 0) & keys.CTRL ~= 0 and self:can_zoom() then
      self:zoom_by(n > 0 and 1 or -1, x, y)
      return true
    end

    return open ~= nil and open.wheel ~= nil and open:wheel(n)
  end

  -- Moved up or down by `by` pixels. False when it does not scroll.
  function v:scroll(by) return open ~= nil and open.scroll ~= nil and open:scroll(by) end

  -- The clipboard, for words: Copy and Select All.
  function v:edit(kind) return open ~= nil and open.edit ~= nil and open:edit(kind) end

  function v:can_edit(kind)
    return open ~= nil and open.can_edit ~= nil and open:can_edit(kind)
  end

  -- Finding words. `matches` answers which is current, how many there are,
  -- whether the whole file has been looked through, and whether it has words.
  function v:can_find() return open ~= nil and open.find ~= nil end
  function v:find(needle) if self:can_find() then open:find(needle) end end
  function v:step_match(by) if self:can_find() then open:step_match(by) end end

  function v:matches()
    if self:can_find() then return open:matches() end
    return 0, 0, true
  end

  -- Whether it is still looking, and wants ticks.
  function v:busy() return open ~= nil and open.busy ~= nil and open:busy() end

  function v:can_zoom() return open ~= nil and open.zoom_to ~= nil end

  -- The scale, and whether that is the whole of it fitted. Nil without zoom.
  function v:zoom()
    if self:can_zoom() then return open:zoom() end
  end

  -- `scale`, or nil to fit; `x`, `y` is the point that stays where it is.
  function v:zoom_to(scale, x, y)
    if self:can_zoom() then open:zoom_to(scale, x, y) end
  end

  function v:zoom_by(way, x, y)
    if self:can_zoom() then open:zoom_to(photos.zoom_step((open:zoom()), way), x, y) end
  end

  -- Plays, or pauses. False when it has no sound.
  function v:play_or_pause()
    local p = playing_now()

    if not p then return false end

    if p.on then p.pause() else p.play() end
    print(("preview: %s %s"):format(p.on and "paused" or "playing", tostring(self.path)))
    if self.on_sound then self.on_sound(not p.on) end
    return true
  end

  --
  -- A view of no size for the window, which feeds what plays and quickens
  -- the window's clock while it does. `on_tick`, when set, is called at each
  -- of the window's ticks, and `hurry` keeps the clock quick for it.
  --
  function v:feeder()
    local f = ui.view{ x = 0, y = 0, w = 0, h = 0 }
    local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
    local slow, quick = nil, false

    function f:pace(on)
      local _, _, win = self:in_window()

      on = on or self.hurry or false
      if not win or on == quick then return end

      if on then slow = win.tick_every end
      win.poll_wait_ticks = on and 1 or nil
      win.tick_every = on and hz // 250 or slow
      quick = on
    end

    function f:tick()
      v:tick()
      if self.on_tick then self.on_tick() end
      self:pace(v:sounding() or v:busy())
    end

    v.on_sound = function(on) f:pace(on) end
    return f
  end

  function v:mouse(action, x, y)
    local p = playing_now()

    if open and open.mouse then return open:mouse(action, x, y) end
    if action ~= "press" or not p then return false end

    local did = controls.press(open:controls(), p, x, y)

    if did == "play" or did == "pause" then
      print(("preview: %s %s"):format(p.on and "paused" or "playing", tostring(self.path)))
      if self.on_sound then self.on_sound(not p.on) end
    end

    return did ~= nil
  end

  -- Shows a file. True when it was shown as itself, false when as its icon
  -- and its facts. `place` is where to begin, as `place()` says it.
  function v:show(path, attrs, place)
    attrs = attrs or (fs.getattr(path) or {})
    self:release()
    self.path, self.attrs = path, attrs

    local opener = types.opener(path, attrs)

    self.opener = opener and types.app_name(opener) or nil
    self.kind = preview.kind(path, attrs)

    local said = { self.kind ~= "facts" and formats.words(path) or types.describe(path, attrs) }

    laid_w, laid_h = self.w, self.h

    if self.kind ~= "facts" then
      local why

      self.wrong = nil

      open, why = VIEWERS[self.kind]().open(self, path, named, place)

      if open then
        for _, fact in ipairs(open.facts) do said[#said + 1] = fact end
      else
        self.kind, self.wrong, said[#said + 1] = "facts", why, why
      end
    end

    self.details = table.move(said, 1, #said, 1, {})
    self.brief = table.concat(said, " · ")

    if attrs.kind ~= "directory" and attrs.size then
      table.insert(said, 2, files.size(attrs.size))
    end

    self.facts = table.concat(said, " · ")
    if self.on_sound then self.on_sound(self:sounding()) end
    return self.kind ~= "facts"
  end

  function v:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)

    if open then
      if (self.w ~= laid_w or self.h ~= laid_h) and open.resized then open:resized() end
      laid_w, laid_h = self.w, self.h
      open:draw(g)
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
