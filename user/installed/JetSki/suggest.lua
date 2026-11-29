-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki's suggestions under the address field, one of its files
-- (`jetski.lua`, *JetSki's files*): a function of `J`, giving back `S` -
-- the list's view, `update`, `follow` and `paint`.
--
-- **As drawn** (`docs/webkit.html`, *Typing in the address field*, agreed
-- 11 November 2026): as letters are typed, the field offers what Return
-- would do with them first - a search, or the address - then pages from
-- History and Favorites that match, the arrows choose and Return goes.
-- The list is the kit's, `ui.suggestions`, one piece for every list of
-- the kind (`docs/webkit.md`, *A day's browsing, finished*).
--
-- **History is read once a typing**, when the field is first typed into,
-- and filtered in memory as letters come: a day's file a read, thirty of
-- them, on every key would be thirty messages to `/Home` a letter. The
-- favorites are the star's, `FAV.known`, already in hand.
--
return function(J)
  local ui, keys = J.ui, J.keys
  local field, FAV = J.field, J.FAV
  local clock = use("/Kosmos/Libraries/clock.lua")

  local S = {}
  local LATELY = 400                   -- the pages History is searched in
  local MOST_PAGES, MOST_FAVS = 5, 3

  S.view = ui.suggestions{ x = 0, y = 0, w = 10 }
  S.pages = nil                        -- History, read for this typing

  local function bare(address)
    return (address:gsub("^https?://", ""):gsub("/$", ""))
  end

  local function day_words(day, today, yesterday)
    if day == today then return "today" end
    if day == yesterday then return "yesterday" end
    return day
  end

  -- Whether `want` is in a page's address or its title, and how well: a
  -- page whose host starts with it before one that only has it somewhere.
  local function match(want, address, title)
    local a = bare(address):lower()
    if a:sub(1, #want) == want or a:sub(1, #want + 4) == "www." .. want then return 2 end
    if a:find(want, 1, true) or title:lower():find(want, 1, true) then return 1 end
    return 0
  end

  local function name_of(path)
    return path:match("([^/]+)$") or path
  end

  local function find(text)
    local want = text:lower():match("^%s*(.-)%s*$")
    local where, is_search = J.prefs.destination(text, J.setting.search)
    if not where then return {} end

    local first = is_search
      and { icon = "search", text = want, dim = "- search", right = "Return", value = text }
      or { icon = "globe", text = text:match("^%s*(.-)%s*$"), dim = "- go", right = "Return", value = text }

    if not S.pages then
      S.pages = FAV.history.lately(LATELY) or {}
    end

    local now = clock.now()
    local today = now and FAV.history.day_of(now) or ""
    local yesterday = now and FAV.history.day_of(clock.at(now.epoch - 86400)) or ""

    local taken, good, fair = {}, {}, {}
    if not is_search then taken[where] = true end

    for _, e in ipairs(S.pages) do
      if not taken[e.address] then
        local m = match(want, e.address, e.title)
        local list = (m == 2 and good) or (m == 1 and fair) or nil
        if list then
          taken[e.address] = true
          list[#list + 1] = { icon = "recent", text = e.title ~= "" and e.title or bare(e.address),
                              dim = bare(e.address), right = day_words(e.day, today, yesterday),
                              value = e.address }
        end
      end
    end

    local pages = {}
    for _, list in ipairs({ good, fair }) do
      for _, r in ipairs(list) do
        if #pages < MOST_PAGES then pages[#pages + 1] = r end
      end
    end

    local favs = {}
    for address, path in pairs(FAV.known) do
      local name = name_of(path)
      if not taken[address] and match(want, address, name) > 0 then
        favs[#favs + 1] = { icon = "star", text = name, dim = bare(address), value = address }
      end
    end
    table.sort(favs, function(a, b) return a.text:lower() < b.text:lower() end)
    while #favs > MOST_FAVS do table.remove(favs) end

    return { { rows = { first } },
             { heading = "History", rows = pages },
             { heading = "Favorites", rows = favs } }
  end

  -- Said as it changes, for whoever drives the window from outside
  -- (`x86-jetski`): what is offered, and where the second row is.
  local function said()
    local v = S.view
    local words = {}
    for i, r in ipairs(v.rows) do words[i] = tostring(r.value) end
    local line = v.hidden and "none" or table.concat(words, " | ")
    if line ~= S.said then
      S.said = line
      if v.hidden then
        print("jetski: suggests none")
      else
        local x, y = v.x, v.y
        local _, ry, _, rh = v:row_box(math.min(2, #v.rows))
        print(("jetski: suggests %d: %s; row 2 at %d,%d"):format(#v.rows, line,
              x + v.w // 2, y + (ry or 0) + (rh or 0) // 2))
      end
    end
  end

  -- The field changed: the list for what it says now.
  function S.update(text)
    local v = S.view
    v.x, v.y, v.w = field.x, J.HEAD + 2, math.max(320, field.w)
    if not field.focused or tostring(text or ""):match("^%s*$") then
      v:close()
    else
      v:set(find(text))
    end
    said()
    J.frame()
  end

  -- Once a frame: the field let go - a press on the page, a tab chosen -
  -- puts the list away, and the next typing reads History again.
  function S.follow()
    if not field.focused then
      S.pages = nil
      if S.view:close() then said() end
    end
  end

  function S.paint(s)
    if not S.view.hidden then ui.paint_view(S.view, s, S.view.x, S.view.y) end
  end

  -- A row taken: its address, or the words typed, gone to as Return goes.
  S.view.on_choose = function(_, row)
    print("jetski: suggestion taken: " .. tostring(row.value))
    said()
    field.text = row.value
    field.on_enter(field, row.value)
  end

  -- The list's keys before the field's: Up, Down, Return and Escape while
  -- it shows.
  local field_key = field.key
  function field:key(c)
    if S.view:key(c) then
      said()
      J.frame()
      return true
    end
    return field_key(self, c)
  end

  field.on_change = function(_, text) S.update(text) end

  return S
end
