-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The preview panel beside Tracker's list (`docs/trackerpreview.html`): the
-- file chosen, shown by Preview's own view, with its name and facts under it.
--
--   local pane = previewpane.new{ win = win, files = fv, top = 46, bottom = 26,
--     path_of = fn(entry), where = fn(), lay = fn(width),
--     on_open = fn(), on_info = fn(), on_extract = fn(path), on_window = fn(words) }
--   pane:note()          -- the list was painted: look at what is chosen now
--   pane:toggle()        -- shown or hidden, and remembered
--   pane:fit()           -- the window changed size
--   pane:quiet(path)     -- pauses it, and answers where it is in `path`
--
-- `lay` is told how much of the window's right the panel takes, 0 when hidden.
-- A file is shown once the selection has rested, so the list never waits.

local ui      = use("/Kosmos/Libraries/ui.lua")
local files   = use("/Kosmos/Libraries/files.lua")
local prefs   = use("/Kosmos/Libraries/prefs.lua")
local preview = use("/Kosmos/Libraries/preview.lua")
local theme   = ui.theme

local NARROW, WIDE = 220, 470   -- the panel's own width, between these
local ROOM = 640                -- a window narrower than this has no panel
local PAD = 14

local previewpane = {}

-- How many things a folder holds, counted on the window's worker.
local COUNT = [[ local list, why = fs.list((...))
return list and #list or nil, why ]]

local function items(n) return n == 1 and "1 item" or n .. " items" end

local function name_of(path) return path == "/" and "/" or path:match("([^/]+)/*$") or path end

function previewpane.new(o)
  local win, fv = o.win, o.files
  local kept = prefs.open("tracker", { preview = false, preview_width = 330 })
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local line = gfx.font.h + 4
  local about = PAD + line * 3 + 10 + 26 + PAD       -- the height under the picture

  local width = math.max(NARROW, math.min(WIDE, math.floor(kept.preview_width)))
  local asked = nil             -- the choice last seen, in one string
  local due = nil               -- when it will have rested
  local shown = {}              -- what is shown: `what`, `name`, `lines`, `entries`

  local pane = ui.view{ x = win.w - width, y = o.top, w = width,
                        h = win.h - o.top - o.bottom, hidden = true,
                        follow = { "right", "top", "bottom" } }

  local look = preview.new{ x = 1, y = 0, w = width - 1, h = pane.h - about, hidden = true,
                            waits = true, follow = { "left", "right", "top", "bottom" } }
  local feeder = look:feeder()

  local open = ui.button{ x = PAD, y = pane.h - PAD - 26, h = 26, text = "Open",
                          name = "Open from the preview panel", hidden = true,
                          follow = { "left", "bottom" } }
  local info = ui.iconbutton{ icon = "info", x = 0, y = open.y, name = "Info from the preview panel",
                              hidden = true, follow = { "left", "bottom" }, on_click = o.on_info }
  local larger = ui.iconbutton{ icon = "fullscreen", x = width - PAD - 26, y = open.y,
                                name = "Show in a window", hidden = true,
                                follow = { "right", "bottom" } }
  local edge = ui.view{ x = 0, y = 0, w = 6, h = pane.h, follow = { "left", "top", "bottom" } }

  for _, child in ipairs{ look, open, info, larger, edge } do pane:add(child) end

  local function set(what, name, lines, entries)
    shown = { what = what, name = name, lines = lines, entries = entries }

    if what ~= "file" then look:release() end
    look.hidden = what ~= "file"
    open.hidden = what ~= "file" and what ~= "folder"
    info.hidden, larger.hidden = open.hidden, what ~= "file"
    win.dirty = true
  end

  local function buttons(extracts)
    open.text = extracts and "Extract" or "Open"
    open:fit()
    info.x = open.x + open.w + 6
  end

  -- A folder's count goes on its line when the worker answers.
  local function count(path)
    local mine = shown

    win:ask(COUNT, path, function(n)
      if n and shown == mine then
        mine.lines[1] = "Folder \u{b7} " .. items(n)
        win.dirty = true
        print("tracker: panel: " .. mine.name .. " holds " .. n)
      end
    end, "a folder's count")
  end

  local function say()
    local x, y = pane.x, pane.y

    print(("tracker: panel shows %s - %s, %s; open at %d,%d; window at %d,%d; edge at %d,%d; middle at %d,%d"):format(
          shown.name, shown.what == "file" and look.kind or shown.what,
          table.concat(shown.lines, " / "),
          x + open.x + open.w // 2, y + open.y + 13, x + larger.x + 13, y + larger.y + 13,
          x + 2, y + pane.h // 2, x + look.w // 2, y + look.h // 2))
  end

  local function show_file(e)
    local path = o.path_of(e)
    local attrs = {}

    for k, v in pairs(e.attrs or {}) do attrs[k] = v end
    attrs.kind, attrs.size = e.kind, e.size

    if e.kind == "directory" then
      set("folder", e.name, { "Folder", preview.modified(attrs) }, { e })
      buttons(false)
      count(path)
      return
    end

    look.hidden = false
    look:show(path, attrs)

    local first, second = { look.details[1] }, table.move(look.details, 2, #look.details, 1, {})

    -- A film's decoders are in another image than Tracker's (`video.lua`).
    if look.wrong and look.wrong:find("media.elf", 1, true) then second = { "Open it to play" } end

    if attrs.size then first[2] = files.size(attrs.size) end
    second[#second + 1] = preview.modified(attrs)

    set("file", e.name, { table.concat(first, " \u{b7} "), table.concat(second, " \u{b7} ") }, { e })
    buttons(look.kind == "archive")
  end

  -- What is chosen now, shown.
  local function show()
    local list = fv:marked_entries(fv.view.shown or {})

    if #list == 1 then
      show_file(list[1])
    elseif #list > 1 then
      local bytes = 0

      for _, e in ipairs(list) do bytes = bytes + (e.kind ~= "directory" and e.size or 0) end
      set("several", items(#list), { files.size(bytes) .. " together" }, list)
    else
      local n = #(fv.view.shown or {})

      set("here", name_of(o.where()), { "Folder \u{b7} " .. items(n) }, {})
    end

    say()
  end

  -- The choice as one string: another string is another choice, or the same
  -- file changed.
  local function choice()
    local e, marked = fv:current(), 0

    for _ in pairs(fv.marked) do marked = marked + 1 end

    return table.concat({ o.where(), marked, #(fv.view.shown or {}), fv.selected,
                          e and e.name or "", e and tostring(e.size) or "",
                          tostring(e and e.attrs and e.attrs.modified) }, "\n")
  end

  function pane:note()
    if self.hidden then return end

    local now = choice()

    if now == asked then return end

    asked, due = now, sys.ticks() + hz // 8
    feeder.hurry = true
    feeder:pace(true)
  end

  function feeder.on_tick()
    if not due or sys.ticks() < due then return end

    due, feeder.hurry = nil, false
    if not pane.hidden then show() end
  end

  function pane:fit()
    local on = kept.preview and win.w >= ROOM
    local was = self.hidden

    self.x, self.hidden = win.w - width, not on
    self._insets.right = 0
    self:resize(width, win.h - o.top - o.bottom)
    o.lay(on and width or 0)

    if on and was then
      asked = nil
      self:note()
    elseif not on and not was then
      asked, due, feeder.hurry = nil, nil, false
      look:release()
      feeder:pace(false)
    end

    win.dirty = true
  end

  function pane:toggle()
    kept:set("preview", not kept.preview)
    self:fit()
    print("tracker: panel " .. (kept.preview and "on" or "off"))
  end

  function pane:on() return kept.preview end

  function pane:quiet(path)
    if look:sounding() then look:play_or_pause() end
    if not self.hidden and shown.what == "file" and look.path == path then return look:place() end
  end

  function open:on_click()
    if self.text == "Extract" then o.on_extract(look.path) else o.on_open() end
  end

  function larger:on_click()
    local at = pane:quiet(look.path)

    o.on_window((at and ("--at %.2f "):format(at) or "") .. files.quote(look.path))
  end

  -- A drag of the edge: the pointer's x as it took hold, which every move is
  -- told from, and the width then.
  local held, from

  function edge:mouse(action, x)
    if action == "press" then
      held, from = x, width
    elseif action == "move" and held then
      width = math.max(NARROW, math.min(WIDE, math.min(win.w - 420, from - (x - held))))
      pane:fit()
    elseif action == "release" and held then
      held = nil
      kept:set("preview_width", width)
      print("tracker: panel " .. width .. " wide")
    end

    return true
  end

  function edge:draw(g) g:fill(0, 0, 1, self.h, theme.line_soft) end

  function pane:draw(g)
    local top = self.h - about

    g:fill(0, 0, self.w, self.h, theme.window)
    g:fill(0, top, self.w, about, theme.sunken)
    g:fill(0, top, self.w, 1, theme.line_soft)

    if shown.what == "folder" or shown.what == "here" then
      local e = shown.entries[1] or { name = shown.name, kind = "directory" }

      files.icon(g, (self.w - 96) // 2, (top - 96) // 2, e,
                 shown.entries[1] and o.path_of(e) or o.where(), 96)
    elseif shown.what == "several" then
      local n = math.min(3, #shown.entries)
      local x, y = (self.w - 64 - (n - 1) * 30) // 2, (top - 64 - (n - 1) * 12) // 2

      for i = 1, n do
        local e = shown.entries[i]

        files.icon(g, x + (i - 1) * 30, y + (i - 1) * 12, e, o.path_of(e), 64)
      end
    end

    if not shown.name then return end

    local room = self.w - 2 * PAD

    g:text(PAD, top + PAD, ui.fitted(shown.name, room, "label"), theme.text, nil, "label")

    for i, words in ipairs(shown.lines) do
      g:text(PAD, top + PAD + line * i, ui.fitted(words, room), theme.text_dim)
    end
  end

  win:add(pane)
  win:add(feeder)
  return pane
end

return previewpane
