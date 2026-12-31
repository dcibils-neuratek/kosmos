-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Asks a person for a file or a folder with the Open and Save window, the
-- same one in every application.
--
--   panel.open{ start = "/Home/roms/snes", title = "Open ROM",
--               endings = { "sfc", "smc" },
--               folders = { "paint" },               -- a document kept as a folder
--               on_choose = function(path) ... end }
--   panel.save{ start = "/Home", name = "untitled.lua",
--               on_choose = function(path) ... end }
--   panel.folder{ start = "/Home", title = "Share a folder", button = "Share",
--                 on_choose = function(path) ... end }
--
-- Each returns a chooser. `chooser:run()` waits until the person chooses and
-- calls `on_choose` with the whole path, or `on_cancel`.
--
-- `endings` are the files to show; folders always show. When saving they are
-- the endings a file may have, and a name typed without one gets the first,
-- so the path that comes back is the one to write. `as` lists what a
-- file can be saved as - a value, the words, the ending - and `on_choose`
-- gets the value beside the path:
--
--   panel.save{ start = "/Home/Downloads", name = "Saturn.mhtml",
--               as = { { "complete", "A web page, complete - one file, with its pictures", "mhtml" },
--                      { "html", "The page's HTML only", "html" } },
--               on_choose = function(path, as) ... end }
--
-- The window is another program's (`filepanel.lua`): it reads `/Home`, and
-- this one gets the file the person chose and nothing else (`docs/confine.md`
-- C6).

local ui = use("/Kosmos/Libraries/ui.lua")

local WM = "/Running/wm"
local panel = {}

local function ask(spec, mode)
  local r, why = fs.send(WM, { type = "panel", mode = mode, start = spec.start, title = spec.title,
                               name = spec.name, button = spec.button, endings = spec.endings,
                               folders = spec.folders, as = spec.as, as_value = spec.as_value,
                               x = spec.x, y = spec.y })

  if not r then return nil, why end

  local chooser = {}

  function chooser:run()
    ui.answer_under_way()

    local a, no = fs.send(WM, { type = "panel_wait" })

    if a and a.passed then fs.mount_given(a.passed, a.given) end

    if a and a.chosen then
      if spec.on_choose then spec.on_choose(a.chosen, a.as) end
      return
    end

    if not a then print("panel: " .. tostring(no)) end
    if spec.on_cancel then spec.on_cancel() end
  end

  return chooser
end

-- For a program held to its folders. `keep` remembers a file it reaches, so
-- that `again` can give it back another day, from Open Recent. `again` is
-- true when the program reaches `path`, asking for it first if it has to.
local kept = {}

function panel.keep(path)
  if not fs.confined or kept[path] then return end

  kept[path] = true
  fs.send(WM, { type = "panel", mode = "keep", start = path })
end

function panel.again(path)
  if not fs.confined or fs.getattr(path) then return true end

  local got
  local asked = ask({ start = path, on_choose = function() got = true end }, "again")

  if asked then asked:run() end
  return got
end

-- Whether the program may change `path`. One that steps through folders and
-- may only read this one asks the person first.
function panel.change(path)
  local function may()
    return not fs.confined or not path:lower():match("^/home/")
           or fs.reaches(fs.confined, path) == "w"
  end

  if not may() then
    local asked = ask({ start = path }, "allow")

    if asked then asked:run() end
  end

  return may()
end

-- The files a person just dropped on this program or pasted into it.
-- `wmproto` calls it before the program hears of them.
function panel.given()
  if not fs.confined then return end

  local more

  repeat
    local r = fs.send(WM, { type = "panel", mode = "given" })
    local a = r and fs.send(WM, { type = "panel_wait" })

    if a and a.passed then fs.mount_given(a.passed, a.given) end
    more = r and r.more
  until not more
end

function panel.save(spec)  return ask(spec, "save") end
function panel.open(spec)  return ask(spec, "open") end
function panel.folder(spec) return ask(spec, "folder") end

return panel
