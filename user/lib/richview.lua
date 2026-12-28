-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Styled text to write in, for a window that draws its own pixels: one page
-- as wide as its place and as long as its text. The typing is `textedit`'s,
-- the page `pageset`'s and the drawing `pagedraw`'s, as in Write. Mail's
-- composer is written in it (`docs/mailrework.md` R8).
--
--   local richview = use("/Kosmos/Libraries/richview.lua")
--   local v = richview.new(ui, { body = body, styles = styles, by_name = by_name,
--                                ground = theme.window, on_change = fn })
--   v.w, v.h = 640, 400
--   v:draw(surface, x, y)                  or v:render(), its own surface
--
--   v:key(c)  v:edit(kind)  v:wheel(n)     true when they did something
--   v:mouse(action, x, y)                  in the view's own pixels
--   v:body()  v:set(body)                  a `richtext` body; `set` forgets undo
--   v:put(body, para)                      the body changed as one step to undo,
--                                          the caret kept in or after `para`
--   v:look()                               { bold, italic, underline, list, quote, link }
--   v:toggle(what)                         "bold", "italic", "underline", "list" or "quote"
--   v:words()                              the link or words at the caret: two
--                                          places and the address, or nil
--   v:link(a, b, address)                  a link from `a` to `b`; false takes it off
--   v:picture(name, w, h)                  a picture after the caret's paragraph,
--                                          `w` by `h` pixels; `o.pictures(name)`
--                                          gives its surface
--   v:shown()                              the names of the pictures in it, in order
--   v:restyle(styles, by_name)             other styles, for a new look
--
-- Spelling is as `docview` has it: `speller`, `spell_skip(n, body)`,
-- `v:misspelled(x, y)`, `v:correct(found, word)`, `v:respell()`, `v.waves`.

local richview = {}

local richtext = use("/Kosmos/Libraries/richtext.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")
local pageset = use("/Kosmos/Libraries/pageset.lua")
local pagedraw = use("/Kosmos/Libraries/pagedraw.lua")
local textedit = use("/Kosmos/Libraries/textedit.lua")
local faces = use("/Kosmos/Libraries/faces.lua")
local keys = use("/Kosmos/Libraries/keys.lua")

-- Points to pixels: 96 to the inch on a screen, 72 points to it.
local SCALE = 4 / 3
local PT_TO_MM = 25.4 / 72

-- One measure and one set of rasters for every view in the program.
local measure

local V = {}
V.__index = V

function richview.new(ui, o)
  if not measure then
    measure = faces.measure(faces.catalogue(gfx.typefaces()), gfx.typeface)
  end

  local v = setmetatable({
    ui = ui, x = 0, y = 0, w = o.w or 400, h = o.h or 300, ground = o.ground,
    speller = o.speller, spell_skip = o.spell_skip, on_change = o.on_change,
    inset_x = o.inset_x or 18, inset_y = o.inset_y or 10,
    drawer = pagedraw.new(measure, o.pictures),
    scroll = 0, focused = false, version = 0, waves = {}, cache = nil,
    spelt = setmetatable({}, { __mode = "k" }),
  }, V)

  v.doc = {
    format = writedoc.FORMAT, version = writedoc.VERSION,
    header = { on = false, from_top_mm = 9, text = "" },
    footer = { on = false, from_bottom_mm = 6, middle = "" },
    facing = false, hyphenation = false, ligatures = true, language = "en-us",
    styles = o.styles, body = o.body, comments = {},
  }

  v:restyle(o.styles, o.by_name)
  return v
end

--------------------------------------------------------------------------
-- The body, and what is typed into it.
--------------------------------------------------------------------------

function V:begin()
  local function changed()
    self:touched()
    self.typed_at = self.ed.caret
    if self.on_change then self.on_change() end
  end

  local function moved()
    self.version = self.version + 1
    self.follow = true
  end

  self.ed = textedit.new{
    doc = self.doc, by_name = self.by_name, measure = measure, body_style = writedoc.BODY,
    set = function() return self:page_set() end,
    on = { edited = changed, undone = changed, moved = moved, looked = moved, all = moved },
  }
end

-- The page has to be set again, with the caret in view.
function V:touched()
  self.set_now = nil
  self.version = self.version + 1
  self.follow = true
end

function V:restyle(styles, by_name)
  self.doc.styles, self.by_name = styles, by_name
  self.cache = nil
  self:begin()
  self:touched()
end

function V:body() return self.doc.body end

function V:set(body)
  self.doc.body = body
  self.scroll = 0
  self:begin()
  self:touched()
end

function V:put(body, para)
  local ed = self.ed
  local caret = ed.caret
  local n = caret.para

  if n >= para then n = math.max(1, n + #body - #self.doc.body) end
  n = math.min(n, #body)
  ed:edited(body, { para = n, at = math.min(caret.at, #richtext.plain(body[n]) + 1) }, "put")
end

function V:key(c)
  local k, mods = keys.parts(c)

  if mods == 0 and (k == keys.PAGEUP or k == keys.PAGEDOWN) then
    self:scroll_by(k == keys.PAGEUP and -(self.h - 30) or self.h - 30)
    return true
  end

  return self.ed:key(c)
end

function V:edit(kind) return self.ed:edit(kind) end

--------------------------------------------------------------------------
-- Looks and links.
--------------------------------------------------------------------------

function V:look()
  local ed = self.ed
  local look, layout, style = ed:look()
  local link = richtext.link_at(self.doc.body, ed.caret)

  return { bold = (faces.WEIGHT[look.weight] or 400) >= 600, italic = look.italic, underline = look.underline,
           list = layout.list ~= "none", quote = style == "Quote", link = link and link.link }
end

function V:toggle(what)
  local ed, now = self.ed, self:look()

  if what == "bold" then ed:format{ weight = now.bold and "Regular" or "Bold" }
  elseif what == "italic" then ed:format{ italic = not now.italic }
  elseif what == "underline" then ed:format{ underline = not now.underline }
  elseif what == "list" then ed:arrange{ list = now.list and "none" or "bullet" }
  elseif what == "quote" then ed:restyle(now.quote and writedoc.BODY or "Quote") end
end

function V:words()
  local ed = self.ed
  local a, b = ed:range()

  if ed:selected() then
    if richtext.before(b, a) then a, b = b, a end
    local there = richtext.link_at(self.doc.body, b)
    return a, b, there and there.link
  end

  local there = richtext.link_at(self.doc.body, a)

  if there then return there.a, there.b, there.link end

  local text = ed:text_at(a)
  local from, to = a.at, a.at

  while from > 1 and not text:sub(from - 1, from - 1):match("%s") do from = from - 1 end
  while to <= #text and not text:sub(to, to):match("%s") do to = to + 1 end

  if from == to then return nil end

  return { para = a.para, at = from }, { para = a.para, at = to }
end

function V:link(a, b, address)
  self.ed.anchor = nil
  self.ed:edited(richtext.format(self.doc.body, a, b, { link = address }, self.by_name), b, "link")
end

--------------------------------------------------------------------------
-- Pictures.
--------------------------------------------------------------------------

-- In place of the caret's paragraph when that is empty, no wider than the
-- column, and with a paragraph after it to go on typing in.
function V:picture(name, w, h)
  local ed, body = self.ed, {}
  local column = math.max(40, self.w - 2 * self.inset_x)
  local mm = 25.4 / 96
  local scale = math.min(1, column / w)

  for i, p in ipairs(self.doc.body) do body[i] = p end

  local n = ed.caret.para
  local here = body[n]
  local empty = not richtext.solid(here) and richtext.plain(here) == ""
  local put = richtext.paragraph({ style = writedoc.BODY,
                                   picture = { name = name, width_mm = math.max(1, w * scale * mm),
                                               height_mm = math.max(1, h * scale * mm) } },
                                 self.by_name, writedoc.BODY)

  if empty then body[n] = put
  else
    n = n + 1
    table.insert(body, n, put)
  end

  if not body[n + 1] or richtext.solid(body[n + 1]) or body[n + 1].style ~= writedoc.BODY then
    table.insert(body, n + 1, richtext.paragraph({ style = writedoc.BODY, runs = {} }, self.by_name, writedoc.BODY))
  end

  ed.anchor = nil
  ed:edited(body, { para = n + 1, at = 1 }, "picture")
end

function V:shown()
  local out = {}

  for _, p in ipairs(self.doc.body) do
    if p.picture then out[#out + 1] = p.picture.name end
  end

  return out
end

--------------------------------------------------------------------------
-- The page.
--------------------------------------------------------------------------

function V:page_set()
  if self.set_now and self.set_w == self.w then return self.set_now end

  local doc = self.doc
  local side = self.inset_x / SCALE * PT_TO_MM

  if self.set_w ~= self.w then self.cache = nil end

  doc.paper = { name = "Custom", width_mm = math.max(60, self.w / SCALE * PT_TO_MM), height_mm = 297,
                landscape = false }
  doc.margins_mm = { top = self.inset_y / SCALE * PT_TO_MM, bottom = 4, left = side, right = side }
  self.cache = self.cache or {}
  self.set_now = pageset.set(doc, measure, self.cache, { endless = true })
  self.set_w = self.w
  return self.set_now
end

function V:tall() return math.floor(self:page_set().pages[1].height_pt * SCALE + 0.5) end

function V:scroll_by(n)
  self.scroll = math.max(0, math.min(self.scroll + n, self:tall() - self.h))
  self.version = self.version + 1
end

function V:wheel(n)
  self:scroll_by(-n * 40)
  return true
end

-- The caret's box on the page, in pixels from the page's top.
function V:caret_box()
  local here = pageset.locate(self:page_set(), measure, self.ed.caret)

  if not here then return nil end

  return math.floor(here.x_pt * SCALE + 0.5), math.floor((here.baseline_pt - here.ascent_pt) * SCALE + 0.5),
         math.max(8, math.floor(here.height_pt * SCALE + 0.5))
end

function V:place_at(x, y)
  return pageset.hit(self:page_set(), measure, 1, x / SCALE, (y + self.scroll) / SCALE)
end

-- A press places the caret, a second in the same spot takes the word and a
-- third the paragraph; moving with the button held selects.
function V:mouse(action, x, y)
  local place = self:place_at(x, y)

  if not place then return false end

  if action == "press" then
    local now, last = sys.ticks(), self.last_press
    local near = last and now - last.at <= self.ui.double_click_ticks()
                 and math.abs(x - last.x) < 5 and math.abs(y - last.y) < 5

    self.last_press = { at = now, x = x, y = y, times = near and last.times % 3 + 1 or 1 }
    self.ed:press(place, self.last_press.times)
    self.dragging = self.last_press.times == 1
  elseif action == "move" and self.dragging then
    self.ed:drag(place)
    self.follow = true
  elseif action == "release" then
    self.dragging = false
  end

  self.version = self.version + 1
  return true
end

--------------------------------------------------------------------------
-- Spelling: each paragraph's answer is kept by its table, which an edit
-- replaces, so typing checks one paragraph.
--------------------------------------------------------------------------

function V:misspelled_in(n)
  if not self.speller or (self.spell_skip and self.spell_skip(n, self.doc.body)) then return nil end

  local p = self.doc.body[n]
  local e = self.spelt[p]

  if not e then
    local text = richtext.plain(p)
    local spans, language = self.speller:words(text)

    -- An address is not words.
    for from, to in text:gmatch("()%a+://%S+()") do
      for i = #spans, 1, -1 do
        if spans[i].at >= from and spans[i].at < to then table.remove(spans, i) end
      end
    end

    e = { spans = spans, language = language }
    self.spelt[p] = e
  end

  return e
end

function V:respell()
  self.spelt = setmetatable({}, { __mode = "k" })
  self.version = self.version + 1
end

function V:misspelled(x, y)
  local place = self:place_at(x, y)
  local e = place and self:misspelled_in(place.para)

  for _, sp in ipairs(e and e.spans or {}) do
    if place.at >= sp.at and place.at <= sp.at + sp.len then
      return { word = richtext.plain(self.doc.body[place.para]):sub(sp.at, sp.at + sp.len - 1),
               language = e.language, para = place.para, at = sp.at, len = sp.len }
    end
  end
end

function V:correct(found, with)
  self.ed:replace({ from = { para = found.para, at = found.at }, to = { para = found.para, at = found.at + found.len } },
                  with)
end

-- The marks under the misspelled words, less the word being typed.
function V:wave_marks(set)
  local caret = self.ed.caret
  local typing = self.focused and caret == self.typed_at

  local marks = pageset.spans_on(set, measure, 1, function(n)
    local e = self:misspelled_in(n)

    if not (e and typing and n == caret.para) then return e and e.spans end

    local kept = {}

    for _, sp in ipairs(e.spans) do
      if caret.at < sp.at or caret.at > sp.at + sp.len then kept[#kept + 1] = sp end
    end

    return kept
  end)

  self.waves = {}

  for _, m in ipairs(marks) do
    local y = math.floor(m.baseline_pt * SCALE + 0.5) - self.scroll

    m.wave, m.colour = true, pagedraw.MISSPELLED

    if y > 0 and y < self.h then
      self.waves[#self.waves + 1] = { word = richtext.plain(self.doc.body[m.para]):sub(m.at, m.at + m.len - 1),
                                      x = math.floor(m.x_pt * SCALE + 0.5), y = y }
    end
  end

  return marks
end

--------------------------------------------------------------------------
-- Drawing.
--------------------------------------------------------------------------

-- The view into `s` at `x`, `y`: drawn on a surface of its own when it has
-- changed, so text scrolled past the edge stays out of the window's rows.
function V:render()
  local theme = self.ui.theme
  local set, tall = self:page_set(), self:tall()

  if self.follow then
    local _, cy, ch = self:caret_box()

    if cy and cy + ch > self.scroll + self.h - 4 then self.scroll = cy + ch - self.h + 4 end
    if cy and cy < self.scroll + 4 then self.scroll = cy - 4 end
    self.follow = false
  end

  self.scroll = math.max(0, math.min(self.scroll, tall - self.h))

  local key = ("%d:%d:%d:%d:%s:%s"):format(self.version, self.w, self.h, self.scroll, self.focused, self.ground)

  if key ~= self.drawn_for then
    local band = self.band
    local bw, bh = 0, 0

    if band then bw, bh = band:size() end

    if bw ~= self.w or bh ~= self.h then
      if band then band:free() end
      band = gfx.surface{ w = self.w, h = self.h }
      self.band = band
    end

    local marks = self:wave_marks(set)

    if self.ed:selected() then
      for _, r in ipairs(pageset.selection(set, measure, self.ed.anchor, self.ed.caret)) do
        r.colour = theme.mix(self.ground, theme.accent, 280)
        marks[#marks + 1] = r
      end
    end

    band:fill(0, 0, self.w, self.h, self.ground)
    self.drawer:page(set, set.pages[1], band, SCALE, 0, -self.scroll, self.ground, marks)

    local cx, cy, ch = self:caret_box()

    if self.focused and cx then band:fill(cx, cy - self.scroll, 2, ch, theme.accent) end

    if tall > self.h + 4 then
      local bar = math.max(24, self.h * self.h // tall)

      band:fill_round(self.w - 7, (self.h - bar) * self.scroll // math.max(1, tall - self.h), 4, bar, theme.line, 2)
    end

    self.drawn_for = key
  end

  return self.band
end

function V:draw(s, x, y) s:blit(self:render(), 0, 0, self.w, self.h, x, y) end

-- Its surface given back, once the window has closed.
function V:close()
  if self.band then self.band:free() end
  self.band, self.drawn_for = nil, nil
end

return richview
