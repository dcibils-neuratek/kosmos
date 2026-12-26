-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Music's Info sheet (`docs/player.html`, 13 and 14): a song's facts, what
-- its file is and how often it was played. What is changed is kept by the
-- Library kit, and the file is never written to.
--
--   local s = infosheet.open{ win = win, lib = lib, songs = { ... },
--                             cover = function(g, song, x, y, size) end,
--                             step = function(by) end,   -- the song before or after, or nil
--                             saved = function(songs) end, closed = function() end }
--   s.view, s.close()

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local theme = ui.theme

local infosheet = {}

local SIDE, FIELD_H, LINE = 18, 31, 37

-- "2 of 6", "2/6" or "2": the two numbers as text, "" for one not given; or
-- nil when it says something else.
function infosheet.pair(text)
  text = text:match("^%s*(.-)%s*$")
  if text == "" then return "", "" end

  local n = text:match("^%d+$")

  if n then return n, "" end

  return text:match("^(%d+)%s+of%s+(%d+)$") or text:match("^(%d+)%s*/%s*(%d+)$"),
         text:match("^%d+%s+of%s+(%d+)$") or text:match("^%d+%s*/%s*(%d+)$")
end

local function of(n, all) return n and (all and ("%d of %d"):format(n, all) or tostring(n)) or "" end

-- What a field shows of a song.
local SHOWS = {
  title = function(s) return s.title or "" end, artist = function(s) return s.artist or "" end,
  album = function(s) return s.album or "" end, genre = function(s) return s.genre or "" end,
  album_artist = function(s) return s.album_artist or "" end,
  year = function(s) return s.year and tostring(s.year) or "" end,
  track = function(s) return of(s.track, s.tracks) end, disc = function(s) return of(s.disc, s.discs) end,
}

--
-- What was typed, as the library takes it: only the fields whose text is not
-- the one they opened with. Or nil and why.
--
function infosheet.changes(opened, typed)
  local out = {}

  for f, was in pairs(opened) do
    local text = typed[f]

    if text ~= was then
      if f == "track" or f == "disc" then
        local n, all = infosheet.pair(text)

        if not n then return nil, ("%s is a number, or 2 of 6"):format(f == "track" and "Track" or "Disc") end
        out[f], out[f .. "s"] = n, all
      elseif f == "year" and not text:match("^%s*%d*%s*$") then
        return nil, "Year is a number"
      else
        out[f] = text
      end
    end
  end

  return out
end

local function megabytes(n) return ("%.1f MB"):format((n or 0) / 1000000) end

local function decibels(n) return (("%.1f dB"):format(n):gsub("^%-", "\u{2212}")) end

local function thousands(n)
  return (tostring(math.floor(n)):reverse():gsub("(%d%d%d)(%d)", "%1,%2"):reverse())
end

-- What the file is, in the words of the sheet: { label, words } a line.
function infosheet.about(s, tags, now, offset)
  local sound, ms = { s.format or "Sound" }, s.duration_ms or 0
  local gain = tags and tags.replaygain or {}
  local even, rows = {}, {}

  if s.rate then sound[#sound + 1] = ("%g kHz"):format(s.rate / 1000) end
  if s.bits then sound[#sound + 1] = s.bits .. "-bit" end
  if s.channels then sound[#sound + 1] = s.channels == 1 and "mono" or s.channels == 2 and "stereo"
                                         or s.channels .. " channels" end
  if ms > 0 and s.size then sound[#sound + 1] = thousands(s.size * 8 / ms) .. " kbps" end
  if gain.track_gain then even[#even + 1] = "song " .. decibels(gain.track_gain) end
  if gain.album_gain then even[#even + 1] = "album " .. decibels(gain.album_gain) end

  rows[1] = { "Name", s.path:match("([^/]+)$"), link = true }
  rows[2] = { "Sound", table.concat(sound, ", ") }
  rows[3] = { "Length, size", clock.duration(ms / 1000) .. ", " .. megabytes(s.size) }
  if #even > 0 then rows[4] = { "Even volume", table.concat(even, ", ") } end

  local plays = s.plays or 0
  local times = plays == 0 and "Never" or plays == 1 and "Once" or plays .. " times"

  if plays > 0 and s.played then
    local when = clock.relative(s.played, now, offset)

    times = times .. ", last " .. (when:gsub("^Today", "today"):gsub("^Yesterday", "yesterday"))
  end

  local heard = { { "Played", times } }

  if s.added then
    local t = clock.at(s.added, offset)

    heard[2] = { "Added", ("%d %s %d"):format(t.day, clock.MONTHS[t.month], t.year) }
  end

  return rows, heard
end

function infosheet.open(o)
  local win, lib, songs = o.win, o.lib, o.songs
  local one = #songs == 1 and songs[1] or nil
  local W = one and 620 or 560
  local s = ui.sheet{ title = one and "" or #songs .. " songs", w = W }
  local left = one and SIDE + 120 + SIDE or SIDE
  local handle, fields, opened, order = { view = s }, {}, {}, {}
  local y = one and 18 or 54
  local text_h, words = gfx.height("ui"), nil

  local function say(text, colour)
    words.text, words.color = ui.fitted(text, words.w, "ui"), colour or "text_dim"
    win.dirty = true
  end

  local function label(x, at, w, text, dim)
    return s:put(ui.label{ x = x, y = at + (FIELD_H - text_h) // 2, w = w, h = text_h,
                           text = ui.fitted(text, w, "ui"), role = "ui", color = dim and "text_dim" or nil })
  end

  -- A field with its word before it. Songs that differ show Several.
  local function field(name, word, x, w, word_w)
    local text = SHOWS[name](songs[1])
    local several = false

    for _, song in ipairs(songs) do several = several or SHOWS[name](song) ~= text end

    label(x, y, word_w, word, true)

    local f = ui.field{ x = x + word_w, y = y, w = w - word_w, h = FIELD_H, text = several and "" or text,
                        name = word }
    local draw, key = f.draw, f.key

    function f:draw(g)
      draw(self, g)
      if several and self.text == "" then
        g:text(10, (self.h - text_h) // 2, "Several", theme.text_dim, nil, "ui")
      end
    end

    function f:key(c)
      local k = ui.keyparts(c)

      if one and (k == ui.UP or k == ui.DOWN) then
        handle.step(k == ui.UP and -1 or 1)
        return true
      end

      return key(self, c)
    end

    f.on_enter = function() handle.save() end
    fields[name], opened[name] = f, f.text
    order[#order + 1] = f
    s:put(f)
  end

  function handle.close()
    s:close()
    if o.closed then o.closed() end
    win.dirty = true
  end

  -- Keeps what was changed. True, or false with the reason on the sheet.
  local function keep()
    local typed = {}

    for name, f in pairs(fields) do typed[name] = f.text end

    local changes, why = infosheet.changes(opened, typed)

    if not changes then say(why, "bad") return false end
    if next(changes) == nil then return true end

    for _, song in ipairs(songs) do
      local ok

      ok, why = lib:edit(song.path, changes)
      if not ok then say(tostring(why), "bad") return false end
    end

    local names = {}

    for f in pairs(changes) do names[#names + 1] = f end
    table.sort(names)
    print(("music: info kept, %s of %d %s"):format(table.concat(names, " "), #songs,
                                                   #songs == 1 and "song" or "songs"))
    if o.saved then o.saved(songs) end
    return true
  end

  function handle.save() if keep() then handle.close() end end

  -- The song before or after, what was typed on this one kept first.
  function handle.step(by)
    if keep() then o.step(by) end
  end

  local room = W - SIDE - left

  if one then field("title", "Title", left, room, 90) y = y + LINE end
  field("artist", "Artist", left, room, 90) y = y + LINE
  field("album", "Album", left, room, 90) y = y + LINE
  field("album_artist", "Album artist", left, room, 90) y = y + LINE

  local half = (room + 90) // 2 - 8

  field("genre", "Genre", left, half, 90)
  field("year", "Year", left + half + 16, room - half - 16, 44)
  y = y + LINE

  if one then
    field("track", "Track", left, half, 90)
    field("disc", "Disc", left + half + 16, room - half - 16, 44)
    y = y + LINE

    local pic = ui.view{ x = SIDE, y = 18, w = 120, h = 148 }

    function pic:draw(g)
      o.cover(g, one, 0, 0, 120)
      for i = 1, 5 do
        local has = i <= (one.rating or 0)

        g:line_icon(21 + (i - 1) * 16, 130, has and "starred" or "star", has and theme.io_out or theme.line, 15)
      end
    end
    s:put(pic)

    local ok, tags = pcall(lib.tags_of, one.path)
    local now = clock.now()
    local about, heard = infosheet.about(one, ok and tags or nil, now and now.epoch or 0, clock.offset())

    local function known(title, rows)
      y = y + 8
      s:put(ui.label{ x = SIDE, y = y, w = room, h = gfx.height("label"), text = title, role = "label" })
      y = y + gfx.height("label") + 5

      for _, row in ipairs(rows) do
        local x, most = SIDE + 120, W - 2 * SIDE - 120

        s:put(ui.label{ x = SIDE, y = y, w = 116, h = text_h, text = row[1], role = "ui", color = "text_dim" })

        if row.link then most = most - gfx.measure("Show in Tracker", "ui") - 14 end

        local shown = ui.fitted(row[2], most, "ui")

        s:put(ui.label{ x = x, y = y, w = most, h = text_h, text = shown, role = "ui" })

        if row.link then
          local link = ui.view{ x = x + gfx.measure(shown, "ui") + 14, y = y,
                                w = gfx.measure("Show in Tracker", "ui") + 2, h = text_h }

          function link:draw(g) g:text(0, 0, "Show in Tracker", theme.accent, nil, "ui") end
          function link:mouse(action)
            if action == "press" then
              fs.send("/Running/wm", { type = "launch", program = "tracker", args = files.quote(one.folder),
                                       wait = false })
            end
            return true
          end
          s:put(link)
        end

        y = y + text_h + 7
      end
    end

    known("The file", about)
    known("Listening", heard)
  end

  s:top(y + 6)

  local buttons = { { "Save", function() handle.save() end, true }, { "Cancel", function() handle.close() end } }

  if one and next(one.said or {}) then
    buttons[3] = { "As the File Says", function()
      local ok, why = lib:as_the_file(one.path)

      if not ok then return say(tostring(why), "bad") end
      print("music: info as the file says")
      if o.saved then o.saved(songs) end
      o.step(0)
    end, left = true }
  end

  s:foot(buttons)

  words = ui.label{ x = buttons[3] and SIDE + 150 or SIDE, y = s.panel.h - 28 - text_h // 2,
                    w = buttons[3] and 250 or 330, h = text_h, text = "", role = "ui", color = "text_dim" }
  s:put(words)

  if not one then
    local ms, size = 0, 0

    for _, song in ipairs(songs) do ms, size = ms + (song.duration_ms or 0), size + (song.size or 0) end
    say(clock.duration(ms / 1000) .. " in all, " .. megabytes(size))
  end

  win:add(s)
  win:focus_on(order[1])
  print(("music: info on %s, %dx%d"):format(one and one.title or #songs .. " songs", W, s.panel.h))
  win.dirty = true

  return handle
end

return infosheet
