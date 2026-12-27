-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Choosing a model: every one of this computer's and of the services added,
-- in one list (`docs/xavierclient.html`, Choosing a model).
--
--   local p = picker.open(win, { x =, y =, w =, h =, on = ref, here = { { ref =, name =, holds = } },
--                                choose = function(row) end, closed = function() end })
--   p:close()
--
-- `ref` is `modelservices.lua`'s name for a model. The list is drawn from the
-- disk at once and asked for again in the window's worker.

local ui = use("/Kosmos/Libraries/ui.lua")
local services = use("/Kosmos/Libraries/modelservices.lua")
local theme = ui.theme

local picker = {}

local LIB = "/Kosmos/Libraries/modelservices.lua"
local FIND, TABS, HEAD, ROW = 44, 40, 28, 32
local MANY = 1000

local COLOUR, NAME = {}, {}

for _, s in ipairs(services.ALL) do COLOUR[s.id], NAME[s.id] = s.colour, s.name end

function picker.colour(ref) return COLOUR[services.split(ref)] end

local function held(n)
  n = tonumber(n) or 0

  if n >= 1e6 then return ("%gM"):format(math.floor(n / 1e5) / 10) end
  if n >= MANY then return ("%dK"):format(n // MANY) end
  return n > 0 and tostring(math.floor(n)) or ""
end

local function dollars(n)
  if n == math.floor(n) then return ("$%d"):format(n) end
  return ("$%.2f"):format(n)
end

local function price(row)
  if services.split(row.ref) == "here" then return "free" end
  if not row.reading or not row.writing then return "" end
  return dollars(row.reading) .. " / " .. dollars(row.writing)
end

function picker.open(win, spec)
  local p = ui.view{ x = spec.x, y = spec.y, w = spec.w, h = spec.h, name = "Models",
                     follow = { "left", "right", "bottom" } }
  local find = ui.field{ x = 8, y = 7, w = spec.w - 16, h = 30, icon = "search", bare = true, name = "Search models",
                         hint = "Search models", follow = { "left", "right", "top" }, leaves_escape = true }
  local rows = ui.view{ x = 0, y = FIND + TABS + HEAD, w = spec.w, h = spec.h - FIND - TABS - HEAD - 6,
                        follow = { "left", "right", "top", "bottom" } }
  local starred = services.starred()
  local tab, top, shown, places, asked = "all", 1, {}, {}, ""
  local at = 1

  local function filter()
    local words = find.text:lower()
    local out, stars = {}, {}

    for _, from in ipairs{ spec.here, services.models() } do
      for _, r in ipairs(from) do
        local id = services.split(r.ref)

        if (tab == "all" or tab == id)
           and ((r.name or "") .. " " .. NAME[id] .. " " .. r.ref):lower():find(words, 1, true) then
          local to = starred[r.ref] and stars or out

          to[#to + 1] = r
        end
      end
    end

    shown = table.move(out, 1, #out, #stars + 1, stars)
    top, at, rows.items = 1, 1, shown

    for i, r in ipairs(shown) do
      if r.ref == spec.on and words == "" then at = i end
    end

    win.dirty = true
  end

  local function fits() return math.max(1, rows.h // ROW) end

  local function move(to)
    at = math.max(1, math.min(to, #shown))
    top = math.max(1, math.max(at - fits() + 1, math.min(top, at)))
    win.dirty = true
  end

  function p:close()
    win:remove(p)
    if spec.closed then spec.closed() end
    win.dirty = true
  end

  local function choose(r)
    if not r then return end
    p:close()
    spec.choose(r)
  end

  -- Where Sees, Holds, Price and the star begin.
  local function columns(w) return w - 322, w - 229, w - 148, w - 36 end

  function p:draw(g)
    g:fill_round(0, 0, self.w, self.h, theme.sunken, theme.radius.card)
    g:frame_round(0, 0, self.w, self.h, theme.line, theme.radius.card)
    g:fill(0, FIND, self.w, 1, theme.line_soft)

    local x, words = 10, { { "all", "All" } }
    local lh = gfx.height("ui")

    for _, s in ipairs(services.ALL) do words[#words + 1] = { s.id, s.name } end

    places = {}

    for _, t in ipairs(words) do
      local w = gfx.measure(t[2], "ui") + 20

      if t[1] == tab then g:fill_round(x, FIND + 8, w, 26, theme.line_soft, theme.radius.control) end
      g:text(x + 10, FIND + 8 + (26 - lh) // 2, t[2], t[1] == tab and theme.text or theme.text_dim, nil, "ui")
      places[#places + 1] = { x, x + w, t[1] }
      x = x + w + 2
    end

    local sees, holds, cost = columns(self.w)
    local y = FIND + TABS + (HEAD - lh) // 2

    g:text(38, y, "Name", theme.text_dim, nil, "ui")
    g:text(sees, y, "Sees", theme.text_dim, nil, "ui")
    g:text(holds, y, "Holds", theme.text_dim, nil, "ui")
    g:text(cost, y, "Price", theme.text_dim, nil, "ui")
  end

  function p:mouse(action, x, y)
    if action == "press" and y >= FIND and y < FIND + TABS then
      for _, t in ipairs(places) do
        if x >= t[1] and x < t[2] then tab = t[3] filter() end
      end
    end

    return true
  end

  function rows:draw(g)
    local sees, holds, cost, star = columns(self.w)
    local lh = gfx.height("ui")

    for i = top, math.min(#shown, top + fits() - 1) do
      local r, y = shown[i], (i - top) * ROW
      local on = i == at
      local ink, dim = on and theme.text_on or theme.text, on and theme.text_on or theme.text_dim

      if on then g:fill_round(6, y, self.w - 12, ROW, theme.accent, theme.radius.control) end

      g:fill_round(15, y + (ROW - 9) // 2, 9, 9, on and theme.text_on or picker.colour(r.ref), 4)
      y = y + (ROW - lh) // 2
      g:text(38, y, ui.fitted(r.name, sees - 50, "ui"), ink, nil, "ui")
      g:text(sees, y, r.pictures and "pictures" or "words", dim, nil, "ui")
      g:text(holds, y, held(r.holds), dim, nil, "ui")
      g:text(cost, y, ui.fitted(price(r), star - cost - 6, "ui"), dim, nil, "ui")
      g:line_icon(star, y + (lh - 15) // 2, starred[r.ref] and "starred" or "star", dim)
    end

    if #shown == 0 then
      g:text(38, 8, find.text ~= "" and "Nothing found." or asked, theme.text_dim, nil, "ui")
    end
  end

  function rows:mouse(action, x, y)
    if action ~= "press" then return true end

    local r = shown[top + y // ROW]
    local _, _, _, star = columns(self.w)

    if r and x >= star - 6 then
      starred[r.ref] = not starred[r.ref] or nil
      win.dirty = true
      win:ask_with(LIB, "star", { r.ref, starred[r.ref] }, function() end)
    else
      choose(r)
    end

    return true
  end

  function rows:wheel(n)
    top = math.max(1, math.min(top - n * ui.WHEEL_ROWS, #shown - fits() + 1))
    win.dirty = true
    return true
  end

  -- For a script, a list as the kit's are: read, and chosen from by name.
  rows.control, rows.name = "list", "Models"

  function rows.row_name(r) return r.name end
  function rows:chosen_items() return { shown[at] } end
  function rows:choose(found) choose(found[1]) end

  local edit = find.key

  function find:key(c)
    if c == -1 then move(at - 1) return true end
    if c == -2 then move(at + 1) return true end
    if c == 10 or c == 13 then choose(shown[at]) return true end

    return edit(self, c)
  end

  find.on_change = filter           -- at every edit
  p:add(find)
  p:add(rows)
  win:add(p)
  filter()
  win:focus_on(find)

  -- The first row's top on the window, for a test's pointer.
  function p:first_row() return p.x + 38, p.y + rows.y, ROW, shown end

  asked = "Looking\u{2026}"
  win:ask_with(LIB, "refresh_models", nil, function(n, why)
    asked = why and tostring(why) or "No models. Add a service in Services."
    print("xavier: models listed, " .. tostring(n or why))
    if p.parent then
      local was = shown[at]

      filter()
      if was then for i, r in ipairs(shown) do if r.ref == was.ref then move(i) end end end
    end
  end)

  return p
end

return picker
