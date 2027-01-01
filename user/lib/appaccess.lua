-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What each application reaches, and how a person takes it back
-- (`docs/security.md` D7, drawn in `docs/appaccess.html`).
--
--   local access = use("/Kosmos/Libraries/appaccess.lua")
--   access.look(program)           every application, as below, and `program`
--                                  when nobody has started it yet
--   access.set(app, want, on)      a folder or a device given or taken back
--   access.forget_file(app, path)  a file a person opened, taken back
--   access.use(driver, app, on)    whether one program may use another
--   access.stop(program)           its windows asked to close
--   access.clear()                 the list of what happened, forgotten
--
-- `look` returns `{ apps, uses, events, now }`. An application is
-- `{ program, unit, name, icon, from, version, changed, part, wants, files,
-- running }`: `from` is "kosmos", "packages" or "person", and each of
-- `wants` is `{ want, on, folder, read, words }`.
--
-- `set` and `forget_file` return true, and whether the application keeps it
-- until it closes. A call that fails returns nil and why.
--
-- Only a program of Kosmos's own that declares `kosmos: needs permissions
-- answers` can use this.

local filetypes = use("/Kosmos/Libraries/filetypes.lua")

local M = {}

local WM, AUTOMATION, FILES = "/Running/wm", "/Answers/automation", "/Answers/files"

-- What a device is called in a row, and inside a sentence.
M.DEVICES = {
  camera = { "Camera", "the camera" }, midi = { "Music keyboards", "music keyboards" },
  bluetooth = { "Bluetooth", "Bluetooth" }, tiles = { "Maps from the internet", "maps from the internet" },
  discovery = { "Names of computers near you", "the names of computers near you" },
  sandboxes = { "Sandboxes", "your sandboxes" }, models = { "Language models", "your language models" },
  gpu = { "Graphics chip", "the graphics chip" }, wifi = { "Wi-Fi networks near you", "the Wi-Fi networks near you" },
}

-- A folder or a device inside a sentence.
function M.in_words(want)
  local how, folder = want:match("^([rw])/Home/?(.*)$")

  if how then return folder == "" and "all your files" or ("the %s folder"):format(folder) end
  return (M.DEVICES[want] or { nil, want })[2]
end

-- Folders an application keeps its own things in, which are not listed.
local OWN = { preferences = true, settings = true, cache = true, library = true, apps = true,
              system = true, deskbar = true, desktop = true, templates = true, translators = true,
              logs = true, automations = true, sandboxes = true }

-- Without these a person could not look after the computer.
local PART = { ["/kosmos/apps/tracker.lua"] = "Looking after your files is its job",
               ["/kosmos/apps/terminal.lua"] = "You type the names yourself",
               ["/kosmos/apps/appaccess.lua"] = "It shows and changes what the others reach",
               ["/kosmos/apps/packages.lua"] = "It installs and updates your applications" }

-- Whether a folder is an application's own: one of the above, or named after it.
function M.own(folder, program, name)
  local first = folder:match("^[^/]+"):lower()
  local short = (program:match("([^/]+)%.lua$") or ""):lower()

  return OWN[first] == true or first == short or first == name:lower()
end

local function strings(data)
  local out = {}

  for s in data:gmatch("([^%z]+)%z") do out[#out + 1] = s end
  return out
end

-- Every string of an operation that answers in pages.
local function pages(op, path)
  local out, from = {}, 0

  repeat
    local r, why = fs.permit(op, path, nil, nil, from)

    if not r then return nil, why end

    for _, s in ipairs(strings(r.data)) do out[#out + 1] = s end
    from = r.next
  until not from

  return out
end

-- What a program on the disk was given to open, newest first.
local function list_of(program)
  return ("%s/%s.txt"):format(FILES, program:sub(2):gsub("/", "-"))
end

local function handed(program)
  local text, out = fs.read(list_of(program)), {}

  for how, path in (type(text) == "string" and text or ""):gmatch("([rw])(/Home/[^\n]+)") do
    out[#out + 1] = { read = how == "r", path = path }
  end

  return out
end

-- The processes with a window, by program in small letters.
local function running()
  local out, from = {}, 1

  while true do
    local r = fs.send(WM, { type = "windows", from = from })
    local list = r and r.windows or {}

    for _, w in ipairs(list) do
      local key = tostring(w.program or ""):lower()

      out[key] = out[key] or {}
      out[key][#out[key] + 1] = { pid = w.pid, window = w.handle }
    end

    if #list == 0 or not r.more then return out end
    from = from + #list
  end
end

local function read_wants(app)
  local list = fs.permit_wants(app.program)
  local said = fs.permit("check", app.program, list)

  app.wants = {}
  app.changed = said ~= nil and said.state == "changed"

  for i, want in ipairs(list) do
    local how, folder = want:match("^([rw])/Home/(.+)$")
    local hidden = folder and app.from ~= "person" and M.own(folder, app.program, app.name)

    if not hidden then
      local yes = said and said.data:sub(i, i)
      local all = want == "w/Home"

      app.wants[#app.wants + 1] = {
        want = want, folder = folder, all = all or nil, read = how == "r" or nil,
        words = all and "All your files" or folder or (M.DEVICES[want] or { want })[1],
        asked = yes ~= "?" or nil, on = app.from == "kosmos" and yes ~= "n" or yes == "y",
      }
    end
  end
end

local function applications(also)
  local apps, seen = {}, {}

  local function add(app)
    if seen[app.program:lower()] then return end

    seen[app.program:lower()] = true
    app.part = PART[app.program:lower()]
    apps[#apps + 1] = app
  end

  for short, attrs in pairs(use("/Kosmos/Libraries/deskbarmenu.lua").programs(fs)) do
    if attrs.section ~= "none" then
      add{ program = "/Kosmos/Apps/" .. short .. ".lua", from = "kosmos", icon = attrs.icon or "app",
           name = filetypes.app_name(short, attrs.title) }
    end
  end

  local function on_disk(program, from, source)
    source = source or fs.read(program)

    if type(source) ~= "string" then return end

    local short = program:match("([^/]+)%.lua$") or program:match("([^/]+)$")
    local said = fs.read((program:match("^(.*)/") or "") .. "/package.txt")

    add{ program = program, from = from, icon = filetypes.declared(source, "icon") or "source",
         name = filetypes.declared(source, "name") or from == "packages" and filetypes.app_name(short) or short,
         version = from == "packages" and type(said) == "string"
                   and ("\n" .. said):match("\nversion%s+(%S+)") or nil }
  end

  for _, app in ipairs(filetypes.installed()) do
    local r = fs.permit("check", app.program)

    on_disk(app.program, r and r.packaged and "packages" or "person", app.source)
  end

  -- The rest a person answered about: single files, each its own unit.
  for _, s in ipairs(pages("list", "") or {}) do
    local unit = s:sub(2)

    if unit:match("^/Home/.+%.lua$") and not unit:match("^/Home/System/") then on_disk(unit, "person") end
  end

  if also and also:match("^/.+%.lua$") then on_disk(also, "person") end

  table.sort(apps, function(a, b)
    if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
    return a.program < b.program
  end)

  return apps
end

local function automations()
  local said = fs.read(AUTOMATION)

  return type(said) == "table" and type(said.allowed) == "table" and said.allowed or {}
end

-- What happened, newest first. A program noted and asked nothing is left out.
local function events()
  local out = {}

  for _, s in ipairs(pages("events", "/Home/any") or {}) do
    local at, kind, unit, what = s:match("^(%d+) (.) ([^\t]*)\t(.*)$")

    if at and what ~= "desktop" then
      out[#out + 1] = { at = tonumber(at), kind = kind, unit = unit, what = what }
    end
  end

  return out
end

function M.look(also)
  local apps, open = applications(also), running()

  for _, app in ipairs(apps) do
    read_wants(app)
    app.files = app.from ~= "kosmos" and not app.changed and handed(app.program)
                or app.from == "kosmos" and handed(app.program) or {}
    app.running = open[app.program:lower()] ~= nil
  end

  return { apps = apps, uses = automations(), events = events(),
           now = (use("/Kosmos/Libraries/clock.lua").now() or {}).epoch or 0 }
end

-- Takes `path` from every process of a program. Returns whether one still has it.
local function take(program, path)
  local kept = false

  for _, p in ipairs(running()[program:lower()] or {}) do
    if fs.take(p.pid, path) == 0 then kept = true end
  end

  return kept
end

function M.set(program, want, on)
  local ok, why = fs.permit("answer", program, want, on)

  if not ok then return nil, why end

  local path = want:match("^[rw](/Home/.+)$")

  if on or not path then return true, running()[program:lower()] ~= nil end
  return true, take(program, path)
end

function M.forget_file(program, path)
  local lines = {}

  for _, f in ipairs(handed(program)) do
    if f.path ~= path then lines[#lines + 1] = (f.read and "r" or "w") .. f.path end
  end

  local ok, why = fs.write(list_of(program), table.concat(lines, "\n") .. "\n")

  if not ok then return nil, why end
  return true, take(program, path)
end

function M.use(driver, app, on)
  local list = automations()

  for _, a in ipairs(list) do
    if a.driver == driver and a.app == app then a.on = on end
  end

  if on then fs.permit_remember(driver) end

  local ok, why = fs.write(AUTOMATION, { allowed = list })

  if not ok then return nil, why end
  return true
end

function M.stop(program)
  for _, p in ipairs(running()[program:lower()] or {}) do fs.send(WM, { type = "ask_close", window = p.window }) end
  return true
end

function M.clear()
  local ok, why = fs.permit("clear", "/Home/any")

  if not ok then return nil, why end
  return true
end

-- One change and everything as it is after it, for a window's worker.
function M.act(also, call, ...)
  local ok, kept = M[call](...)

  if not ok then return nil, kept end

  local now = M.look(also)

  now.kept = kept
  return now
end

return M
