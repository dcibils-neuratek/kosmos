-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/archive: what a ZIP holds, as a list, for `preview.lua`. Only its
-- directory is read, so a large archive is as quick as a small one.

local clock = use("/Kosmos/Libraries/clock.lua")
local files = use("/Kosmos/Libraries/files.lua")
local types = use("/Kosmos/Libraries/filetypes.lua")
local ui    = use("/Kosmos/Libraries/ui.lua")
local zip   = use("/Kosmos/Libraries/zip.lua")
local theme = ui.theme

local ROW = ui.metrics.row
local LEFT, STEP = 14, 20       -- the list's edge, and how far a folder's are in
local ARROW, ICON = 16, 24      -- the room of a folder's arrow, and of an icon
local NAME, SIZE, KIND, WHEN = 420, 90, 150, 150        -- the columns' widths

local viewer = {}

-- An entry's date in words, or nil.
local function changed(e)
  local month = e.month and clock.FULL_MONTHS[e.month]

  return month and ("%d %s %d"):format(e.day, month, e.year) or nil
end

-- The entries as a tree of folders. A folder is there whether or not the
-- archive has an entry for it. In a folder, folders come first and then
-- files, by name.
function viewer.tree(entries)
  local root = { kids = {}, by = {} }

  local function folder(names, last)
    local at = root

    for i = 1, last do
      local kid = at.by[names[i]]

      if not kid then
        kid = { name = names[i], dir = true, kind = "directory", kids = {}, by = {} }
        at.by[names[i]], at.kids[#at.kids + 1] = kid, kid
      end

      at = kid
    end

    return at
  end

  for _, e in ipairs(entries) do
    local names = {}

    for part in e.name:gmatch("[^/]+") do names[#names + 1] = part end

    if e.dir then
      folder(names, #names)
    elseif #names > 0 then
      local at = folder(names, #names - 1)

      at.kids[#at.kids + 1] = { name = names[#names], kind = "file", size = e.usize,
                                changed = changed(e) }
    end
  end

  local function sort(at)
    table.sort(at.kids, function(a, b)
      if (a.dir or false) ~= (b.dir or false) then return a.dir or false end
      return a.name:lower() < b.name:lower()
    end)

    for _, kid in ipairs(at.kids) do
      if kid.dir then sort(kid) end
    end
  end

  sort(root)
  return root
end

-- The tree as the rows to draw: `{ name, depth, dir, shut, size, changed }`.
-- What is in a `shut` folder is left out.
function viewer.rows(tree)
  local rows = {}

  local function walk(at, depth)
    for _, kid in ipairs(at.kids) do
      kid.depth = depth
      rows[#rows + 1] = kid
      if kid.dir and not kid.shut then walk(kid, depth + 1) end
    end
  end

  walk(tree, 0)
  return rows
end

function viewer.open(view, path, _, place)
  local entries, why = zip.entries(path)

  if not entries then return nil, "it would not open: " .. tostring(why) end

  local tree = viewer.tree(entries)
  local rows = viewer.rows(tree)
  local count, bytes, top = 0, 0, 0

  for _, e in ipairs(entries) do
    if not e.dir then count, bytes = count + 1, bytes + e.usize end
  end

  -- Tracker's own columns. In a narrow view the date goes first and then
  -- the kind, so a name keeps its room.
  local cols

  local function lay()
    local room = view.w - LEFT - ui.SCROLL_W - 2 - SIZE
    local kind = room - KIND >= 180
    local when = kind and room - KIND - WHEN >= 200

    cols = ui.columns{ columns = {
      { key = "name", title = "Name", always = true,
        w = math.max(120, math.min(NAME, room - (kind and KIND or 0) - (when and WHEN or 0))) },
      { key = "size", title = "Size", w = SIZE, align = "right" },
      { key = "kind", title = "Kind", w = KIND, hidden = not kind },
      { key = "changed", title = "Changed", w = WHEN, hidden = not when },
    } }
  end

  local o = { facts = { count == 1 and "1 file" or count .. " files", files.size(bytes) .. " unpacked" } }

  local function shown() return math.max(1, view.h // ROW - 1) end
  local function hold() top = math.max(0, math.min(#rows - shown(), top)) end

  lay()
  if place then top = math.floor(place) end

  function o:place() return top end
  function o:resized() lay() end

  function o:scroll(by)
    top = top + (by < 0 and math.min(-1, by // ROW) or math.max(1, by // ROW))
    hold()
    return true
  end

  function o:wheel(turns)
    top = top - turns * ui.WHEEL_ROWS
    hold()
    return true
  end

  function o:mouse(action, x, y)
    if action == "press" and y < ROW and cols:press(x) or action == "move" and cols:move(x)
       or action == "release" and cols:release() then
      return true
    end

    local to = ui.scrollbar_mouse(view, action, x, y, view.w, view.h, #rows, shown(), top + 1)

    if to then
      top = to - 1
    elseif action == "press" and y >= ROW then
      local r = rows[top + y // ROW]

      if r and r.dir then
        r.shut = not r.shut
        rows = viewer.rows(tree)
        print(("preview: %s %s"):format(r.shut and "shut" or "opened", r.name))
      end
    end

    hold()
    return true
  end

  local cell = {}

  function o:draw(g)
    local right = view.w - (#rows > shown() and ui.SCROLL_W + 2 or 0)

    hold()
    g:fill(0, 0, view.w, view.h, theme.sunken)
    cols:headings(g, LEFT, 0, ROW, right, theme.sunken)
    g:fill(0, ROW - 1, view.w, 1, theme.line_soft)

    for i = 1, shown() + 1 do
      local r = rows[top + i]

      if not r then break end

      local y, mid = i * ROW, i * ROW + ROW // 2
      local ty, x = y + (ROW - gfx.height()) // 2, LEFT + r.depth * STEP
      local bg = theme.sunken

      if (top + i) % 2 == 0 then
        bg = theme.mix(theme.sunken, theme.window, 300)
        g:fill(0, y, right, ROW, bg)
      end

      if r.dir and r.shut then
        g:triangle(x + 2, mid - 4, x + 2, mid + 4, x + 7, mid, theme.text_dim)
      elseif r.dir then
        g:triangle(x, mid - 2, x + 8, mid - 2, x + 4, mid + 3, theme.text_dim)
      end

      files.icon(g, x + ARROW, y + (ROW - 16) // 2, r, nil, 16)

      cell.right, cell.indent = right, x - LEFT + ARROW + ICON
      cols:cell(g, "name", ty, r.name, theme.text, bg, cell)
      cell.indent = nil
      cols:cell(g, "size", ty, r.dir and (#r.kids == 1 and "1 item" or #r.kids .. " items")
                               or files.size(r.size), theme.text_dim, bg, cell)
      cols:cell(g, "kind", ty, types.describe(r.name, r), theme.text_dim, bg, cell)
      cols:cell(g, "changed", ty, r.changed or "", theme.text_dim, bg, cell)
    end

    cols:guide(g, 1, view.h - 1)
    ui.scrollbar(g, view.w, view.h, #rows, shown(), top + 1)
  end

  function o:close() end

  return o
end

return viewer
