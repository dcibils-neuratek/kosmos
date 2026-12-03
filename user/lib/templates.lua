-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The templates a new document can start from, and the window that chooses
-- one (`docs/office.md` O4, drawn in `docs/write.html`).
--
--   local templates = use("/Kosmos/Libraries/templates.lua")
--   templates.list("write")        -- { { name, path, mine } ... }, Blank first
--   local win = templates.choose("write", function(path, t) ... end,
--                                { draw = function(text) return surface end })
--   if win then win:run() end
--
-- **A template is an ordinary document** in a folder: the system's, read
-- only, in `/Kosmos/Templates/<app>/`, and a person's in
-- `/Home/Templates/<app>/`. A `.write` file is a template because of where
-- it is kept. Opening one makes a new, untitled copy - which is the
-- application's to do, with the path it is handed - and saving a document
-- into `/Home/Templates/<app>/` makes one. Nothing new to parse, and no
-- format of its own.
--
-- **One window for the three office applications**: a grid of previews,
-- the name under each, Blank first. A preview is the `preview.png` the file
-- carries (`docfile.preview`); a file with none - the system's, which the
-- build makes on a machine that cannot draw a page, and anything saved
-- before previews - is drawn here by the application's `opts.draw`, handed
-- the document's text, since only the application knows what a page is.
--
-- **The window never waits**: the folders are listed and each file is read
-- on the window's worker (`win:ask_with`, `docs/nowait.md`), and the grid
-- draws what it has - a blank page where a preview has not arrived yet.

local templates = {}

templates.SYSTEM = "/Kosmos/Templates"
templates.MINE = "/Home/Templates"

-- What each application's documents end in.
templates.EXTENSION = { write = ".write", present = ".present", sheets = ".sheets" }

-- The one every chooser shows first.
templates.BLANK = "Blank"

-- This file, for the worker to `use`.
local SELF = "/Kosmos/Libraries/templates.lua"

local function extension(app)
  local ext = templates.EXTENSION[app]

  if not ext then
    error(("templates: %q is not an application with templates"):format(tostring(app)), 3)
  end

  return ext
end

-- The two folders an application's templates are in: the system's, and the
-- person's.
function templates.folders(app)
  extension(app)
  return templates.SYSTEM .. "/" .. app, templates.MINE .. "/" .. app
end

--
-- **The order a chooser shows them in**, from the names in the two folders:
-- Blank first, then the system's, then the person's, each alphabetically
-- with case not counted. Only names ending in `ext`; a name is shown
-- without it. Pure, for the host's test.
--
function templates.order(system_names, mine_names, ext)
  local out = {}

  local function take(names, mine)
    local some = {}

    for _, n in ipairs(names or {}) do
      if type(n) == "string" and #n > #ext and n:sub(-#ext):lower() == ext then
        some[#some + 1] = { name = n:sub(1, -#ext - 1), file = n, mine = mine }
      end
    end

    table.sort(some, function(a, b)
      local blank_a = not mine and a.name == templates.BLANK
      local blank_b = not mine and b.name == templates.BLANK

      if blank_a ~= blank_b then return blank_a end
      if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
      return a.name < b.name
    end)

    for _, t in ipairs(some) do out[#out + 1] = t end
  end

  take(system_names, false)
  take(mine_names, true)

  return out
end

--
-- **`app`'s templates**, each `{ name, path, mine }`: a request to each
-- folder, so a window asks it from its worker. The person's folder is made
-- when it is not there, so Save As finds it to save a template into.
--
function templates.list(app)
  local ext = extension(app)
  local system, mine = templates.folders(app)

  if not fs.getattr(mine) then
    fs.send(templates.MINE, { type = "mkdir" })
    fs.send(mine, { type = "mkdir" })
  end

  local out = templates.order(fs.list(system) or {}, fs.list(mine) or {}, ext)

  for _, t in ipairs(out) do
    t.path = (t.mine and mine or system) .. "/" .. t.file
  end

  return out
end

--
-- **What a chooser shows of the file at `path`**, on the worker: `{ preview
-- = png }` when it carries one, else `{ text = document }` - the
-- document's text as the file holds it, for the application to draw - or
-- nil and why.
--
function templates.peek(path)
  local docfile = use("/Kosmos/Libraries/docfile.lua")
  local png = docfile.preview(path)

  if png then return { preview = png } end

  local text, why = use("/Kosmos/Libraries/zip.lua").read(path, docfile.DOCUMENT,
                                                          docfile.MOST)

  if not text then return nil, why end

  return { text = text }
end

--------------------------------------------------------------------------
-- The chooser.
--------------------------------------------------------------------------

local W, H = 620, 520
local PAD_X, PAD_Y = 20, 18      -- round the grid, as the drawing has it
local GAP = 16                   -- between cells
local COLS = 3
local CELL_W = (W - 2 * PAD_X - (COLS - 1) * GAP) // COLS
local PV_W, PV_H = 112, 158      -- a preview's box: an A4 page's shape
local CELL_H = PV_H + 44         -- the preview, its name and whose it is
local FOOT = 58                  -- Cancel and Create

local TITLES = { write = "Kosmos Write", present = "Kosmos Present", sheets = "Kosmos Sheets" }

--
-- **The chooser for `app`**: `on_chosen(path, template)` when one is
-- chosen - by Create, Return, or a second click on the one chosen - and
-- `opts.on_cancel()` when the window is closed without. `opts.draw(text)`
-- draws a document's first page from its text, as a surface the chooser
-- frees, for a file with no preview. Returns the window, for the caller to
-- `run`, as `panel.lua`'s are.
--
function templates.choose(app, on_chosen, opts)
  opts = opts or {}
  extension(app)

  local ui = use("/Kosmos/Libraries/ui.lua")
  local theme = ui.theme

  local win, err = ui.window{
    title = "New from Template", w = W, h = H, x = opts.x or 260, y = opts.y or 110,
  }

  if not win then return nil, err end

  local list = nil                 -- nil until the worker has listed them
  local chosen = 1
  local top = 0                    -- rows scrolled past
  local said = "Looking for templates\u{2026}"
  local named = "templates:" .. tostring(win.handle) .. ":"
  local shown = {}                 -- i -> { surface, w, h }
  local counted = { file = 0, drawn = 0, none = 0 }

  local grid_h = H - FOOT
  local rows_shown = math.max(1, (grid_h - PAD_Y + GAP) // (CELL_H + GAP))

  -- Cell `i`'s corner in the grid, scrolled.
  local function cell(i)
    local col, row = (i - 1) % COLS, (i - 1) // COLS
    return PAD_X + col * (CELL_W + GAP), PAD_Y + (row - top) * (CELL_H + GAP)
  end

  local function show_chosen()
    local row = (chosen - 1) // COLS

    if row < top then top = row end
    if row >= top + rows_shown then top = row - rows_shown + 1 end
  end

  local function free_all()
    for i, s in pairs(shown) do
      ui.lend_picture(named .. i, nil)
      s.surface:free()
    end

    shown = {}
  end

  -- A picture of a page, fitted inside the preview's box and kept at that
  -- size, so drawing it is a blit.
  local function keep(i, src)
    local sw, sh = src:size()
    local k = math.min(PV_W / sw, PV_H / sh)
    local w = math.max(1, math.floor(sw * k + 0.5))
    local h = math.max(1, math.floor(sh * k + 0.5))
    local ok, small = pcall(gfx.surface, { w = w, h = h })

    if not ok or not small then return end

    small:fill(0, 0, w, h, 0xffffffff)
    small:stretch(src, 0, 0, sw, sh, 0, 0, w, h, 255, true)
    shown[i] = { surface = small, w = w, h = h }
    ui.lend_picture(named .. i, small)
  end

  local function finish(i)
    local t = list and list[i]

    if not t then return end

    print(("templates: chose %s, %s"):format(t.name, t.path))
    win:close()
    free_all()

    if on_chosen then on_chosen(t.path, t) end
  end

  local function cancel()
    win:close()
    free_all()

    if opts.on_cancel then opts.on_cancel() end
  end

  local grid = ui.view{ x = 0, y = 0, w = W, h = grid_h }

  function grid:draw(g)
    if not list or #list == 0 then
      g:text(PAD_X, PAD_Y, said, theme.text_dim)
      return
    end

    for i, t in ipairs(list) do
      local x, y = cell(i)

      if y + CELL_H > 0 and y < grid_h then
        local px, py = x + (CELL_W - PV_W) // 2, y

        if i == chosen then
          g:fill_round(px - 5, py - 5, PV_W + 10, PV_H + 10, theme.accent, 6)
        end

        local s = shown[i]

        if s then
          local sx, sy = px + (PV_W - s.w) // 2, py + (PV_H - s.h) // 2

          g:fill(px, py, PV_W, PV_H, 0xff3a4150)
          g:lent(sx, sy, s.w, s.h, named .. i, s.w, s.h)
        else
          g:fill(px, py, PV_W, PV_H, 0xffffffff)
        end

        local label = ui.fitted(t.name, CELL_W)
        local whose = t.mine and "yours" or "Kosmos"

        g:text(x + (CELL_W - gfx.measure(label)) // 2, py + PV_H + 8, label, theme.text)
        g:text(x + (CELL_W - gfx.measure(whose)) // 2, py + PV_H + 26, whose,
               theme.text_dim)
      end
    end
  end

  -- A click on a template chooses it; on the one already chosen, opens it.
  function grid.on_click(_, x, y)
    for i in ipairs(list or {}) do
      local cx, cy = cell(i)

      if x >= cx and x < cx + CELL_W and y >= cy and y < cy + CELL_H then
        if i == chosen then
          finish(i)
        else
          chosen = i
          win.dirty = true
        end

        return
      end
    end
  end

  function grid:wheel(n)
    local rows = list and (#list + COLS - 1) // COLS or 0
    local most = math.max(0, rows - rows_shown)

    top = math.max(0, math.min(most, top + (n > 0 and 1 or -1)))
    win.dirty = true
    return true
  end

  win:add(grid)

  local bw = 100
  local create = ui.button{ x = W - PAD_X - bw, y = H - FOOT + 14, w = bw, h = 28,
                            text = "Create", go = true, name = "Create",
                            on_click = function() finish(chosen) end }
  local cancel_b = ui.button{ x = create.x - 12 - bw, y = create.y, w = bw, h = 28,
                              text = "Cancel", name = "Cancel", on_click = cancel }

  win:add(cancel_b)
  win:add(create)

  win.on_key = function(_, c)
    local keys = use("/Kosmos/Libraries/keys.lua")
    local n = list and #list or 0

    if c == keys.ESCAPE then
      cancel()
    elseif n == 0 then
      return false
    elseif c == 10 or c == keys.ENTER then
      finish(chosen)
    elseif c == keys.LEFT then
      chosen = math.max(1, chosen - 1)
    elseif c == keys.RIGHT then
      chosen = math.min(n, chosen + 1)
    elseif c == keys.UP then
      chosen = chosen > COLS and chosen - COLS or chosen
    elseif c == keys.DOWN then
      chosen = chosen + COLS <= n and chosen + COLS or chosen
    else
      return false
    end

    show_chosen()
    win.dirty = true
    return true
  end

  -- Where each one is in the window, for whoever drives it from outside: the
  -- middle of its preview.
  local function tell()
    local names, at = {}, {}

    for i, t in ipairs(list) do
      local x, y = cell(i)

      names[#names + 1] = t.name

      if y >= 0 and y + PV_H <= grid_h then
        at[#at + 1] = ("%s at %d,%d"):format(t.name, x + CELL_W // 2,
                                             (win.head_h or 0) + y + PV_H // 2)
      end
    end

    print(("templates: %s, %d to choose - %s"):format(app, #list, table.concat(names, ", ")))
    print("templates: " .. table.concat(at, "; "))
    print(("templates: Create at %d,%d"):format(create.x + create.w // 2,
                                               (win.head_h or 0) + create.y + create.h // 2))
  end

  local function previews_done()
    local d = counted.file + counted.drawn + counted.none

    if list and d == #list then
      print(("templates: %d previews, %d from the file, %d drawn here, %d none"):format(
            d, counted.file, counted.drawn, counted.none))
    end
  end

  -- Each file read on the worker, in order; its picture made when it comes.
  local function peek(i)
    win:ask_with(SELF, "peek", list[i].path, function(got, why)
      if win.closed then return end

      local src, drawn

      if got and got.preview then
        local ok, s = pcall(gfx.png, got.preview)
        src = ok and s or nil
      elseif got and got.text and opts.draw then
        local ok, s = pcall(opts.draw, got.text)
        src, drawn = ok and s or nil, true

        if not ok then print("templates: not drawn, " .. tostring(s)) end
      elseif not got then
        print(("templates: %s has no picture: %s"):format(list[i].name, tostring(why)))
      end

      if src then
        keep(i, src)
        src:free()
        if drawn then counted.drawn = counted.drawn + 1 else counted.file = counted.file + 1 end
      else
        counted.none = counted.none + 1
      end

      win.dirty = true
      previews_done()
    end)
  end

  win:ask_with(SELF, "list", app, function(got, why)
    if win.closed then return end

    if not got then
      said = "No templates: " .. tostring(why)
      list = {}
    else
      list = got
      said = #list == 0 and ("No templates for " .. (TITLES[app] or app)) or nil
    end

    win.dirty = true

    if #list > 0 then
      tell()
      for i in ipairs(list) do peek(i) end
    end
  end)

  -- Closed by its box rather than a button: the pictures given back.
  local run = win.run

  function win:run()
    run(self)
    free_all()
  end

  return win
end

return templates
