-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The file view: a folder's files as a list with columns or as icons,
-- chosen with a click or a rubber band, sorted by a heading, dragged out,
-- moved through with the arrows.
--
-- Moved out of `tracker.lua` on 7 December 2026, as it was, comments and
-- all (`docs/openpanel.md` O1). The good file view in Kosmos existed and
-- was locked inside one application, which is why the Open and Save panel
-- was "really basic" (Diego, 6 December 2026: "the open file panel is
-- really basic in kosmos. we need to rework it and make it much more
-- powerful"). Tracker is its first user; the panel (O4) and the Search
-- window (`search.md` Q5) are the next.
--
-- **What a caller does with a file stays the caller's**, as `sidebar.lua`
-- has it: the view says a row was opened, right-clicked or dropped on, and
-- Tracker decides that a folder is entered, a launcher started and a zip
-- extracted, where the panel will decide that a file is chosen.
--
--   local fv = fileview.new{
--     win = win, x = ..., y = ..., w = ..., h = ..., follow = { ... },
--     icons = iconsize.new(...),       -- how big the icons are
--     mode = "list",                   -- or "icons"
--     free = false,                    -- the desktop: icons where they were put
--     list = function() return entries end,      -- what is shown, unsorted
--     path_of = function(e) return ... end,      -- where a row's file is
--     where = function() return folder end,      -- the folder shown
--     on_open = function(e) end,       -- a double click, or Return
--     on_context = function(e, sx, sy) end,      -- a right click; e nil: space
--     on_heading_context = function(sx, sy) end, -- a right click on a heading
--     on_columns = function(cols) end, -- a column's width changed
--     say = function(text) end,        -- a line for the status line
--   }
--   win:add(fv.view)
--
-- `fv.view` is the widget; `fv.selected`, `fv.marked`, `fv.sort_by`,
-- `fv.reversed`, `fv.scroll` and `fv.mode` are its state, read and set by
-- the caller as Tracker's own locals were.

local ui     = use("/Kosmos/Libraries/ui.lua")
local files  = use("/Kosmos/Libraries/files.lua")
local types  = use("/Kosmos/Libraries/filetypes.lua")
local layout = use("/Kosmos/Libraries/iconlayout.lua")
local iconsize = use("/Kosmos/Libraries/iconsize.lua")

local fileview = {}

--
-- `DRAG_SLOP` is how far the pointer has to move before it counts as a
-- drag rather than a hand that is not quite steady. Four pixels is the
-- number every desktop has settled on and there is no reason to differ.
--
local DRAG_SLOP = 4

local NAME_INDENT = 24      -- the icon, at 16, and the gap after it
local COL_LEFT = 10         -- where the first column starts

fileview.NAME_INDENT = NAME_INDENT
fileview.DRAG_SLOP = DRAG_SLOP

--------------------------------------------------------------------------
-- The order a list is shown in.
--
-- Directories stay together whatever the sort, because a directory is a
-- place and a file is a thing, and interleaving them means reading the
-- whole list to find where you can go next.
--------------------------------------------------------------------------

function fileview.sort(list, sort_by, reversed)
  local out = {}

  for i, e in ipairs(list or {}) do out[i] = e end

  table.sort(out, function(a, b)
    local a_dir = (a.kind == "directory")
    local b_dir = (b.kind == "directory")

    if a_dir ~= b_dir then return a_dir end

    local x, y

    if sort_by == "size" then
      x, y = a.size, b.size
      if x == y then x, y = a.name, b.name end
    elseif sort_by == "kind" then
      x, y = a.kind_words or a.kind, b.kind_words or b.kind
      if x == y then x, y = a.name, b.name end
    elseif sort_by == "modified" then
      x = a.attrs and a.attrs.modified or 0
      y = b.attrs and b.attrs.modified or 0
      if x == y then x, y = a.name, b.name end
    elseif sort_by == "created" then
      x, y = a.made_at or 0, b.made_at or 0
      if x == y then x, y = a.name, b.name end
    else
      x, y = a.name, b.name
    end

    if reversed then return x > y end

    return x < y
  end)

  return out
end

--
-- **A folder's rows from the Folder Kit, as a list.** `#rows` is how many
-- are shown and `rows[n]` the entry at a position, made the first time it
-- is asked for and kept until the order changes. So a folder of 10,000
-- files costs tables only for the rows drawn.
--
--   local rows = fileview.rows(kit, {
--     hide = { Cache = true },          -- names never shown
--     attrs = { [name] = attrs },       -- more attributes for some rows
--     decorate = function(e) end,       -- adds what the caller draws
--   })
--   rows:sort("size", true)             -- only when the key changes
--   rows:filter("words")                -- the kit's folded match
--
function fileview.rows(kit, o)
  o = o or {}

  local hide = o.hide
  local made, map = {}, nil
  local key, reversed, words

  -- Positions in the kit for the shown rows, when some names are hidden.
  local function remap()
    made, map = {}, nil

    if not hide then return end

    map = {}

    for i = 1, kit:count() do
      if not hide[kit:name(i)] then map[#map + 1] = i end
    end
  end

  remap()

  local rows = {}

  -- A row's name, without making its entry.
  function rows:name(n)
    local i = (map == nil) and n or map[n]

    return i and kit:name(i)
  end

  function rows:sort(by, rev)
    by, rev = by or "name", rev or false
    if by == key and rev == reversed then return end

    key, reversed = by, rev
    kit:sort(by, rev)
    remap()
  end

  function rows:filter(text)
    text = (text ~= "") and text or nil
    if text == words then return end

    words = text
    kit:filter(text)
    remap()
  end

  -- The position of a name among the rows shown, or nil.
  function rows:index(name)
    local i = kit:index(name)

    if not i or not map then return i end

    for n, k in ipairs(map) do
      if k == i then return n end
    end
  end

  -- The next row from `from` whose name starts with `prefix`, folded.
  function rows:find(prefix, from)
    local start = (map == nil) and from or map[from]

    if from and not start then return nil end

    local i = kit:find(prefix, start)

    if not i or not map then return i end

    for n, k in ipairs(map) do
      if k == i then return n end
    end
  end

  return setmetatable(rows, {
    __len = function() return map and #map or kit:count() end,
    __index = function(_, n)
      if math.type(n) ~= "integer" then return nil end

      local e = made[n]
      if e then return e end

      -- Past the shown rows is nothing, never a hidden or repeated row.
      local i = (map == nil) and n or map[n]
      if not i or i < 1 or i > kit:count() then return nil end

      local r = kit:row(i)
      local t = r.type
      local kind = r.kind

      -- A type with no "/" is a kind of its own, such as "launcher".
      if kind ~= "directory" and t and not t:find("/", 1, true) then kind = t end

      e = { name = r.name, kind = kind, size = r.size,
            attrs = { modified = r.modified, created = r.created, size = r.size,
                      type = t, kind = kind } }

      local more = o.attrs and o.attrs[r.name]

      if more then
        for k, v in pairs(more) do e.attrs[k] = v end
      end
      if o.decorate then o.decorate(e) end

      made[n] = e
      return e
    end,
  })
end

function fileview.new(o)
  local theme = ui.theme
  local name = o.name or "tracker"         -- what its lines start with
  local free = o.free or false             -- the desktop's icons, placed
  local win = o.win
  local icons = o.icons
  local say = o.say or function() end
  local where = o.where or function() return nil end

  local function path_of(e)
    return o.path_of and o.path_of(e) or (e and e.path) or nil
  end

  --
  -- **The face's own height, asked once the window has said what its faces
  -- are** - an icon's label is set in it - and the list's rows at the fixed
  -- layout's height, as every list is (`docs/tracker2.html`'s list: a row of
  -- words with 6 above and below).
  --
  local GH = gfx.height()
  local LROW = ui.metrics.row

  local fv = {
    --
    -- Two things, and they are not the same thing.
    --
    -- `selected` is the *cursor*: one row, moved by the arrow keys, and what
    -- Enter opens. `marked` is the *selection*: a set of names, and what
    -- Delete and Copy act on. A plain click sets both to one row, so in the
    -- ordinary case they agree and nothing has to think about the
    -- difference.
    --
    -- Kept by name rather than by row, so sorting by size does not select
    -- different files than were selected by name a moment earlier.
    --
    selected = 0,
    marked = {},

    --
    -- "list" or "icons", and the View menu changes it.
    --
    -- The same entries either way - the mode is a *layout*, not a different
    -- reading of the directory. That is what makes the desktop possible: a
    -- desktop is this view in icon mode with no frame around it.
    --
    mode = o.mode or "list",
    sort_by = "name",
    reversed = false,
    scroll = 1,             -- the first row shown; the bar moves this
    dim = false,            -- the rows as last heard, greyed (a server away)
    dragged = nil,          -- where our drag was pressed, until it lands
  }

  local band     = nil      -- { x0, y0, x1, y1 } while a rectangle is drawn
  local followed = nil      -- the cursor the view last scrolled to

  --
  -- A press on a row is not acted on until the button comes up.
  --
  -- Until then it might be the start of a drag, and a click that had already
  -- opened a directory cannot be taken back. So the press remembers what it
  -- landed on and the release decides what it was - which is also how the
  -- second click on the cursor row still opens.
  --
  local pending  = nil      -- { n, x, y, cursor } between press and release

  --
  -- **The last click on a row, for a double click** (Diego, on the M700, 11
  -- October 2026: "if i double click to open a folder, and in the next
  -- instant, i single click one of its inner folders or files it counts it
  -- as a double click"). A row opened on any click on the row already
  -- chosen, however long after - and a folder just opened has a row chosen,
  -- so one click opened it. Now it opens when the two clicks are on the same
  -- row of the same folder within the double-click span (Preferences'
  -- Mouse page, `ui.double_click_ticks`), and entering a folder forgets the
  -- last click.
  --
  local last_click = nil    -- { n, where, at }
  local carrying = false    -- a drag of our own is in progress

  local view = ui.view{ x = o.x or 0, y = o.y or 0, w = o.w or 100, h = o.h or 100,
                        follow = o.follow }

  fv.view = view

  --------------------------------------------------------------------------
  -- The selection.
  --------------------------------------------------------------------------

  -- A list from `fileview.rows` sorts itself; any other is sorted here.
  function fv:sorted()
    local list = o.list and o.list() or {}

    if list.sort then
      list:sort(self.sort_by, self.reversed)
      return list
    end

    return fileview.sort(list, self.sort_by, self.reversed)
  end

  function fv:marked_count()
    local n = 0

    for _ in pairs(self.marked) do n = n + 1 end

    return n
  end

  -- Everything marked, in the order the view shows it, which is the order a
  -- person expects an operation to happen in.
  function fv:marked_entries(shown)
    shown = shown or view.shown or {}

    local out = {}

    if shown.index then
      local at = {}

      for name in pairs(self.marked) do
        local n = shown:index(name)

        if n then at[#at + 1] = n end
      end

      table.sort(at)

      for i, n in ipairs(at) do out[i] = shown[n] end

      return out
    end

    for _, e in ipairs(shown) do
      if self.marked[e.name] then out[#out + 1] = e end
    end

    return out
  end

  -- The cursor lands on one row and the selection becomes exactly it.
  function fv:mark_only(n, shown)
    self.selected = n
    self.marked = {}

    local e = (shown or view.shown or {})[n]

    if e then self.marked[e.name] = true end
  end

  function fv:select_all()
    local shown = view.shown or {}

    self.marked = {}

    for n = 1, #shown do
      self.marked[shown.name and shown:name(n) or shown[n].name] = true
    end
  end

  function fv:select_none()
    self.marked, self.selected = {}, 0
  end

  -- The row the cursor is on, as shown.
  function fv:current()
    return view.shown and view.shown[self.selected]
  end

  -- Entering a folder forgets the last click, so the first click there is
  -- a first click.
  function fv:forget_click()
    last_click = nil
  end

  -- A heading pressed, or the View menu's Sort By: that column, and again
  -- the other way.
  function fv:sort_on(key)
    if self.sort_by == key then self.reversed = not self.reversed
    else self.sort_by, self.reversed = key, false end
  end

  function fv:set_mode(mode)
    self.mode, self.scroll = mode, 1
  end

  --------------------------------------------------------------------------
  -- **The kit's columns** (`ui.columns`, `docs/tracker-list.html`): Name,
  -- Size, Kind, Modified and Created, each cut with an ellipsis at its own
  -- edge, dragged wider by its heading's edge, fitted by a double-click
  -- there, shown or hidden from the headings' menu. They were three fixed
  -- columns at 10, 226 and 322, and a long name ran under the size - Diego,
  -- on the M700, 10 October 2026: "for big files the name overlaps the size".
  --
  -- **The dates** are each file's, said once a listing by the caller
  -- (`e.when`, `e.made`) and only drawn here. Created is an attribute where
  -- the disk keeps one; a file without one shows its Modified, in grey
  -- (`e.made_guessed`), and one with neither a dash.
  --
  -- `widest` is what a double-click on an edge fits a column to - its
  -- widest entry among the rows shown, or its title.
  --------------------------------------------------------------------------

  -- A cell's options, made once and set each row rather than a table a cell
  -- a paint: this view is the desktop too, and a paint should make nothing.
  local NAME_CELL = { right = 0, indent = NAME_INDENT }
  local CELL = { right = 0 }

  local cols = ui.columns{
    columns = {
      { key = "name",     title = "Name",     w = 330, always = true },
      { key = "size",     title = "Size",     w = 80,  align = "right" },
      { key = "kind",     title = "Kind",     w = 110 },
      { key = "modified", title = "Modified", w = 150 },
      { key = "created",  title = "Created",  w = 150 },
    },
    widest = function(col)
      local most = gfx.measure(col.title) + 17     -- and the sort's arrow

      for _, e in ipairs(view.shown or {}) do
        local text

        if col.key == "name" then
          text = e.copying or files.label(e)
        elseif col.key == "size" then
          text = (e.kind == "directory") and "" or files.size(e.size)
        elseif col.key == "kind" then
          text = e.kind_words or types.describe(e.name, e.attrs)
        elseif col.key == "modified" then
          text = e.when or "\u{2013}"
        else
          text = e.made or "\u{2013}"
        end

        most = math.max(most, gfx.measure(text) + (col.key == "name" and NAME_INDENT or 0))
      end

      return most
    end,
    on_change = function(c) if o.on_columns then o.on_columns(c) end end,
  }

  fv.cols = cols

  --------------------------------------------------------------------------
  -- How many columns of icons fit, and where one goes.
  --
  -- Worked out in one place because the drawing and the hit test both need
  -- it and disagreeing about it is the bug where you click one icon and open
  -- another - the same reason `boxes_x` exists in the window manager.
  --
  -- The cell the icons in force want - `iconsize.cell`, which is where that
  -- arithmetic lives and where it is tested - held here rather than asked
  -- for at each call site, because the drawing, the hit test, the free-cell
  -- layout and a drop all read it and four copies of one sum is four chances
  -- for one to be off.
  --------------------------------------------------------------------------

  local CELL_W, CELL_H = 0, 0

  function fv:resize_cells()
    CELL_W, CELL_H = iconsize.cell(icons:size(), GH)
  end

  function fv:cell()
    return CELL_W, CELL_H
  end

  fv:resize_cells()

  local function cell_of(self, i)
    local across = math.max(1, (self.w - 4) // CELL_W)
    local col = (i - 1) % across
    local row = (i - 1) // across

    return 2 + col * CELL_W, 2 + row * CELL_H, across
  end

  --
  -- Where row `n` is on screen, or nil if it is not.
  --
  -- One function for both layouts, and it exists so the rubber band and the
  -- drawing agree about where a thing is. Working it out twice is how a file
  -- ends up highlighted in one place and hit in another.
  --
  local function box_of(self, n)
    local first = self.first or 1
    local i = n - first

    if i < 0 or i >= (self.per or 0) then return nil end

    if fv.mode == "icons" then
      if free then
        local r = self.rects and self.rects[n]

        if not r then return nil end

        return r.x, r.y, CELL_W - 4, CELL_H - 2
      end

      local x, y = cell_of(self, i + 1)

      return x, y, CELL_W - 4, CELL_H - 2
    end

    local w = self.w - 2 - (self.bar and ui.SCROLL_W + 2 or 0)

    return 1, (self.top_row or 0) + i * LROW, w, LROW
  end

  --
  -- Which row is at a point, or nil for none.
  --
  -- The same reason `box_of` exists: a press, a drop and the drawing all have
  -- to agree about where a thing is, and three copies of this arithmetic is
  -- three chances for one of them to be off by a row.
  --
  local function at_point(self, x, y)
    if fv.mode == "icons" then
      -- On the desktop an icon is wherever it was put, so the point is tested
      -- against each one, the last drawn first because that one is on top.
      if free then
        local rects = self.rects or {}

        for n = #rects, 1, -1 do
          local r = rects[n]

          if x >= r.x and x < r.x + CELL_W - 4
             and y >= r.y and y < r.y + CELL_H - 2 then
            return n
          end
        end

        return nil
      end

      local across = math.max(1, (self.w - 4) // CELL_W)
      local col = (x - 2) // CELL_W
      local row = (y - 2) // CELL_H

      if col < 0 or col >= across or row < 0 then return nil end

      return (self.first or 1) + row * across + col
    end

    if y < (self.top_row or 0) then return nil end

    return (self.first or 1) + (y - self.top_row) // LROW
  end

  function fv:at(x, y) return at_point(view, x, y) end
  function fv:box(n) return box_of(view, n) end

  --
  -- **The wheel** (`roadmap.md` 5zv): a row of icons a notch, or three rows
  -- of the list, the way the kit's list turns; `draw` keeps it inside what
  -- there is, and the selection is left where it is. The desktop, which is
  -- this view and has nothing to scroll, lets it pass.
  --
  function view:wheel(n)
    if free then return false end

    fv.scroll = fv.scroll - n * ((fv.mode == "icons") and 1 or ui.WHEEL_ROWS)
    if fv.scroll < 1 then fv.scroll = 1 end
    followed = fv.selected

    return true
  end

  local function draw_icons(self, g, list)
    if free then
      --
      -- The desktop has no grid and no scrolling: an icon is where it was
      -- dragged, from its `desktop_x` and `desktop_y`, and one never dragged
      -- takes the next free cell - `iconlayout.place` says which.
      --
      local items = {}

      for i, e in ipairs(list) do
        local a = e.attrs or {}

        items[i] = { x = a.desktop_x, y = a.desktop_y }
      end

      self.rects = layout.place(items, CELL_W, CELL_H, self.w, self.h, 2)

      -- Where the Trash and the Drive landed, once a size, for the suites.
      local said = {}

      for i, e in ipairs(list) do
        if (e.name == "Trash" or e.name == "Drive") and self.rects[i] then
          said[#said + 1] = ("%s at %d,%d"):format(e.name, self.rects[i].x, self.rects[i].y)
        end
      end

      said = table.concat(said, ", ")

      if said ~= self.said_places then
        self.said_places = said
        print(("%s: the desktop %dx%d, %s"):format(name, self.w, self.h, said))
      end
      self.per, self.first, self.bar = #list, 1, nil
    else
      local per_row = math.max(1, (self.w - 4) // CELL_W)
      local rows_fit = math.max(1, self.h // CELL_H)
      local total = math.ceil(#list / per_row)

      if fv.scroll > total - rows_fit + 1 then fv.scroll = total - rows_fit + 1 end
      if fv.scroll < 1 then fv.scroll = 1 end

      self.per = rows_fit * per_row
      self.first = (fv.scroll - 1) * per_row + 1
      self.bar = ui.scrollbar(g, self.w, self.h, total * per_row,
                              rows_fit * per_row, self.first)
    end

    for i = 0, self.per - 1 do
      local n = self.first + i
      local e = list[n]

      if not e then break end

      local x, y

      if free then
        x, y = self.rects[n].x, self.rects[n].y
      else
        x, y = cell_of(self, i + 1)
      end
      local on = fv.marked[e.name] or false

      if on then g:fill(x, y, CELL_W - 4, CELL_H - 2, theme.accent) end

      --
      -- The label's background - and on the desktop there is none.
      --
      -- `g:text` fills behind the glyphs rather than drawing them onto what
      -- is already there, so in a window this has to be the actual colour
      -- underneath or every name sits in a rectangle of the wrong grey. On
      -- the desktop what is underneath is somebody's picture, so the name is
      -- drawn with no box at all and a shadow under it instead, which is
      -- what reads on a dark photograph and on a light one.
      --
      local plain = free and not on
      local bg = on and theme.accent or (not free and theme.sunken or nil)

      local ink = on and theme.text_on
                  or (free and theme.desktop_text or theme.text)

      local px = icons:size()

      files.icon(g, x + (CELL_W - 4 - px) // 2, y + 2, e, path_of(e), px)

      -- Two lines of the cell's width, measured in the face's own pixels
      -- rather than counted in its widest glyph (`iconlayout.lua`).
      local first, second = layout.label(e.copying or files.label(e), CELL_W - 8,
                                         gfx.measure)

      local function label(text, ly)
        local lx = x + (CELL_W - 4 - gfx.measure(text)) // 2

        -- The shadow first, a pixel down and across, then the name over it.
        if plain then g:text(lx + 1, ly + 1, text, 0xff000000) end

        g:text(lx, ly, text, ink, bg)
      end

      label(first, y + px + 6)

      if second then label(second, y + px + 6 + GH) end
    end
  end

  --
  -- The rectangle being dragged, drawn last of all, so it sits over the rows
  -- it is selecting.
  --
  -- An outline and not a wash: a filled rectangle over the names would hide
  -- what is being selected, which is the one thing it is for. Four fills,
  -- which is four C spans.
  --
  local function draw_band(g)
    if not band then return end

    local x0 = math.min(band.x0, band.x1)
    local y0 = math.min(band.y0, band.y1)
    local x1 = math.max(band.x0, band.x1)
    local y1 = math.max(band.y0, band.y1)

    g:frame(x0, y0, math.max(1, x1 - x0), math.max(1, y1 - y0), theme.ring)
  end

  function view:draw(g)
    --
    -- On the desktop this view *is* the desktop, and it draws nothing behind
    -- the icons: cleared to transparent so that whatever the compositor
    -- paints under it shows through, and no frame, because a one-pixel line
    -- around the edge of the screen is a line around the edge of the screen.
    --
    g:fill(0, 0, self.w, self.h, free and 0x00000000 or theme.sunken)

    if o.on_paint then o.on_paint() end

    local shown = fv:sorted()
    self.shown = shown

    if fv.mode == "icons" then
      -- No heading: there are no columns to sort by when there are no
      -- columns. The View menu still sorts, and the order shows.
      self.top_row = 0
      draw_icons(self, g, shown)
      draw_band(g)
      return
    end

    --
    -- The heading, which is also what you click to sort: a row of the list's
    -- height with the columns' names dim in it and a hairline under it, on
    -- the list's own ground in a flat look and the raised face in the others.
    --
    local flat = theme.flat
    local ground = flat and theme.sunken or theme.raised
    local wy = (LROW - gfx.height()) // 2

    g:fill(1, 1, self.w - 2, LROW - 1, ground)
    g:fill(1, LROW, self.w - 2, 1, theme.line_soft)

    local top = LROW + 1
    local right = self.w - 2 - ui.SCROLL_W - 2

    cols:headings(g, COL_LEFT, 0, LROW, right, ground, fv.sort_by, fv.reversed)

    local per = math.max(1, (self.h - top - 2) // LROW)

    self.per_page = per
    self.top_row  = top

    -- Where the first row's middle is on the screen, and how far apart they
    -- are, said once a folder: what `tools/run_tracker.py` clicks.
    local here = where()

    if not free and self.said_rows ~= here then
      local vx, vy = self:in_window()

      self.said_rows = here
      print(("%s: rows of %s at %d,%d, %d apart"):format(name, tostring(here),
            (win.origin_x or 0) + vx + 60, (win.origin_y or 0) + vy + top + LROW // 2, LROW))

      -- And each heading's right edge, where a drag begins.
      local edges = {}

      for _, c in ipairs(cols:shown(COL_LEFT)) do
        edges[#edges + 1] = ("%s@%d"):format(c.key, (win.origin_x or 0) + vx + c.x + c.w - 4)
      end

      print(("%s: headings at %d: %s"):format(name, (win.origin_y or 0) + vy + LROW // 2,
                                              table.concat(edges, " ")))
    end

    local list = shown
    local selected = fv.selected

    --
    -- The scroll position is remembered rather than worked out from the
    -- selection every time.
    --
    -- It used to be `selected - per + 1`, which means the list can only be
    -- moved by moving the selection - and a scrollbar moves the list without
    -- touching it. So: keep `scroll`, and only push it far enough that the
    -- selection stays visible.
    --
    -- Follow the cursor when it *moves*, not on every pass: unconditionally
    -- the scrollbar is useless in one direction, because the next repaint
    -- drags the view back to wherever the cursor is. Same bug `ui.list` and
    -- `procs` had.
    if selected > 0 and selected ~= followed then
      if selected < fv.scroll then fv.scroll = selected end
      if selected > fv.scroll + per - 1 then fv.scroll = selected - per + 1 end

      followed = selected
    end

    if fv.scroll > #list - per + 1 then fv.scroll = #list - per + 1 end
    if fv.scroll < 1 then fv.scroll = 1 end

    local first = fv.scroll
    self.first = first
    self.per = per

    -- The bar covers the rows and the heading alike, so it starts below the
    -- heading rather than at the top of the well.
    self.bar = ui.scrollbar(g, self.w, self.h, #list, per, first)

    for i = 0, per - 1 do
      local n = first + i
      local e = list[n]

      if not e then break end

      local ry = top + i * LROW
      local y  = ry + wy
      local on = fv.marked[e.name] or false

      -- Chosen: a pale band with the words as they were in a flat look (the
      -- drawing's `.row.on`), the accent with white words in the others.
      local bg = on and (flat and theme.line_soft or theme.accent)
                 or theme.sunken
      local fg = (on and not flat) and theme.text_on or theme.text

      -- A folder as last heard, its server away: greyed under the band.
      if (fv.dim or e.copying) and not on then fg = theme.text_dim end

      local wide = self.w - 2 - (self.bar and ui.SCROLL_W + 2 or 0)

      if on then
        g:fill(1, ry, wide, LROW, bg)
      elseif flat and n % 2 == 0 then
        -- Every other row a shade off the page, as the drawing's list is.
        bg = theme.mix(theme.sunken, theme.window, 300)
        g:fill(1, ry, wide, LROW, bg)
      end

      --
      -- **Its icon, at 16**, the one the icon view draws larger
      -- (`files.icon`): a folder's, a document's by its kind, a launcher's
      -- own. It was a small block, the accent's for a folder and grey for
      -- anything else - the first drawing's mark - until Diego, 7 October:
      -- "why does the tracker wont show folder icons in list view? it just
      -- shows a blue square beside folders", "we do have small icon set
      -- right?".
      --
      NAME_CELL.right, CELL.right = wide, wide

      local name_x = cols:cell(g, "name", y, e.copying or files.label(e), fg, bg, NAME_CELL)

      if name_x then files.icon(g, name_x, ry + (LROW - 16) // 2, e, path_of(e), 16) end

      cols:cell(g, "size", y, e.copying and "copying" or (e.kind == "directory") and ""
                              or files.size(e.size), fg, bg, CELL)
      --
      -- The attributes go with the name, or the Kind column can only ever
      -- read an extension: a launcher read as `file`, thirty-eight of them
      -- in the Deskbar's folder, all saying "file", all 0 B.
      --
      cols:cell(g, "kind", y, e.kind_words or types.describe(e.name, e.attrs), fg, bg, CELL)
      cols:cell(g, "modified", y, e.when or "\u{2013}", fg, bg, CELL)
      cols:cell(g, "created", y, e.made or "\u{2013}",
                (e.made_guessed and not on) and theme.text_dim or fg, bg, CELL)
    end

    -- An edge being dragged: its guide down the list, and its width.
    cols:guide(g, 1, self.h - 1)

    draw_band(g)
  end

  --
  -- **A right click offers what applies to what it was pressed on**
  -- (`roadmap.md` 6za, `docs/rightclick.html`). What was pressed on becomes
  -- the selection first, unless it is one of several already selected: the
  -- menu then acts on all of them. `dispatch_context` in `ui.lua` hit-tests
  -- to this view and hands local coordinates, so `at_point` is the same
  -- function a left press uses.
  --
  function view:on_context(x, y)
    local sx, sy = win.origin_x + self.x + x, win.origin_y + self.y + y

    -- The headings: which columns, and where their widths are kept.
    if fv.mode ~= "icons" and y < (self.top_row or 0) then
      if o.on_heading_context then o.on_heading_context(sx, sy) end
      return true
    end

    local n = at_point(self, x, y)
    local e = n and self.shown and self.shown[n]

    if e and not fv.marked[e.name] then fv:mark_only(n, self.shown) end

    if o.on_context then o.on_context(e, sx, sy) end
    return true
  end

  --------------------------------------------------------------------------
  -- Dragging what is selected out of this window.
  --
  -- The paths go to the desktop as one string and come back out at whichever
  -- window the pointer was over - see `wm.lua`. Nothing in between reads
  -- them: this window and whatever catches them are the two that share the
  -- format, and one path per line is the whole of it.
  --
  -- A name with a newline in it would break that, and nothing in this system
  -- makes one. Worth saying rather than defending against, because the
  -- defence - a length-prefixed frame - would be a format two programs have
  -- to agree about where a line does the job today.
  --------------------------------------------------------------------------

  local function start_drag(self)
    local list = fv:marked_entries(self.shown)

    if #list == 0 then return end

    local paths = {}

    for i, e in ipairs(list) do paths[i] = path_of(e) end

    --
    -- What the pointer carries. Long names are cut, because the badge is
    -- drawn beside the cursor and a forty-character one would be a bar across
    -- the screen.
    --
    local label

    if #list == 1 then
      label = list[1].name

      if #label > 24 then label = label:sub(1, 23) .. "~" end
    else
      label = #list .. " items"
    end

    local ok, why = ui.drag(win, "files", table.concat(paths, "\n"), label)

    if not ok then
      -- Almost always the message being full, which is a real limit and is
      -- said rather than silently dropping the tail of the selection.
      say("cannot drag that many at once: " .. tostring(why))
      pending = nil
      return
    end

    -- Where the press was, kept past the release: a drop back onto the
    -- desktop moves its icons by how far the pointer went, and the release
    -- reaches this window before the drop does - see the caller's drop.
    fv.dragged = { x = pending and pending.x or 0, y = pending and pending.y or 0 }

    carrying = true
    say("dragging " .. label)
  end

  function view:mouse(action, x, y)
    --
    -- **An edge of the headings, held** (`ui.columns`): it follows the
    -- pointer, and is kept where it is let go.
    --
    if cols.drag then
      if action == "move" then
        cols:move(x)
        return true
      end

      if action == "release" then
        local c = cols.drag.col

        cols:release()
        print(("%s: column %s now %d"):format(name, c.key, c.w))
        return true
      end
    end

    --
    -- The bar first, and it takes moves and releases as well as presses -
    -- everything else in this view only cares about a press, which is why
    -- the early return below has to come after this rather than before it.
    --
    do
      local per = self.per or 1
      local total = self.shown and #self.shown or 0
      local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h,
                                    total, per, fv.scroll)

      if to then
        fv.scroll = to

        return true
      end
    end

    --
    -- The rubber band, while one is being drawn.
    --
    -- Before the press-only guard below, because a band is the one thing
    -- here that cares about `move` and `release`. Everything the rectangle
    -- touches is marked, recomputed each time rather than accumulated:
    -- dragging back over something should unmark it, which is what a
    -- rectangle means.
    --
    if band then
      if action == "move" then
        band.x1, band.y1 = x, y

        local x0 = math.min(band.x0, band.x1)
        local y0 = math.min(band.y0, band.y1)
        local x1 = math.max(band.x0, band.x1)
        local y1 = math.max(band.y0, band.y1)

        fv.marked = {}

        -- Only the rows on screen have a box.
        local shown = self.shown or {}
        local first = self.first or 1

        for n = first, math.min(#shown, first + (self.per or 0) - 1) do
          local ex, ey, ew, eh = box_of(self, n)

          if ex and ex < x1 and ex + ew > x0 and ey < y1 and ey + eh > y0 then
            fv.marked[shown[n].name] = true
          end
        end

        return true
      end

      if action == "release" then
        band = nil
        return true
      end
    end

    --
    -- A press that landed on a row, still undecided.
    --
    -- Far enough and it was a drag; the button coming up first and it was a
    -- click. Both branches are here rather than in the press, because the
    -- press cannot tell which it is yet - and opening a directory on the way
    -- to dragging a file out of it is not a thing that can be undone.
    --
    if pending then
      if action == "move" then
        if carrying then return true end

        if math.abs(x - pending.x) < DRAG_SLOP
           and math.abs(y - pending.y) < DRAG_SLOP then
          return false
        end

        start_drag(self)

        return true
      end

      if action == "release" then
        if not carrying then
          --
          -- A click after all: the row chosen, and opened when it is the
          -- second click of a double one (`last_click`). Enter opens the row
          -- chosen too, without a second click.
          --
          local now = sys.ticks()
          local here = where()
          local again = last_click and last_click.n == pending.n
                        and last_click.where == here
                        and now - last_click.at <= ui.double_click_ticks()

          if again then
            last_click = nil
            print(("%s: double click on row %d, opened"):format(name, pending.n))
            if o.on_open then o.on_open(fv:current()) end
          else
            if not pending.cursor then fv:mark_only(pending.n, self.shown) end

            last_click = { n = pending.n, where = here, at = now }
            print(("%s: click on row %d"):format(name, pending.n))
          end
        end

        pending, carrying = nil, false

        return true
      end
    end

    if action ~= "press" then return false end

    --
    -- The heading, which is also what you click to sort. Above the rows and
    -- only in the list layout - there are no columns to sort by when there
    -- are no columns.
    --
    if fv.mode ~= "icons" and y < (self.top_row or 0) then
      if cols:arrows_press(x) then
        print(("%s: columns from %d"):format(name, cols.first))
        return true
      end

      local what, c = cols:press(x)

      if what == "edge" then
        if not cols.drag then
          print(("%s: column %s fitted to %d"):format(name, c.key, c.w))
        end
      elseif c then
        fv:sort_on(c.key)
      end

      return true
    end

    local n = at_point(self, x, y)
    local e = n and self.shown and self.shown[n]

    if not e then
      -- Empty space: start a rectangle rather than doing nothing.
      band = { x0 = x, y0 = y, x1 = x, y1 = y }
      fv.marked = {}
      fv.selected = 0
      return true
    end

    --
    -- Pressing something already in the selection leaves the selection
    -- alone, so a drag takes all of it. Pressing something outside the
    -- selection takes it over at once, so what is about to be dragged is
    -- visible before the pointer moves.
    --
    pending = { n = n, x = x, y = y, cursor = (n == fv.selected) }

    if not fv.marked[e.name] then fv:mark_only(n, self.shown) end

    return true
  end

  --
  -- The keys the view itself answers: the arrows move the cursor, Return
  -- opens it, Control-A chooses everything and Escape nothing. Anything
  -- else is the caller's - false says it was not taken.
  --
  -- Control plus a letter is the only modifier this hardware gives - see
  -- `wm.lua` - so the shortcuts are the ones that fit in it.
  --
  -- The first row whose name starts with `prefix`, or nil.
  local function starting(shown, prefix)
    if shown.find then return shown:find(prefix, 1) end

    prefix = prefix:lower()

    for n = 1, #shown do
      if shown[n].name:lower():sub(1, #prefix) == prefix then return n end
    end
  end

  local typed = nil         -- { text, at } while a name is being typed

  function fv:key(c)
    local shown = view.shown or {}

    if c > 32 and c ~= 127 and c < 0x110000 then
      -- Typing a name moves to the first row that starts with it. A pause
      -- of a second starts a new name.
      local now = sys.ticks()

      if not typed or now - typed.at > 2 * ui.double_click_ticks() then
        typed = { text = "" }
      end

      typed.text, typed.at = typed.text .. utf8.char(c), now

      local n = starting(shown, typed.text)

      if n then self:mark_only(n, shown) end
      print(("%s: typed %s, row %s"):format(name, typed.text, tostring(n)))
    elseif c == 1 then                   -- Control-A
      self:select_all()
    elseif c == 27 then                  -- Escape
      self:select_none()
    elseif c == -2 then
      self:mark_only(math.min(self.selected + 1, #shown), shown)
    elseif c == -1 then
      self:mark_only(math.max(self.selected - 1, 1), shown)
    elseif c == 13 or c == 10 then
      if o.on_open then o.on_open(self:current()) end
    else
      return false
    end

    return true
  end

  function view:key(c) return fv:key(c) end

  view.focusable = true

  return fv
end

return fileview
