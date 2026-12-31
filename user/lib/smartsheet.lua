-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- The sheet that makes and edits a smart playlist, and the words of its
-- rules (`docs/player.html`, section 8). The rules themselves are the
-- Library kit's (`library.lua`, `Library:smart`).
--
--   local s = smartsheet.open{ win = win, lib = lib, name = "Hi-Res", rule = r,
--                              done = function(name, rule) end,   -- true, or nil and why
--                              closed = function() end }
--   s.tick()    -- on the window's clock: counts the songs that match
--   s.close()

local smartsheet = {}

-- The fields offered, as a person reads them. `scale` turns what is typed
-- into what the library holds.
smartsheet.FIELDS = {
  { "artist", "Artist", kind = "text" },
  { "album", "Album", kind = "text" },
  { "title", "Title", kind = "text" },
  { "genre", "Genre", kind = "text" },
  { "composer", "Composer", kind = "text" },
  { "format", "Format", kind = "text" },
  { "year", "Year", kind = "number" },
  { "rate", "Sample rate", kind = "number", scale = 1000, unit = "kHz" },
  { "bits", "Bit depth", kind = "number" },
  { "rating", "Rating", kind = "number" },
  { "plays", "Plays", kind = "number" },
  { "skips", "Skips", kind = "number" },
  { "played", "Last played", kind = "date", unit = "days" },
  { "added", "Date added", kind = "date", unit = "days" },
  { "playlist", "Playlist", kind = "playlist" },
  { "lossless", "Lossless", kind = "flag" },
  { "compilation", "Compilation", kind = "flag" },
}

local OPS = {
  text = { { "is", "is" }, { "is_not", "is not" }, { "contains", "contains" },
           { "lacks", "does not contain" }, { "starts", "starts with" } },
  number = { { "is", "is" }, { "is_not", "is not" }, { ">=", "is at least" },
             { "<=", "is at most" }, { ">", "is more than" }, { "<", "is less than" } },
  date = { { "in_last", "in the last" }, { "not_in_last", "not in the last" } },
  playlist = { { "in", "is in" }, { "not_in", "is not in" } },
  flag = { { "yes", "yes" }, { "no", "no" } },
}

local ORDERS = {
  { "added-", "most recently added" }, { "played-", "most recently played" },
  { "plays-", "most played" }, { "rating-", "highest rated" },
  { "artist+", "artist" }, { "title+", "title" },
}

smartsheet.MOST = 7              -- rules on one sheet

local function field_of(id)
  for _, f in ipairs(smartsheet.FIELDS) do
    if f[1] == id then return f end
  end

  return nil
end

local function op_words(kind, op)
  for _, o in ipairs(OPS[kind] or {}) do
    if o[1] == op then return o[2] end
  end

  return nil
end

-- One rule as a line of the sheet: `{ field, op, value }`, or nil for one
-- the sheet has no line for.
local function line_of(rule)
  local f = not rule.rules and field_of(rule.field)

  if not f then return nil end

  if f.kind == "flag" then
    return { field = f[1], op = (rule.op == "is") == rule.value and "yes" or "no", value = "" }
  end

  if not op_words(f.kind, rule.op) then return nil end

  local v = rule.value

  if f.scale then v = v / f.scale end
  if math.type(v) == "float" and v == math.floor(v) then v = math.floor(v) end

  return { field = f[1], op = rule.op, value = tostring(v) }
end

-- A rule in words: "Sample rate is at least 88.2 kHz".
function smartsheet.words(rule)
  if rule.rules then
    local out = {}

    for i, r in ipairs(rule.rules) do out[i] = smartsheet.words(r) end
    return table.concat(out, rule.match == "any" and ", or " or ", and ")
  end

  local line = line_of(rule)

  if not line then return ("%s %s"):format(tostring(rule.field), tostring(rule.op)) end

  local f = field_of(line.field)

  return (("%s %s %s %s"):format(f[2], op_words(f.kind, line.op), line.value,
                                  f.unit or ""):gsub("%s+$", ""))
end

--
-- What the sheet shows of a rule: `match`, `lines` - a rule with no line of
-- its own is kept whole, as `{ whole = rule }` - `limited`, `limit`,
-- `order`, `live` and `here`.
--
function smartsheet.read(rule)
  local rules = rule and (rule.rules or { rule }) or {}
  local st = {
    match = rule and rule.match or "all", lines = {},
    limited = rule ~= nil and rule.limit ~= nil,
    limit = tostring(rule and rule.limit or 25),
    order = rule and rule.by and rule.by .. (rule.descending and "-" or "+") or "artist+",
    live = not (rule and rule.frozen), here = rule and rule.here or false,
  }

  for i, r in ipairs(rules) do st.lines[i] = line_of(r) or { whole = r } end
  if not rule then
    st.lines[1] = { field = "genre", op = "is", value = "" }
    st.order = "added-"
  end

  return st
end

-- The rule the sheet says, or nil and why it is not one yet.
function smartsheet.write(st)
  local rule = { match = st.match, rules = {}, here = st.here or nil,
                 by = st.order:sub(1, -2), descending = st.order:sub(-1) == "-" }

  for i, line in ipairs(st.lines) do
    local r = line.whole

    if not r then
      local f = field_of(line.field)
      local value = line.value:match("^%s*(.-)%s*$")

      if f.kind == "flag" then
        r = { field = f[1], op = "is", value = line.op == "yes" }
      elseif value == "" then
        return nil, ("%s needs a value."):format(f[2])
      elseif f.kind == "number" or f.kind == "date" then
        local n = tonumber(value)

        if not n then return nil, ("%s takes a number."):format(f[2]) end
        if f.scale then n = math.floor(n * f.scale + 0.5) end
        r = { field = f[1], op = line.op, value = n }
      else
        r = { field = f[1], op = line.op, value = value }
      end
    end

    rule.rules[i] = r
  end

  if #rule.rules == 0 then return nil, "A smart playlist needs a rule." end

  if st.limited then
    rule.limit = math.tointeger(tonumber(st.limit))
    if not rule.limit or rule.limit < 1 then return nil, "The limit must be a number of songs." end
  end

  return rule
end

--------------------------------------------------------------------------
-- The sheet.
--------------------------------------------------------------------------

function smartsheet.open(o)
  local ui = use("/Kosmos/Libraries/ui.lua")
  local win, lib = o.win, o.lib
  local st = smartsheet.read(o.rule)
  local handle, fields = {}, {}
  local name_text, counted, view, count_label = o.name or "", nil, nil, nil
  local W, LEFT, LINE = 640, 18, 39

  -- What was typed, into the state.
  local function collect()
    name_text = fields.name.text
    if fields.limit then st.limit = fields.limit.text end

    for i, f in pairs(fields.values) do
      if st.lines[i] then st.lines[i].value = f.text end
    end
  end

  function handle.close()
    if view then view:close() end
    view = nil
    if o.closed then o.closed() end
    win.dirty = true
  end

  local function save()
    collect()

    local rule, why = smartsheet.write(st)

    if rule and not st.live then
      rule.frozen = {}
      for i, s in ipairs(lib:smart(rule)) do rule.frozen[i] = s.path end
    end

    local ok = rule

    if rule then ok, why = o.done(name_text, rule) end
    if ok then return handle.close() end

    -- Said until something on the sheet changes.
    handle.tick()
    count_label.text, count_label.color = tostring(why), "bad"
    print("smartsheet: not kept: " .. count_label.text)
    win.dirty = true
  end

  local build

  -- Changes the state and draws the sheet again from it.
  local function change(act)
    return function(...)
      collect()
      act(...)
      build()
    end
  end

  local function add_line(s, i, line, y)
    if line.whole then
      local words = smartsheet.words(line.whole)

      s:put(ui.label{ x = LEFT, y = y + (31 - gfx.height("ui")) // 2, w = W - 2 * LEFT - 40,
                      h = gfx.height("ui"), role = "ui",
                      text = ui.fitted(words, W - 2 * LEFT - 40, "ui") })
    else
      local f = field_of(line.field)

      s:put(ui.dropdown{ x = LEFT, y = y, w = 150, choices = smartsheet.FIELDS, value = line.field,
                         name = "Field " .. i, on_change = change(function(_, v)
        local kind = field_of(v).kind

        if kind ~= f.kind then line.op, line.value = OPS[kind][1][1], "" end
        line.field = v
      end) })
      s:put(ui.dropdown{ x = LEFT + 158, y = y, w = 150, choices = OPS[f.kind], value = line.op,
                         name = "Test " .. i,
                         on_change = function(_, v) line.op = v end })

      local x, w = LEFT + 316, W - 2 * LEFT - 316 - 34

      if f.kind == "playlist" then
        local lists = {}

        for n, name in ipairs(lib:playlists()) do lists[n] = { name, name } end
        if line.value == "" and lists[1] then line.value = lists[1][1] end

        s:put(ui.dropdown{ x = x, y = y, w = w, choices = lists, value = line.value,
                           name = "Value " .. i, on_change = function(_, v) line.value = v end })
      elseif f.kind ~= "flag" then
        local unit = f.unit and gfx.measure(f.unit, "ui") + 8 or 0
        local field = ui.field{ x = x, y = y, w = w - unit, h = 31, text = line.value,
                                name = "Value " .. i, on_enter = save }

        fields.values[i] = s:put(field) or field

        if f.unit then
          s:put(ui.label{ x = x + w - unit + 8, y = y + (31 - gfx.height("ui")) // 2, w = unit,
                          h = gfx.height("ui"), text = f.unit, role = "ui", color = "text_dim" })
        end
      end
    end

    s:put(ui.button{ x = W - LEFT - 27, y = y + 2, w = 27, h = 27, text = "", icon = "minus",
                     name = "Remove rule " .. i,
                     on_click = change(function() table.remove(st.lines, i) end) })
  end

  -- Words at `x`, in the middle of a control 31 tall at `y`; where they end.
  local function words(s, x, y, text)
    local w = gfx.measure(text, "ui")

    s:put(ui.label{ x = x, y = y + (31 - gfx.height("ui")) // 2, w = w + 2, h = gfx.height("ui"),
                    text = text, role = "ui" })
    return x + w + 8
  end

  function build()
    if view then view:close() end

    local s = ui.sheet{ title = o.name and "Smart playlist \u{b7} " .. o.name or "New smart playlist",
                        w = W }
    local y = 54

    fields = { values = {} }

    local x = words(s, LEFT, y, "Name")

    fields.name = ui.field{ x = LEFT + 158, y = y, w = W - 2 * LEFT - 158, h = 31, text = name_text,
                            name = "Playlist name", on_enter = save }
    s:put(fields.name)
    y = y + LINE + 6

    x = words(s, LEFT, y, "Match")

    local match = ui.dropdown{ x = x, y = y, choices = { { "all", "all" }, { "any", "any" } },
                               value = st.match, name = "Match",
                               on_change = function(_, v) st.match = v end }

    s:put(match)
    words(s, x + match.w + 8, y, "of these rules:")
    y = y + LINE

    for i, line in ipairs(st.lines) do
      add_line(s, i, line, y)
      y = y + LINE
    end

    y = y + 4

    local limit = ui.checkbox{ x = LEFT, y = y, h = 31, text = "Limit to", checked = st.limited,
                               on_change = function(_, on) st.limited = on end }

    s:put(limit)
    fields.limit = ui.field{ x = LEFT + limit.w + 8, y = y, w = 60, h = 31, text = st.limit,
                             name = "Limit" }
    s:put(fields.limit)
    x = words(s, LEFT + limit.w + 76, y, "songs, chosen by")

    local orders, known = {}, false

    for i, c in ipairs(ORDERS) do
      orders[i] = c
      known = known or c[1] == st.order
    end
    if not known then orders[#orders + 1] = { st.order, st.order:sub(1, -2) } end

    s:put(ui.dropdown{ x = x, y = y, choices = orders, value = st.order, name = "Chosen by",
                       on_change = function(_, v) st.order = v end })
    y = y + LINE

    s:put(ui.checkbox{ x = LEFT, y = y, text = "Keep it up to date as the library changes",
                       checked = st.live, on_change = function(_, on) st.live = on end })
    y = y + 28
    s:put(ui.checkbox{ x = LEFT, y = y,
                       text = "Only songs that are on this machine (not a plugged-in drive)",
                       checked = st.here, on_change = function(_, on) st.here = on end })
    y = y + 34

    s:top(y)
    s:foot{ { "Save", save, true }, { "Cancel", handle.close } }

    local add = ui.button{ x = LEFT, y = y + 13, text = "Add a rule",
                           disabled = #st.lines >= smartsheet.MOST }

    add:fit()
    add.y = s.panel.h - 28 - add.h // 2
    add.on_click = change(function()
      st.lines[#st.lines + 1] = { field = "artist", op = "contains", value = "" }
    end)
    s:put(add)

    count_label = ui.label{ x = LEFT + add.w + 12, y = s.panel.h - 28 - gfx.height("ui") // 2,
                            w = 250, h = gfx.height("ui"), text = "", role = "ui",
                            color = "text_dim" }
    s:put(count_label)

    view, counted, handle.view = s, nil, s
    win:add(s)
    fields.name.caret = #name_text + 1
    win:focus_on(name_text == "" and fields.name or fields.values[#st.lines] or fields.name)
    print(("smartsheet: %d rules, %dx%d"):format(#st.lines, W, s.panel.h))
    win.dirty = true
  end

  -- How many songs match, looked at again when anything on the sheet moved.
  function handle.tick()
    if not view then return end

    collect()

    local parts = { name_text, st.match, st.order, tostring(st.here), tostring(st.limited), st.limit }

    for _, l in ipairs(st.lines) do
      parts[#parts + 1] = l.whole and "whole" or l.field .. "\0" .. l.op .. "\0" .. l.value
    end

    local now = table.concat(parts, "\1")

    if now == counted then return end

    counted = now

    local rule, why = smartsheet.write(st)
    local list = rule and lib:smart(rule)

    count_label.color = "text_dim"
    count_label.text = list and ("%d %s"):format(#list, #list == 1 and "song matches" or "songs match")
                       or tostring(why)
    print("smartsheet: " .. count_label.text)
    win.dirty = true
  end

  build()
  return handle
end

return smartsheet
