-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- exportsheet: the sheet that asks how a picture is exported
-- (`docs/photoedit.html`, Export): its name and folder, a format, a size, a
-- quality, and which of the camera's facts go with it.
--
--   local s = exportsheet.open{ win = win, name = "Harbour", folder = "/Home/Photos",
--       w = 5120, h = 3413, place = true,
--       kept = prefs,                    -- where the choices are remembered, or nil
--       count = function(finish, done) end,      -- done{ bytes =, depth = }, or done(nil, why)
--       export = function(path, finish) end,     -- after the sheet has closed
--       closed = function() end }
--   s.view, s.close()
--
-- `finish` is what `picture.crop` takes: kind, quality, w, h and facts.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local theme = ui.theme

local exportsheet = {}

local KINDS = { "jpeg", "png", "webp" }
local WORDS = { "JPEG", "PNG", "WebP" }
local EXT = { jpeg = "jpg", png = "png", webp = "webp" }
local SIZES = { "full", "long", "half", "custom" }
local SIZE_WORDS = { "Full size", "Long side 2560", "50%", "Custom" }
local QUALITIES, QUALITY_WORDS = { 75, 88, 95 }, { "Good", "Better", "Best" }
local LONG = 2560

exportsheet.DEFAULTS = { export_kind = "jpeg", export_size = "full", export_long = LONG, export_quality = 88,
                         export_camera = true }

local function index(list, value)
  for i, v in ipairs(list) do
    if v == value then return i end
  end

  return 1
end

-- The size `w` by `h` becomes: "full", "long", "half", or "custom" with its
-- long side. A picture is never made larger.
function exportsheet.size(size, w, h, long)
  local most = math.max(w, h)
  local to = size == "long" and LONG or size == "half" and most / 2 or size == "custom" and long or most

  if to >= most or to < 1 then return w, h end
  return math.max(1, math.floor(w * to / most + 0.5)), math.max(1, math.floor(h * to / most + 0.5))
end

-- The file's name from what was typed, with the format's ending; or nil and why.
function exportsheet.file(text, kind)
  local name = text:match("^%s*(.-)%s*$")
  local stem, ext = name:match("^(.+)%.(%a+)$")

  ext = ext and ext:lower()
  if ext == EXT[kind] or ext == kind then name = stem end

  if name == "" then return nil, "Give the picture a name." end
  if name:find("/", 1, true) then return nil, "A name can't have a / in it." end
  return name .. "." .. EXT[kind]
end

function exportsheet.open(o)
  local handle = {}
  local kept = o.kept
  local function first(key)
    if kept and kept[key] ~= nil then return kept[key] end
    return exportsheet.DEFAULTS[key]
  end

  local folder, open = o.folder, true
  local kind = KINDS[index(KINDS, first("export_kind"))]
  local size, long = SIZES[index(SIZES, first("export_size"))], first("export_long")
  local s = ui.sheet{ title = "Export Picture", w = 520 }

  handle.view = s

  local made, counting, stale = nil, false, false     -- the file counted; false when it can't be
  local name, where, sides, quality, camera, place, words

  local function finish()
    local w, h = exportsheet.size(size, o.w, o.h, long)

    return { kind = kind, quality = kind ~= "png" and QUALITIES[quality.on] or nil, w = w, h = h,
             facts = not camera.checked and "none" or place.checked and "all" or "no place" }
  end

  -- What the file will be. It is made by the caller, one at a time, and the
  -- last choice is the one that counts.
  local function count()
    made = nil
    if counting then stale = true return end

    counting = true
    o.count(finish(), function(got, why)
      counting = false
      if not open then return end

      if stale then
        stale = false
        return count()
      end

      made = got or false
      if got then print(("exportsheet: %d bytes as %s, %d-bit"):format(got.bytes, kind, got.depth))
      else print("exportsheet: not counted: " .. tostring(why)) end
      o.win.dirty = true
    end)
  end

  local function say(text)
    words.text, words.color = text or "", "bad"
    o.win.dirty = true
  end

  local function changed()
    local w, h = exportsheet.size(size, o.w, o.h, long)

    if not sides.focused then sides:set_text(tostring(math.max(w, h))) end
    quality.disabled = kind == "png"
    place.disabled = not camera.checked or o.place == false
    if place.disabled then place.checked = false end
    say()
    count()
  end

  local function close()
    if not open then return end

    open = false
    s:close()
    if o.closed then o.closed() end
  end

  local function go()
    local file, why = exportsheet.file(name.text, kind)

    if not file then return say(why) end

    local path = files.join(folder, file)

    if fs.getattr(path) then
      return say(ui.fitted(("There is already a %s in %s."):format(file, folder:match("([^/]+)$") or folder),
                           words.w, "ui"))
    end

    local how = finish()

    if kept then
      kept:set{ export_kind = kind, export_size = size, export_long = long,
                export_quality = QUALITIES[quality.on], export_camera = camera.checked }
    end

    if not use("/Kosmos/Libraries/panel.lua").change(path) then return say("Choose where to export it.") end

    close()
    o.export(path, how)
  end

  local function folder_words() return ui.fitted(folder:match("([^/]+)$") or "/", 260, "ui") end

  s:top(52)
  local free = files.free_name(folder, o.name .. "." .. EXT[kind])

  name = s:row("Name", ui.field{ w = 300, h = 31, text = free and free:match("^(.+)%.") or o.name, name = "Name", on_submit = go })
  where = s:row("Where", ui.button{ text = folder_words(), icon = "folder", name = "Where" })
  where.on_click = function()
    local chooser = use("/Kosmos/Libraries/panel.lua").folder{ start = folder, title = "Export to", button = "Choose",
      on_choose = function(path)
        folder = path
        where.text = folder_words()
        where:fit()
        where.x = s.panel.w - 18 - where.w
        say()
      end }

    if chooser then chooser:run() end
  end

  s:row("Format", ui.segments{ items = WORDS, on = index(KINDS, kind), name = "Format",
    on_change = function(_, i) kind = KINDS[i]; changed() end })

  local sizes = s:row("Size", ui.segments{ items = SIZE_WORDS, on = index(SIZES, size), name = "Size",
    on_change = function(_, i) size = SIZES[i]; changed() end })

  sides = s:row("Long side", ui.field{ w = 96, h = 31, text = "", name = "Long side",
    on_change = function(_, text)
      local n = tonumber(text:match("^%s*(%d+)%s*$"))

      if not n or n < 1 then return say("The long side must be a number of pixels.") end
      size, long, sizes.on = "custom", n, 4
      changed()
    end, on_submit = go }, "In pixels. Kosmos never makes a picture larger.")

  quality = s:row("Quality", ui.segments{ items = QUALITY_WORDS, on = index(QUALITIES, first("export_quality")),
    name = "Quality", on_change = changed })
  camera = ui.checkbox{ text = "Camera and date", checked = first("export_camera"), on_change = changed }
  place = ui.checkbox{ text = "Location", checked = false, on_change = changed }
  camera.w = camera.w + 12
  s:row("Include", { camera, place })

  -- The facts of the file, in one line of four.
  local facts = s:line(ui.view{ x = 0, y = 0, w = 520 - 36, h = gfx.height("small") + gfx.height("label") + 14 })

  function facts:draw(g)
    local w, h = exportsheet.size(size, o.w, o.h, long)
    local none = made == nil and "\u{2026}" or "\u{2014}"
    local list = { { "Picture", ("%d × %d"):format(w, h) }, { "Depth", made and made.depth .. "-bit" or none },
                   { "Colour", "sRGB" }, { "File", made and files.size(made.bytes) or none } }

    for i, f in ipairs(list) do
      local x = (i - 1) * self.w // #list

      g:text(x, 8, f[1], theme.text_dim, "small")
      g:text(x, 10 + gfx.height("small"), f[2], theme.text, "label")
    end
  end

  words = s:line(ui.label{ x = 0, y = 0, w = 520 - 36, h = gfx.height("ui"), text = "", role = "ui" })
  s:foot{ { "Export", go, true }, { "Cancel", close } }
  s.on_cancel = close
  handle.close = close

  o.win:add(s)
  changed()
  o.win:focus_on(name)
  o.win.dirty = true
  print(("exportsheet: open for %s, %d × %d"):format(o.name, o.w, o.h))
  return handle
end

return exportsheet
