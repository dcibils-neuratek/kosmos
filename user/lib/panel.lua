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
-- `endings` are the files to show; folders always show. `as` lists what a
-- file can be saved as - a value, the words, the ending - and `on_choose`
-- gets the value beside the path:
--
--   panel.save{ start = "/Home/Downloads", name = "Saturn.mhtml",
--               as = { { "complete", "A web page, complete - one file, with its pictures", "mhtml" },
--                      { "html", "The page's HTML only", "html" } },
--               on_choose = function(path, as) ... end }
--
-- With `apart`, the window is another program's (`filepanel.lua`): it reads
-- `/Home`, and this one gets the file the person chose and nothing else
-- (`docs/confine.md` C6). Without it, this program draws the window and
-- lists what it reaches itself. `filter` and `opens_folder` are functions,
-- which only work without it.

local ui = use("/Kosmos/Libraries/ui.lua")
local view = use("/Kosmos/Libraries/panelview.lua")

local WM = "/Running/wm"
local panel = {}

local function ask(spec, mode)
  if not spec.apart then return view.show(spec, mode) end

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

function panel.save(spec)  return ask(spec, "save") end
function panel.open(spec)  return ask(spec, "open") end
function panel.folder(spec) return ask(spec, "folder") end

return panel
