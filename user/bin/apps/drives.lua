-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Drives: every drive this machine found, how it is split, and what is on it.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon drives
-- kosmos: name Drives
-- kosmos: section System
-- kosmos: about Every drive this machine found, how it is split and what is on it
--
-- **D1, the window reading** (`docs/drivesapp.md`, drawn in
-- `docs/drivesapp.html` and agreed on 6 December 2026: "mockup is
-- perfect"). A browser window (`hig.md` 2.1): the drives in the sidebar,
-- the machine's own first and then what is plugged in; on the page the
-- chosen drive in three parts - its partitions to scale, the partitions as
-- rows, and every fact about the chosen one in three columns, the drive,
-- the partition and the filesystem.
--
-- **The commands that change a drive are drawn and greyed** behind the dots
-- - New Partition, Format, Resize, Rename, Delete, Erase Drive, New
-- Partition Table, Eject - because D2 to D5 build them, one sheet at a time,
-- each asking before it touches anything. A reason stands beside a command
-- when there is one beyond that: the machine's own disk, a partition a
-- Kosmos server holds, no free space.
--
-- The model is `drivelist.lua`, so a prompt can ask it the same questions,
-- and a suite can hold it to what a test put on a stick.

local ui = use("/Kosmos/Libraries/ui.lua")
local drivelist = use("/Kosmos/Libraries/drivelist.lua")
local files = use("/Kosmos/Libraries/files.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local theme = ui.theme
local L = ui.layout

--
-- **The drawing's numbers** (`docs/drivesapp.html`): a window 1140 by 740,
-- its sidebar 250, a foot 26; the page 18 from the header and 24 from the
-- sides, 18 between its parts; the map 64 tall, its pieces 4 apart and
-- never thinner than 92; the rows' heading 32 and a row 34.
--
local W, H = 1140, 740
local SIDE = 250
local FOOT = 26
local PAGE_TOP, PAGE_SIDE, PART_GAP = 18, 24, 18
local MAP_H, MAP_GAP, MAP_MIN, MAP_R = 64, 4, 92, 8
local RING = 3                  -- room round the map for the chosen one's ring
local THEAD, ROW = 32, 34
local FACT_PAD_Y, FACT_PAD_X = 12, 16
local FACT_LINES = 3            -- a value wraps to at most this many lines

-- A format's family is its colour, so a drive reads at a glance: the
-- drawing's `--f-mac` and the rest, with dark words on them in every look.
local FAMILY_FILL = {
  mac = 0xffc9a8fa, windows = 0xff8fd0f5, linux = 0xfff5c98f, fat = 0xffa8e6b5,
  kosmos = 0xffa8c7fa, other = 0xffc4cad6,
}
local ON_FAMILY = 0xff10151f

local function small() return ui.type("small") end
local function small_bold() return ui.type("small", "bold") end
local function caption() return ui.type("caption") end

local win, err = ui.window{ title = "Drives", w = W, h = H, x = 70, y = 30,
                            header = true }

if not win then
  print("drives: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- What is known: the drives, the one chosen, and the piece of it chosen.
--------------------------------------------------------------------------

local drives = {}               -- the machine's own first, then plugged in
local pieces = {}               -- by drive id: `drivelist.pieces`
local chosen = nil              -- the chosen drive's id
local pick = 1                  -- which of its pieces is chosen
local first_row = 1             -- the first partition row the rows show

-- The machine's own first, as the sidebar lists them; each kept in the
-- order the model gave.
local function ordered(list)
  local own, plugged = {}, {}

  for _, d in ipairs(list) do
    if d.internal then own[#own + 1] = d else plugged[#plugged + 1] = d end
  end

  for _, d in ipairs(plugged) do own[#own + 1] = d end
  return own
end

local function current()
  for _, d in ipairs(drives) do
    if d.id == chosen then return d end
  end

  return nil
end

-- The chosen piece: its volume, or the free space it is.
local function chosen_piece()
  local d = current()
  local p = d and pieces[d.id] and pieces[d.id][pick]

  return d, p and p.volume, p
end

-- The first piece that is a partition, else the first.
local function first_pick(d)
  for i, p in ipairs(pieces[d.id] or {}) do
    if p.volume then return i end
  end

  return 1
end

-- Which piece holds volume `i` of the chosen drive.
local function piece_of_volume(d, i)
  for n, p in ipairs(pieces[d.id] or {}) do
    if p.index == i then return n end
  end

  return nil
end

--------------------------------------------------------------------------
-- The sidebar's ground and head (`hig.md` 2.1: a browser window's sidebar
-- has a head as tall as the header, with the application's name in it).
--------------------------------------------------------------------------

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:fill(0, L.head - 1, self.w - 1, 1, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Drives",
         theme.text, nil, "title")
end

local say_chosen                -- below: what is shown, for the log

local function side_items()
  local items = { { heading = true, id = "h:machine", name = "This machine" } }
  local plugged = false

  local function row(d)
    local sub = { d.connection, files.size(d.bytes) }
    local holds = drivelist.holds(d)

    if holds then sub[#sub + 1] = holds end

    return { id = d.id, name = d.name, icon = d.connection == "USB" and "usb" or "drive",
             sub = table.concat(sub, " \u{b7} ") }
  end

  for _, d in ipairs(drives) do
    if d.internal then items[#items + 1] = row(d) end
  end

  if #items == 1 then
    items[#items + 1] = { id = "none:machine", name = "No disk", quiet = true }
  end

  items[#items + 1] = { gap = true }
  items[#items + 1] = { heading = true, id = "h:plugged", name = "Plugged in" }

  for _, d in ipairs(drives) do
    if not d.internal then
      items[#items + 1] = row(d)
      plugged = true
    end
  end

  if not plugged then
    items[#items + 1] = { id = "none:plugged", name = "Nothing plugged in", quiet = true }
  end

  return items
end

local side = ui.sidebar{ x = 0, y = L.head + 4, w = SIDE - 1, h = H - L.head - 4,
                         items = {},
                         on_select = function(self, id)
                           -- "Nothing plugged in" is a row the arrows can
                           -- land on and a drive nobody can show.
                           if id:match("^none:") then
                             self.selected = chosen
                             return
                           end

                           if id == chosen then return end

                           chosen = id
                           first_row = 1

                           local d = current()

                           pick = d and first_pick(d) or 1
                           say_chosen()
                           win:paint()
                         end }

--------------------------------------------------------------------------
-- The header: the drive as its subject, what it is beside it, Eject and
-- Open in Tracker, and the dots.
--------------------------------------------------------------------------

local open_in_tracker, copy_details, refresh        -- below
local menu_items                                    -- below

-- Eject is drawn and greyed: nothing in Kosmos ejects a drive yet
-- (`drivewrite.md`), and the drawing's eject icon is not in the line set.
local eject = ui.button{ text = "Eject", disabled = true }
local open = ui.button{ text = "Open in Tracker", icon = "folder",
                        on_click = function() open_in_tracker() end }
local dots = ui.dots(function() return menu_items() end)

local header = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "Drives",
                          title_bar = true, right = { eject, open, dots } }

-- "466 GB on USB, a Master Boot Record": the one line the subject needs.
local TABLE_WORDS = { GPT = "a GUID Partition Table", MBR = "a Master Boot Record",
                      none = "no partition table" }

local function sub_line(d)
  local on = d.connection == "Built in" and "inside the machine" or ("on " .. d.connection)
  local words = files.size(d.bytes) .. " " .. on

  if TABLE_WORDS[d.table or ""] then words = words .. ", " .. TABLE_WORDS[d.table] end

  return words
end

--------------------------------------------------------------------------
-- The map: the drive to scale, a partition never thinner than its name.
--------------------------------------------------------------------------

local map = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local map_rects = {}            -- where each piece was drawn, for a press

local function piece_words(p)
  if p.free then
    return p.unread and "Not read" or "Free", files.size((p.sectors or 0) * 512)
  end

  local v = p.volume
  local sub = { v.filesystem, files.size(v.bytes or ((v.sectors or 0) * 512)) }

  if (v.detail or "") ~= "" then sub[#sub + 1] = v.detail end

  return drivelist.title(v), table.concat(sub, " \u{b7} ")
end

--
-- **Widths to scale, with a floor**: each piece its share of the drive,
-- but none narrower than its name or the drawing's 92 - those take their
-- floor and the rest share what is left, again, until nothing changes.
--
local function widths(list, room)
  local out, floor, fixed = {}, {}, {}
  local n = #list

  if n == 0 then return out end

  local avail = room - MAP_GAP * (n - 1)

  for i, p in ipairs(list) do
    local name = piece_words(p)

    floor[i] = math.min(math.max(MAP_MIN, gfx.measure(name, small_bold()) + 20),
                        avail // n)
  end

  repeat
    local left, weight, moved = avail, 0, false

    for i, p in ipairs(list) do
      if fixed[i] then left = left - floor[i] else weight = weight + math.max(1, p.sectors or 1) end
    end

    for i, p in ipairs(list) do
      if not fixed[i] then
        out[i] = left * math.max(1, p.sectors or 1) // math.max(1, weight)

        if out[i] < floor[i] then
          fixed[i], moved = true, true
        end
      else
        out[i] = floor[i]
      end
    end
  until not moved

  -- What rounding left over goes to the widest, so the map ends at its edge.
  local used, widest = 0, 1

  for i = 1, n do
    used = used + out[i]
    if out[i] > out[widest] then widest = i end
  end

  out[widest] = out[widest] + (avail - used)
  return out
end

-- A dashed outline, for free space: the drawing's `1px dashed`.
local function dashed(g, x, y, w, h, colour)
  local DASH, SKIP = 5, 4

  for dx = MAP_R, w - MAP_R - 1, DASH + SKIP do
    local len = math.min(DASH, w - MAP_R - dx)

    g:fill(x + dx, y, len, 1, colour)
    g:fill(x + dx, y + h - 1, len, 1, colour)
  end

  for dy = MAP_R, h - MAP_R - 1, DASH + SKIP do
    local len = math.min(DASH, h - MAP_R - dy)

    g:fill(x, y + dy, 1, len, colour)
    g:fill(x + w - 1, y + dy, 1, len, colour)
  end
end

function map:draw(g)
  local d = current()

  map_rects = {}
  if not d then return end

  ui.group_heading(g, RING, 0, self.w - 2 * RING, L.group, "Partitions", "to scale")

  local list = pieces[d.id] or {}
  local top = L.group + 8 + RING
  local ws = widths(list, self.w - 2 * RING)
  local x = RING

  for i, p in ipairs(list) do
    local w = ws[i]
    local name, sub = piece_words(p)
    local ink, dim

    if p.free then
      dashed(g, x, top, w, MAP_H, theme.line)
      ink, dim = theme.text_dim, theme.text_dim
    else
      g:fill_round(x, top, w, MAP_H, FAMILY_FILL[drivelist.family(p.volume)], MAP_R)
      ink, dim = ON_FAMILY, 0xff3a4252
    end

    if i == pick then
      g:frame_round(x - 3, top - 3, w + 6, MAP_H + 6, theme.text, MAP_R + 3)
      g:frame_round(x - 2, top - 2, w + 4, MAP_H + 4, theme.text, MAP_R + 2)
    end

    local lines = gfx.height(small_bold()) + 2 + gfx.height(caption())
    local ty = top + (MAP_H - lines) // 2

    g:text(x + 10, ty, ui.fitted(name, w - 20, small_bold()), ink, nil, small_bold())
    g:text(x + 10, ty + gfx.height(small_bold()) + 2, ui.fitted(sub, w - 20, caption()),
           dim, nil, caption())

    map_rects[i] = { x = x, w = w }
    x = x + w + MAP_GAP
  end
end

local function choose_piece(n)
  local d = current()

  if not d or not (pieces[d.id] or {})[n] or n == pick then return end

  pick = n

  -- The chosen partition's row brought into view.
  local p = pieces[d.id][n]

  if p.index then
    local shown = math.max(1, (map.rows_shown or 1))

    if p.index < first_row then first_row = p.index end
    if p.index >= first_row + shown then first_row = p.index - shown + 1 end
  end

  say_chosen()
  win:paint()
end

-- A piece is chosen on the press, as a row is everywhere.
function map:mouse(action, x)
  if action ~= "press" then return true end

  for i, r in ipairs(map_rects) do
    if x >= r.x - MAP_GAP // 2 and x < r.x + r.w + MAP_GAP // 2 then
      choose_piece(i)
      break
    end
  end

  return true
end

--------------------------------------------------------------------------
-- The partitions as rows: number, name, format, type in the table, size,
-- used, and whether Kosmos reads it. Its columns are the kit's.
--------------------------------------------------------------------------

local rows = ui.view{ x = 0, y = 0, w = 0, h = 0 }
rows.focusable = true

local cols = ui.columns{
  role = caption(),
  columns = { { key = "n", title = "#", w = 44, min = 40 },
              { key = "name", title = "Name", w = 170, min = 100 },
              { key = "format", title = "Format", w = 84 },
              { key = "type", title = "Type in the table", fill = true, min = 150 },
              { key = "size", title = "Size", w = 84 },
              { key = "used", title = "Used", w = 76 },
              { key = "kosmos", title = "Kosmos", w = 196 } },
}

-- What a partition is to Kosmos, as a state: a dot and a word (`hig.md` 11,
-- rule 1).
local function kosmos_state(v)
  local held = drivelist.held_path(v)

  if held then return { tone = "ok", text = "in use as " .. held } end
  if v.role == "firmware" then return { tone = "ok", text = "the firmware's, read only" } end
  if v.readable then return { tone = "ok", text = "reads it" } end
  if v.role == "machine" then return { tone = "off", text = "the machine's" } end
  if v.role == "kosmos" then return { tone = "off", text = "Kosmos disk, not in use" } end
  if v.role == "held" then return { tone = "off", text = "in use" } end
  if v.filesystem == "unknown" then return { tone = "off", text = "not recognised" } end
  if v.filesystem == "BitLocker" or v.filesystem == "LUKS" then
    return { tone = "off", text = "encrypted" }
  end

  return { tone = "off", text = "recognised, not read yet" }
end

local SWATCH = 10

function rows:draw(g)
  local d = current()

  if not d then return end

  g:fill_round(0, 0, self.w, self.h, "sunken", L.card_r)
  g:frame_round(0, 0, self.w, self.h, "line_soft", L.card_r)

  local right = self.w - 16      -- the scrollbar's column

  cols.role = caption()          -- the face of this moment's look
  cols:headings(g, 12, 0, THEAD, right, theme.sunken)
  g:fill(1, THEAD - 1, self.w - 2, 1, theme.line_soft)

  local shown = math.max(1, (self.h - THEAD - 1) // ROW)

  map.rows_shown = shown

  if #d.volumes == 0 then
    ui.empty(g, 0, THEAD, self.w, self.h - THEAD,
             d.internal and "No partitions listed" or "No partitions found")
    return
  end

  local _, v_chosen = chosen_piece()
  local ty = (ROW - gfx.height()) // 2

  for i = first_row, math.min(#d.volumes, first_row + shown - 1) do
    local v = d.volumes[i]
    local y = THEAD + (i - first_row) * ROW
    local on = v == v_chosen

    if i > first_row then g:fill(1, y, self.w - 2, 1, theme.line_soft) end
    if on then g:fill(1, y + (i > first_row and 1 or 0), self.w - 2, ROW - 1, theme.line_soft) end

    local used = v.free_exact and v.free and v.bytes and files.size(v.bytes - v.free) or "-"

    cols:cell(g, "n", y + ty, tostring((v.partition or 0) + 1), theme.text_dim, nil,
              { right = right })

    local nx = cols:get("name").x

    if nx then
      g:fill_round(nx, y + (ROW - SWATCH) // 2, SWATCH, SWATCH,
                   FAMILY_FILL[drivelist.family(v)], 3)
    end

    cols:cell(g, "name", y + ty, drivelist.title(v), theme.text, nil,
              { right = right, indent = SWATCH + 8 })
    cols:cell(g, "format", y + ty, v.filesystem, theme.text, nil, { right = right })
    cols:cell(g, "type", y + ty, drivelist.part_type(v) or "-", theme.text_dim, nil,
              { right = right })
    cols:cell(g, "size", y + ty, files.size(v.bytes or ((v.sectors or 0) * 512)),
              theme.text, nil, { right = right })
    cols:cell(g, "used", y + ty, used, theme.text_dim, nil, { right = right })

    local kx = cols:get("kosmos").x

    if kx and kx < right then
      ui.status(g, kx, y + (ROW - gfx.height(small())) // 2,
                { face = small(), tone = kosmos_state(v).tone,
                  text = ui.fitted(kosmos_state(v).text, right - kx - 22, small()) })
    end
  end

  -- The pill, beside the rows and below their heading.
  local saved = g:push(0, THEAD, self.w, self.h - THEAD)

  ui.scrollbar(g, self.w, self.h - THEAD, #d.volumes * ROW, shown * ROW,
               (first_row - 1) * ROW + 1)
  g:pop(saved)
end

local function scroll_rows(to)
  local d = current()

  if not d then return end

  local shown = math.max(1, map.rows_shown or 1)

  first_row = math.max(1, math.min(to, #d.volumes - shown + 1))
  win:paint()
end

function rows:mouse(action, x, y)
  if action ~= "press" then return true end

  local d = current()
  local i = first_row + (y - THEAD) // ROW

  if d and y >= THEAD and d.volumes[i] then
    choose_piece(piece_of_volume(d, i) or pick)
    win:focus_on(rows)
  end

  return true
end

function rows:wheel(n)
  scroll_rows(first_row - n * ui.WHEEL_ROWS)
  return true
end

-- The arrows walk the pieces, free space too, as the map has them; Return
-- opens the chosen one in Tracker.
function rows:key(c)
  local d = current()

  if not d then return false end

  if c == -1 then choose_piece(pick - 1) return true end
  if c == -2 then choose_piece(pick + 1) return true end
  if c == 13 then open_in_tracker() return true end

  return false
end

--------------------------------------------------------------------------
-- Everything about the chosen partition: three columns in one card - the
-- drive, the partition, the filesystem - each a label and its value.
--------------------------------------------------------------------------

local facts = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local GROUPS = { "Drive", "Partition", "Filesystem" }

-- The rows laid out for columns `cw` wide: each group's title, then each
-- fact's label and its value wrapped beside it. How tall the tallest is.
local function fact_layout(cw)
  local d, v, p = chosen_piece()
  local out = { Drive = {}, Partition = {}, Filesystem = {} }

  if not d then return out, 0 end

  local list = drivelist.details(d, v, p and p.free and p or nil)
  local label_w = 0

  for _, r in ipairs(list) do label_w = math.max(label_w, gfx.measure(r.label, small())) end

  label_w = math.min(label_w + 12, (cw - 2 * FACT_PAD_X) * 45 // 100)

  local room = cw - 2 * FACT_PAD_X - label_w
  local line = gfx.height(small()) + 3
  local tallest = 0

  for _, r in ipairs(list) do
    local col = out[r.group]

    if col then
      col[#col + 1] = { label = r.label, lines = ui.wrapped(r.value, room, small(), FACT_LINES),
                        dim = r.dim }
    end
  end

  for _, name in ipairs(GROUPS) do
    local h = gfx.height(small_bold()) + 6

    for _, r in ipairs(out[name]) do h = h + #r.lines * line end

    tallest = math.max(tallest, h)
  end

  out.label_w, out.line = label_w, line
  return out, tallest + 2 * FACT_PAD_Y
end

local function facts_heading()
  local d, v, p = chosen_piece()

  if v then return "Partition " .. ((v.partition or 0) + 1) end
  if p and p.free then return p.unread and "Not read" or "Free space" end
  return d and "Drive" or ""
end

function facts:draw(g)
  local d = current()

  if not d then return end

  ui.group_heading(g, 0, 0, self.w, L.group, facts_heading())

  local top = L.group + 8
  local ch = self.h - top
  local cw = self.w // 3
  local layout = fact_layout(cw)

  g:fill_round(0, top, self.w, ch, "sunken", L.card_r)
  g:frame_round(0, top, self.w, ch, "line_soft", L.card_r)

  for i, name in ipairs(GROUPS) do
    local x = (i - 1) * cw

    if i > 1 then g:fill(x, top + 1, 1, ch - 2, theme.line_soft) end

    local y = top + FACT_PAD_Y

    g:text(x + FACT_PAD_X, y, name, theme.text, nil, small_bold())
    y = y + gfx.height(small_bold()) + 6

    for _, r in ipairs(layout[name]) do
      if y + layout.line > top + ch then break end

      g:text(x + FACT_PAD_X, y, ui.fitted(r.label, layout.label_w - 8, small()),
             theme.text_dim, nil, small())

      for _, words in ipairs(r.lines) do
        g:text(x + FACT_PAD_X + layout.label_w, y, words,
               r.dim and theme.text_dim or theme.text, nil, small())
        y = y + layout.line
      end
    end
  end
end

--------------------------------------------------------------------------
-- The foot: how many drives, said once (`hig.md` 10), and the page's empty
-- state when there is nothing to show.
--------------------------------------------------------------------------

local foot = ui.view{ x = SIDE, y = H - FOOT, w = W - SIDE, h = FOOT }

function foot:draw(g)
  local own, plugged = 0, 0

  for _, d in ipairs(drives) do
    if d.internal then own = own + 1 else plugged = plugged + 1 end
  end

  g:fill(0, 0, self.w, 1, theme.line_soft)

  local words = ("%d %s plugged in, %d in the machine"):format(
    plugged, plugged == 1 and "drive" or "drives", own)

  g:text(self.w - 14 - gfx.measure(words, small()), (self.h - gfx.height(small())) // 2,
         words, theme.text_dim, nil, small())
end

local empty = ui.view{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head - FOOT }

function empty:draw(g)
  if #drives == 0 then ui.empty(g, 0, 0, self.w, self.h, "No drives") end
end

--------------------------------------------------------------------------
-- Where everything goes: worked out again when the window is resized and
-- when the facts' height changes with what is chosen.
--------------------------------------------------------------------------

local function place()
  local px, pw = SIDE + PAGE_SIDE, W - SIDE - 2 * PAGE_SIDE
  local y = L.head + PAGE_TOP

  side_ground.h = H
  side.h = H - L.head - 4
  header.w = W - SIDE
  foot.y, foot.w = H - FOOT, W - SIDE
  empty.w, empty.h = W - SIDE, H - L.head - FOOT

  map.x, map.y, map.w = px - RING, y, pw + 2 * RING
  map.h = L.group + 8 + MAP_H + 2 * RING
  y = y + map.h - RING + PART_GAP

  local _, fh = fact_layout(pw // 3)
  local facts_h = L.group + 8 + fh
  local d = current()
  local want = THEAD + math.max(1, d and #d.volumes or 1) * ROW + 1
  local bottom = H - FOOT - PAGE_TOP
  local room = bottom - y - PART_GAP - facts_h

  rows.x, rows.y, rows.w = px, y, pw
  rows.h = math.max(THEAD + 2 * ROW + 1, math.min(want, room))
  y = y + rows.h + PART_GAP

  facts.x, facts.y, facts.w = px, y, pw
  facts.h = math.max(L.group + 8 + 40, math.min(facts_h, bottom - y))

  local none = d == nil

  map.hidden, rows.hidden, facts.hidden = none, none, none
  -- "No drives" covers the page, and later views are hit first: shown,
  -- it took every press meant for the map and the rows under it.
  empty.hidden = not none
end

function win:on_resize(w, h)
  W, H = w, h
  place()
end

--------------------------------------------------------------------------
-- Reading the drives, once when the window opens, on Refresh, and when a
-- drive comes or goes - never in a paint.
--------------------------------------------------------------------------

local function load()
  drives = ordered(drivelist.drives({ usb = true, held = true }))
  pieces = {}

  for _, d in ipairs(drives) do pieces[d.id] = drivelist.pieces(d) end

  if not current() then
    -- What is plugged in first, as the drawing chooses it: the drive a
    -- person came to look at is rarely the machine's own.
    local plugged

    for _, d in ipairs(drives) do
      if not d.internal and not plugged then plugged = d end
    end

    local d = plugged or drives[1]

    chosen = d and d.id or nil
    pick = d and first_pick(d) or 1
    first_row = 1
  elseif pick > #(pieces[chosen] or {}) then
    pick = first_pick(current())
  end

  side.items = side_items()
  side.selected = chosen
end

-- Said each time the page changes, for whoever reads the log - and for the
-- suite holding D1, which checks every fact the page shows.
function say_chosen()
  local d, v, p = chosen_piece()

  header.title = d and d.name or "Drives"
  header.sub = d and sub_line(d) or nil

  local opens = v and drivelist.opens(v)

  open.disabled = not opens or nil

  place()

  if not d then return end

  local words = {}

  for _, q in ipairs(pieces[d.id] or {}) do
    local name, sub = piece_words(q)

    words[#words + 1] = name .. " (" .. sub .. ")"
  end

  print(("drives: showing %s, %s, %d partition(s); map %s; chosen %s"):format(
    d.name, sub_line(d), #d.volumes, table.concat(words, ", "),
    v and ("partition " .. ((v.partition or 0) + 1)) or (p and p.free and "free space" or "none")))

  for _, r in ipairs(drivelist.details(d, v, p and p.free and p or nil)) do
    print(("drives: fact %s|%s|%s"):format(r.group, r.label, r.value))
  end

  -- Each row of the list as it reads, and where the list is, for whoever
  -- presses one.
  for i, row in ipairs(d.volumes) do
    print(("drives: row %d %s|%s|%s"):format(i, drivelist.title(row), row.filesystem,
                                             kosmos_state(row).text))
  end

  print(("drives: rows at %d,%d %dx%d, a row %d under a head of %d"):format(
    rows.x, rows.y, rows.w, rows.h, ROW, THEAD))
end

function refresh()
  load()
  say_chosen()
  win:paint()
end

--------------------------------------------------------------------------
-- What can be done: Open in Tracker, Copy Details, Refresh - and the rest
-- drawn and greyed.
--------------------------------------------------------------------------

function open_in_tracker()
  local _, v = chosen_piece()

  if not v or not drivelist.opens(v) then
    win:notice(v and drivelist.why_closed(v) or "Choose a partition Kosmos reads")
    return
  end

  local reply, why = fs.send("/Running/wm", { type = "launch", program = "tracker",
                                              args = files.quote(drivelist.path(v)) })

  if reply then
    print("drives: opened " .. drivelist.path(v) .. " in Tracker")
  else
    win:notice("Tracker would not open: " .. tostring(why))
  end
end

function copy_details()
  local d, v, p = chosen_piece()

  if not d then return false end

  local text = drivelist.details_text(d, v, p and p.free and p or nil)
  local taken, why = wmproto.copy(text)

  if not taken then
    win:notice("The clipboard did not take it: " .. tostring(why))
    return false
  end

  print(("drives: copied the details of %s, %d characters"):format(d.name, #text))
  return true
end

-- Control-C, from the keys or the kit's Edit rows, copies the details.
function win:on_edit(kind)
  if kind == "copy" then return copy_details() end
  return false
end

function win:edit_can(kind)
  return kind == "copy" and current() ~= nil
end

--
-- **Why a command is greyed**, beyond its not being built yet: the drive
-- is the machine's own (Q3: read only in this window), a partition on it
-- is one Kosmos stands on, or - for New Partition - it has no free space.
--
local function drive_refusal(d)
  if not d then return "no drive" end
  if d.internal then return "the machine's own disk" end

  for _, v in ipairs(d.volumes) do
    local held = drivelist.held_path(v)

    if held then return "it holds " .. held end
  end

  return nil
end

function menu_items()
  local d, v = chosen_piece()
  local refusal = drive_refusal(d)
  local part = refusal or (not v and "no partition chosen") or nil
  local free = false

  for _, p in ipairs(d and pieces[d.id] or {}) do
    if p.usable then free = true end
  end

  return {
    { heading = true, text = "Partition" },
    { text = "New Partition\u{2026}", disabled = true,
      hint = refusal or (not free and "no free space") or nil },
    { text = "Resize\u{2026}", disabled = true, hint = part },
    { text = "Format\u{2026}", disabled = true, hint = part or "Ctrl F" },
    { text = "Rename\u{2026}", disabled = true, hint = part },
    { text = "Delete Partition\u{2026}", disabled = true, hint = part or "Delete" },
    { heading = true, text = "Drive" },
    { text = "Erase Drive\u{2026}", disabled = true, hint = refusal },
    { text = "New Partition Table\u{2026}", disabled = true, hint = refusal },
    { text = "Eject", disabled = true, hint = refusal or "Ctrl E" },
    { heading = true, text = "Show" },
    { text = "Open in Tracker", line = nil, hint = "Ctrl O",
      disabled = not (v and drivelist.opens(v)) or nil,
      on_choose = function() open_in_tracker() end },
    { text = "Copy Details", hint = "Ctrl C", disabled = (d == nil) or nil,
      on_choose = function() copy_details() end },
    { text = "Refresh", hint = "Ctrl R", on_choose = function() refresh() end },
    ui.shortcuts_foot(),
  }
end

-- The drawing's keys: Control-O opens, Control-R reads the drives again.
function win:on_key(c)
  if c == 15 then open_in_tracker() return true end         -- Ctrl O
  if c == 18 then refresh() return true end                 -- Ctrl R
  return false
end

for _, v in ipairs({ side_ground, side, header, map, rows, facts, empty, foot }) do
  win:add(v)
end

--
-- Plugged in and pulled out: asked again every two seconds, which is two
-- servers answering what they already hold - nothing is read off a stick.
-- The drive server has no watch to tell a window yet (`hig.md` 15 wants
-- one).
--
local watcher = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local looked = sys.ticks()
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local function shape(list)
  local out = {}

  for _, d in ipairs(list) do out[#out + 1] = d.id .. "=" .. d.name .. "/" .. #d.volumes end
  table.sort(out)
  return table.concat(out, "|")
end

function watcher:tick()
  if sys.ticks() - looked < 2 * counter_hz then return end

  looked = sys.ticks()

  if shape(drivelist.drives()) ~= shape(drives) then refresh() end
end

win:add(watcher)

load()

-- Said once, as a window's first facts are, for whoever reads the log.
print(("drives: %d drive(s): %s"):format(#drives, (function()
  local names = {}
  for _, d in ipairs(drives) do
    names[#names + 1] = ("%s, %s, %d volume(s)"):format(d.name, files.size(d.bytes),
                                                         #d.volumes)
  end
  return #names > 0 and table.concat(names, "; ") or "none"
end)()))

say_chosen()
win:focus_on(side)
win:run()
