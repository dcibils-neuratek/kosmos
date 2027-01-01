-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon packages
-- kosmos: opens package
-- kosmos: name Packages
-- kosmos: section System
-- kosmos: about Install, update and remove what the package server offers
-- kosmos: needs network update permissions
-- kosmos: folders all
-- Every package the server offers: what has an update, what is installed,
-- what is not installed yet - and Install, Update, Open and Remove.
--
--   wm packages
--
-- Diego, 12 October 2026: "where we can see all installed packages, remove
-- them, install new ones, update packages to new versions", "and packages
-- might have dependencies?", "like an APT package system?". Drawn in
-- `docs/packages.html`, built as step P3 of `docs/packages.md`, and redrawn
-- on 2 December 2026 as `docs/packages-redesign.html` ("packages app new
-- design is perfect"), the way Bluetooth reads: sections with their counts,
-- 48-pixel rows in a rounded card, a dot and a word for a state, a menu on
-- a row, and questions in a sheet.
--
-- **It shows and asks; `packages.lua` does the rest.** The index is read in
-- a coroutine stepped between the window's passes, so the window draws while
-- the server answers. Install, Update and Remove are `pkg` in a process of
-- its own, started through the window manager and not waited for: it writes
-- what it says into a report file (`--report`), which this reads on its own
-- clock - nothing on the desktop waits on a server, and a package that takes
-- seconds to unpack and check never holds the window still.
--
-- **Progress is the report's**: `progress GOT OF` is the bytes of the whole
-- plan, and the window knows the plan's order and each zip's size, so it
-- says which package is coming in and how far. `failed NAME WORD` names a
-- package that did not go and why in one word, and the window has one
-- sentence for each word, with `pkg`'s own line under Show Details.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local packages = use("/Kosmos/Libraries/packages.lua")
local theme = ui.theme
local L = ui.layout

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local TELL = (tostring(args or "")):find("%-%-tell") ~= nil
local FROM = (tostring(args or "")):match("%-%-from%s+(%S+)")

local W, H = 980, 640
local SIDE_W, DETAIL_W = 172, 300
local ROW = 48                       -- a row at its shortest
local ICON = 32
local PAD = 14                       -- the list, in from its edges
local HEADING = 40                   -- a section's heading, above its card
local BAR_W = 120

local server = FROM or packages.source()
local index, by_name, problem = nil, {}, nil
local kosmos = nil                   -- the Kosmos offered, or nil
local unsigned = false               -- the list came without its signature
local on_disk = {}                   -- what /Home/Packages has, while there is no index
local kind, query, chosen, top = "all", "", nil, 0

-- A package's record opened from Tracker names the package to show.
-- And `packages kosmos`, from the notification of a new one.
chosen = tostring(args or ""):match("^kosmos$") or tostring(args or ""):match(packages.KEPT:gsub("%p", "%%%0") .. "/([^%s\"']+)")
local states = {}                    -- name -> { state, manifest }
local removed = {}                   -- the names the person removed
local running = nil                  -- the action being followed
local kosmos_ready = false           -- a new Kosmos starts next
local failures = {}                  -- name -> { word, verb, line, was }
local opened = {}                    -- name -> Show Details is open
local sheet = nil

--------------------------------------------------------------------------
-- Words.
--------------------------------------------------------------------------

-- A kind, as the sidebar says it, in the drawing's order.
local KINDS = {
  { "bundle", "Bundles" },
  { "game", "Games" }, { "emulator", "Emulators" }, { "application", "Applications" },
  { "system", "System" }, { "developer", "Developer" }, { "sandbox", "Sandboxes" },
}
local KIND_WORD = {
  bundle = "Bundle",
  game = "Game", emulator = "Emulator", application = "Application",
  system = "System", developer = "Developer", sandbox = "Sandbox",
}

-- What a manifest's `needs` asks for, in words.
local USES = { network = "Network", audio = "Sound", tiles = "Map tiles", gpu = "Graphics",
               bluetooth = "Bluetooth", camera = "Camera", microphone = "Microphone" }

-- One sentence for each word `pkg` fails with (`packages.lua`).
local WHY = {
  damaged = "The download is damaged, so nothing changed.",
  unreachable = "Couldn't reach the package server, so nothing changed.",
  ["other-version"] = "It needs another version of Kosmos, so nothing changed.",
  space = "There isn't enough room on the disk, so nothing changed.",
  skipped = "It needs a package that didn't update, so it stays as it was.",
  other = "Nothing changed.",
}

local function words_of(text)
  local out = {}

  for w in tostring(text or ""):gmatch("%S+") do out[#out + 1] = w:lower() end

  return out
end

local function title_of(name)
  local p = by_name[name]

  return p and p.title or name
end

-- "Music and Video Player", "A, B and C".
local function joined(list)
  if #list <= 1 then return list[1] or "" end

  return table.concat(list, ", ", 1, #list - 1) .. " and " .. list[#list]
end

local function about_of(p)
  if (p.about or "") ~= "" then return p.about end

  return KIND_WORD[p.kind] or "Package"
end

-- The packages bundle `p` brings, and how many of them are here. The ones
-- the person removed don't count.
local function members_of(p)
  local out, here, count = {}, 0, 0

  for _, name in ipairs(words_of(p.depends)) do
    local q = by_name[name]

    if q then
      local s = states[name] and states[name][1] or "absent"
      local m = { p = q, state = s, left_out = s == "absent" and removed[name] }

      out[#out + 1] = m
      if not m.left_out then count = count + 1 end
      if s ~= "absent" then here = here + 1 end
    end
  end

  return out, here, count
end

-- "3 of 6 installed", "All installed".
local function bundle_state(p)
  local _, here, count = members_of(p)

  return here == 0 and "None installed" or here >= count and "All installed"
         or ("%d of %d installed"):format(here, count)
end

local icon_of

-- A package's icon. A bundle's is its first four apps in one tile.
local function draw_icon(g, x, y, p, size)
  if p.kind ~= "bundle" then return g:icon(x, y, icon_of(p), size) end

  local apps = {}

  for _, want_app in ipairs{ true, false } do
    for _, m in ipairs(members_of(p)) do
      if ((m.p.section or "") ~= "") == want_app and #apps < 4 then apps[#apps + 1] = m.p end
    end
  end

  local edge = size // 16
  local each = (size - 3 * edge) // 2

  g:fill_round(x, y, size, size, theme.line, size // 5)
  if #apps < 3 then y = y + (each + edge) // 2 end

  for i, q in ipairs(apps) do
    g:icon(x + edge + ((i - 1) % 2) * (each + edge), y + edge + ((i - 1) // 2) * (each + edge), icon_of(q), each)
  end
end

function icon_of(p)
  -- A file in the icon set, as `gc:icon` takes it: a bare name drew
  -- nothing, so every row and the details stood without their icon.
  local name = (p.icon or "") ~= "" and p.icon or "app"

  return name:match("%.png$") and name or name .. ".png"
end

--------------------------------------------------------------------------
-- The index, fetched without holding the window.
--------------------------------------------------------------------------

local fetching = nil
local recount

local function fetch_index()
  if not server or fetching then return end

  problem = nil
  fetching = coroutine.create(function()
    local opts = { pause = function(conn) coroutine.yield(conn) end }
    local text, why, word = packages.fetch_index(server, opts)

    -- The new Kosmos is offered with no packages of its own there yet.
    kosmos = packages.offer(server, opts)
    if not text and kosmos then text = "" end

    return text, why, word
  end)
end

local function step_fetch()
  if not fetching then return false end

  local ok, a, b, word = coroutine.resume(fetching)

  if coroutine.status(fetching) ~= "dead" then return false end

  fetching = nil

  if not ok or not a then
    problem, unsigned = tostring(ok and b or a), word == "unsigned"
    print("packages: the server did not answer: " .. problem)
    recount()
    return true
  end

  index, by_name, problem = packages.parse(a), {}, nil
  if kosmos then table.insert(index, 1, kosmos) end

  for _, p in ipairs(index) do by_name[p.name] = p end

  recount()

  if TELL then
    local said = {}

    for _, p in ipairs(index) do
      local s, m = states[p.name][1], states[p.name][2]

      said[#said + 1] = p.name .. "=" .. s .. (m and (" " .. m.version) or "")
    end

    print(("packages: listed %d from %s"):format(#index, server))
    print("packages: states " .. table.concat(said, ", "))
  end

  return true
end

--------------------------------------------------------------------------
-- What each package is here.
--------------------------------------------------------------------------

-- The packages the window knows: the server's, or with no index what is
-- installed, from the manifests kept in /Home/Packages - so Remove still
-- works with the server gone.
local function known()
  return index or on_disk
end

-- Each package's state, worked out again when something changed rather
-- than on every paint: an index arrived, or an action finished.
function recount()
  states = {}
  removed = packages.removed()
  kosmos_ready = kosmos ~= nil and use("/Kosmos/Libraries/selfupdate.lua").ready()

  if not index then
    on_disk, by_name = packages.all_installed(), {}

    table.sort(on_disk, function(a, b) return (a.title or a.name) < (b.title or b.name) end)

    for _, m in ipairs(on_disk) do
      m.title = m.title or m.name
      m.bytes, m.zip = tonumber(m.bytes) or 0, tonumber(m.zip) or 0
      m.depends, m.needs = m.depends or "", m.needs or ""
      by_name[m.name] = m
      states[m.name] = { "installed", m }
    end
  else
    for _, p in ipairs(index) do
      local m = packages.installed(p.name)

      if not m then
        states[p.name] = { "absent" }
      elseif packages.current(p) then
        states[p.name] = { "installed", m }
      else
        states[p.name] = { "update", m }
      end
    end

    -- A bundle after its packages: what it has left, and that download.
    for _, p in ipairs(index) do
      if p.kind == "bundle" then
        local left = packages.missing(p, by_name)

        p.zip = 0
        for _, q in ipairs(left) do p.zip = p.zip + (q.zip or 0) end
        states[p.name] = { #left == 0 and "installed" or "absent" }
      end
    end
  end

  if index and chosen and not by_name[chosen] then chosen = nil end

  if not chosen then
    for _, p in ipairs(known()) do
      if states[p.name][1] == "update" then chosen = p.name break end
    end

    chosen = chosen or (known()[1] and known()[1].name)
  end
end

local function state(p)
  local s = states[p.name]

  return s and s[1] or "absent", s and s[2]
end

local function matches(p)
  if kind ~= "all" and p.kind ~= kind then return false end
  if query == "" then return true end

  local hay = ((p.title or p.name) .. " " .. (p.about or "") .. " " .. p.name):lower()

  return hay:find(query, 1, true) ~= nil
end

-- What each plan member is doing, from the report: "waiting", "coming"
-- (with how many bytes of its own), "installing", "done", "failed".
local function progress_of(p)
  local r = running

  if r and p.kind == "bundle" and r.bundle == p.name then return "coming", r.got end
  if not r or not r.at[p.name] then return nil end
  if r.failed[p.name] then return "failed" end
  if r.finished[p.name] then return "done" end
  if r.verb == "remove" then return "removing" end

  local from, size = r.at[p.name], p.zip or 0

  if r.got >= from + size then return "installing" end
  if r.got > from then return "coming", r.got - from end

  return "waiting"
end

-- The sections of the list: Updates, Installed, Not installed - each
-- package where it was when an action began, until the action ends, so a
-- row being updated does not jump to Installed halfway through.
local function sections()
  local bundles, ups, ins, abs = {}, {}, {}, {}

  for _, p in ipairs(known()) do
    if matches(p) then
      local s = (running and running.was[p.name]) or state(p)

      if p.kind == "bundle" then bundles[#bundles + 1] = p
      elseif s == "update" then ups[#ups + 1] = p
      elseif s == "installed" then ins[#ins + 1] = p
      else abs[#abs + 1] = p end
    end
  end

  local out = {}

  if #bundles > 0 then out[#out + 1] = { key = "bundle", title = "Bundles", rows = bundles } end
  if #ups > 0 then out[#out + 1] = { key = "update", title = "Updates", rows = ups } end
  if #ins > 0 then
    out[#out + 1] = { key = "installed", title = "Installed", rows = ins,
                      note = (index and not kosmos_ready and #ups == 0 and query == "" and kind == "all") and "Up to date" or nil }
  end
  if #abs > 0 then out[#out + 1] = { key = "absent", title = "Not installed", rows = abs } end

  return out
end

--------------------------------------------------------------------------
-- An action: `pkg` in a process of its own, followed by its report.
--------------------------------------------------------------------------

local function close_sheet()
  if sheet then sheet:close() end
  sheet = nil
end

local function run(verb, names, plan)
  if running then return end

  local report = ("/Temporary/packages-%d.txt"):format(sys.ticks() % 1000000007)
  local words = verb .. (names and #names > 0 and (" " .. table.concat(names, " ")) or "")
              .. (FROM and (" --from " .. FROM) or "") .. " --report " .. report

  fs.write(report, "")
  local reply, why = fs.send("/Running/wm", { type = "launch", program = "pkg", args = words, wait = false })

  if not reply or not reply.ok then
    print("packages: pkg would not start: " .. tostring(why or (reply and reply.error)))
    return
  end

  --
  -- **The plan, as `pkg` will follow it**: each package's first byte in the
  -- report's running total, and the state it had, so its row stays in its
  -- section and the report's bytes say which one is coming in.
  --
  local r = { verb = verb, report = report, plan = {}, at = {}, was = {},
              got = 0, total = 0, failed = {}, finished = {}, lines = {} }

  for _, n in ipairs(names or {}) do
    if verb == "install" and by_name[n] and by_name[n].kind == "bundle" then r.bundle = n end
  end

  if verb == "remove" then
    for _, n in ipairs(names) do if by_name[n] then r.plan[#r.plan + 1] = by_name[n] end end
  else
    if not plan then
      local asked = names

      if verb == "update" then
        asked = {}
        for _, p in ipairs(index or {}) do
          if state(p) == "update" then asked[#asked + 1] = p.name end
        end
      end

      plan = packages.plan(asked, by_name) or {}
    end

    r.plan = plan
  end

  for _, p in ipairs(r.plan) do
    r.at[p.name] = r.total
    r.was[p.name] = state(p)
    r.total = r.total + (p.zip or 0)
    failures[p.name] = nil
  end

  running = r
  print(("packages: running pkg %s"):format(words:gsub(" %-%-report .*$", "")))
end

local function follow()
  local r = running

  if not r then return false end

  local text = fs.read(r.report)

  if type(text) ~= "string" or text == "" then return false end

  local lines, final = {}, nil

  for l in text:gmatch("[^\n]+") do lines[#lines + 1] = l end

  for i, l in ipairs(lines) do
    local got = l:match("^progress (%d+) %d+$")
    local name, word = l:match("^failed (%S+) (%S+)$")

    if got then
      r.got = math.max(r.got, tonumber(got))
    elseif name then
      -- The package's own sentence is the next line (`packages.lua`).
      r.failed[name] = { word = word, line = lines[i + 1] }
    end
  end

  -- Which have gone in, by what is on the disk: the kept manifest is the
  -- last thing an install writes.
  for _, p in ipairs(r.plan) do
    if not r.finished[p.name] and not r.failed[p.name] and r.verb ~= "remove"
       and r.got >= r.at[p.name] + (p.zip or 0) and packages.current(p) then
      r.finished[p.name] = true
    end
  end

  final = lines[#lines]

  if final == "done ok" or final == "done failed" then
    for name, f in pairs(r.failed) do
      local was = r.was[name]
      local m = packages.installed(name)

      failures[name] = { word = f.word, line = f.line, was = m and m.version,
                         verb = r.verb == "remove" and "remove" or was == "update" and "update" or "install" }
      print(("packages: failed %s %s"):format(name, f.word))
    end

    print(("packages: %s - %s"):format(final, tostring(lines[#lines - 1] or final)))
    files.remove(r.report)
    running = nil
    recount()
    return true
  end

  return true
end

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

local win, err = ui.window{ title = "Packages", w = W, h = H, x = 120, y = 80, header = true }

if not win then
  print("packages: " .. tostring(err))
  return
end

local search = ui.field{ w = 230, text = "", hint = "Search", icon = "search", name = "Search" }

search.on_change = function(_, text)
  query, top = tostring(text or ""):lower(), 0
end

local more = ui.iconbutton{ icon = "more" }

more.on_click = function()
  local m = win:open_menu(win.origin_x + more.x, win.origin_y + L.head, {
    { text = "Check for Updates", on_choose = function() fetch_index() end },
  })

  if m and TELL then print("packages: more menu") end
end

local head = ui.header{ x = 0, y = 0, w = W, title = "Packages", right = { search, more }, title_bar = true }

local BODY_H = H - L.head
local LIST_X, LIST_W = SIDE_W, W - SIDE_W - DETAIL_W
local DETAIL_X = W - DETAIL_W

--
-- **Each part follows the window's edges** (`ui.md` 16.4's follow modes):
-- the sidebar its left, the list both sides, the details its right (Diego,
-- 1 December 2026: "packages app still wont resize correctly when
-- maiximized"). What draws reads its own view's width, never the size it
-- opened at.
--
-- **The sidebar is kinds only**, with no counts: what has an update and
-- what is installed are the list's sections, and each count is said once,
-- in its section's heading (`uireview.md` rule 5).
--
local side_ground = ui.view{ x = 0, y = L.head, w = SIDE_W, h = BODY_H,
                             follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, theme.sunken)
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
end

local side = ui.sidebar{ x = 0, y = L.head + 10, w = SIDE_W - 1, h = BODY_H - 10,
                         follow = { "left", "top", "bottom" }, items = {}, selected = "all" }

local side_said = nil

-- The kinds there are packages of, and nothing for a kind with none.
local function side_items()
  local have = {}

  for _, p in ipairs(known()) do have[p.kind or ""] = true end

  local items, said = { { id = "all", name = "All" } }, "all"

  for _, k in ipairs(KINDS) do
    if have[k[1]] then
      if #items == 1 then items[#items + 1] = { gap = true, rule = true } end
      items[#items + 1] = { id = k[1], name = k[2] }
      said = said .. " " .. k[1]
    end
  end

  if said ~= side_said then
    side_said = said
    side.items = items
    if kind ~= "all" and not have[kind] then kind, side.selected = "all", "all" end
  end
end

side.on_select = function(_, id)
  kind, top = id, 0
  print("packages: showing " .. tostring(id))
end

--
-- **The list**: a banner when the server is away, then the sections, each
-- a heading with its count and a rounded card of rows.
--
local list = ui.view{ x = LIST_X, y = L.head, w = LIST_W, h = BODY_H,
                      follow = { "left", "right", "top", "bottom" } }
local targets = {}                   -- what a press can land on, from the last paint
local tall = 0                       -- how tall the content is, for the wheel
local told_rows = nil

local ask_install, ask_remove, row_menu

-- A button drawn in a row or on a heading, its right edge at `x`.
local function row_button(g, x, y, text, primary)
  local w, h = ui.button_size(text)

  g:button(x - w, y, text, { go = primary })
  return x - w, w, h
end

-- A dot in the accent and a word: something under way.
local function busy_status(g, x, y, text, bg)
  local d, fh = 8, gfx.height()

  g:fill_round(x, y + (fh - d) // 2, d, d, theme.accent, d // 2)
  g:text(x + d + 6, y, text, theme.text_dim, bg, "ui")
  return d + 6 + gfx.measure(text)
end

local function status_width(text) return 14 + gfx.measure(text) end

local function choose(p)
  chosen = p.name
  print("packages: chose " .. p.name)
end

-- What sits at a row's right, as a width and a drawing: the progress of an
-- action, a failure, or the row's own control.
local function row_right(p, s)
  local doing, got = progress_of(p)
  local size = files.size(p.zip or 0)

  if doing == "coming" then
    local words = files.size(got) .. " of " .. size

    return math.max(BAR_W, gfx.measure(words)), function(g, x, y, rh)
      local ty = y + (rh - gfx.height() - 9) // 2
      local w = math.max(BAR_W, gfx.measure(words))

      g:text(x + w - gfx.measure(words), ty, words, "text_dim")
      g:fill_round(x + w - BAR_W, ty + gfx.height() + 4, BAR_W, 5, theme.line, 3)
      g:fill_round(x + w - BAR_W, ty + gfx.height() + 4,
                   math.max(5, BAR_W * got // math.max(1, p.zip or 1)), 5, theme.accent, 3)
    end, nil, (got / math.max(1, p.zip or 1))
  elseif doing == "installing" or doing == "removing" then
    local words = doing == "removing" and "Removing\u{2026}" or "Installing\u{2026}"

    return gfx.measure(words), function(g, x, y, rh)
      g:text(x, y + (rh - gfx.height()) // 2, words, "text_dim")
    end, nil, doing == "installing" and 1 or nil
  elseif doing == "waiting" then
    return gfx.measure("Waiting"), function(g, x, y, rh)
      g:text(x, y + (rh - gfx.height()) // 2, "Waiting", "text_dim")
    end
  elseif doing == "done" then
    local words = running.was[p.name] == "update" and "Updated" or "Installed"

    return status_width(words), function(g, x, y, rh)
      ui.status(g, x, y + (rh - gfx.height()) // 2, { tone = "ok", text = words })
    end
  end

  local f = failures[p.name] or (doing == "failed" and running.failed[p.name])

  if f then
    local words = (f.verb or (s == "update" and "update" or "install")) == "update" and "Not updated"
                  or s == "absent" and "Not installed" or "Not removed"
    local again = not running and "Try Again" or nil
    local bw = again and (gfx.measure(again) + 24 + 10) or 0

    return status_width(words) + bw, function(g, x, y, rh)
      ui.status(g, x, y + (rh - gfx.height()) // 2, { tone = "bad", text = words })
    end, again
  end

  if s == "installed" and p.kind == "bundle" then
    return 0, function() end
  end

  if s == "installed" then
    return 24, function(g, x, y, rh)
      g:text(x, y + (rh - gfx.height()) // 2, "\u{b7}\u{b7}\u{b7}", "text_dim")
    end, "more"
  end

  local verb = (not running) and (s == "update" and "Update" or "Install") or nil
  local bw = verb and (gfx.measure(verb) + 24 + 10) or 0

  return gfx.measure(size) + bw, function(g, x, y, rh)
    g:text(x, y + (rh - gfx.height()) // 2, size, "text_dim")
  end, verb
end

local function press_row_button(p, verb)
  print(("packages: pressed %s on %s"):format(verb, p.name))
  chosen = p.name

  if verb == "Update" then
    run("install", { p.name })
  elseif verb == "Install" then
    ask_install(p)
  elseif verb == "Try Again" then
    local f = failures[p.name]

    if f and f.verb == "remove" then ask_remove(p)
    elseif f and f.verb == "update" then run("install", { p.name })
    else ask_install(p) end
  end
end

function list:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  targets = {}
  side_items()

  local x0, w = PAD, self.w - 2 * PAD
  local y = 14 - top
  local said = {}

  local function target(tx, ty, tw, th, key, act)
    targets[#targets + 1] = { x = tx, y = ty, w = tw, h = th, key = key, act = act }
  end

  --
  -- **The server away, in one line**: what is installed still shows, from
  -- the disk, and Remove still works, because removing asks the server
  -- nothing (`uireview.md` rule 8).
  --
  if not index then
    local words = (not server) and "No package server"
                  or problem and unsigned and "Kosmos didn't sign this list."
                  or problem and "Couldn't reach the package server."
                  or "Connecting\u{2026}"
    local bh = 44

    g:fill_round(x0, y, w, bh, theme.raised, L.card_r)
    g:frame_round(x0, y, w, bh, theme.line_soft, L.card_r)
    g:text(x0 + 12, y + (bh - gfx.height()) // 2, words, "text", theme.raised, "ui")

    if server and problem then
      local bx, bw, bh2 = row_button(g, x0 + w - 9, y + (bh - 31) // 2, "Try Again", false)

      target(bx, y + (bh - 31) // 2, bw, bh2, "try again", function()
        print("packages: pressed Try Again on the server")
        fetch_index()
      end)
      said[#said + 1] = ("server@%d,%d=Try Again@%d,%d"):format(self.x + x0 + w // 2, self.y + y + bh // 2,
                                                                 self.x + bx + bw // 2, self.y + y + bh // 2)
    end

    y = y + bh + 4
  end

  local secs = sections()

  if #secs == 0 then
    local words = query ~= "" and "No matches" or index and "No packages" or nil

    if words then
      g:text((self.w - gfx.measure(words)) // 2, y + 40, words, "text_dim", theme.window, "ui")
    end
  end

  for _, sec in ipairs(secs) do
    -- The heading: its name, its count, and what it does or says.
    local hy = y + HEADING - 8 - gfx.height("heading")

    g:text(x0 + 2, hy, sec.title, "text", theme.window, "heading")

    local count = tostring(#sec.rows)
    local cx = x0 + 2 + gfx.measure(sec.title, "heading") + 8

    g:text(cx, hy + gfx.height("heading") - gfx.height(), count, "text_dim", theme.window, "ui")

    if sec.key == "update" then
      if running and running.verb == "update" then
        local n, at = #running.plan, 0

        for i, p in ipairs(running.plan) do
          local d = progress_of(p)
          if d ~= "done" and d ~= "failed" then at = i break end
        end

        local words = ("Updating %d of %d"):format(at > 0 and at or n, n)

        g:text(x0 + w - 2 - gfx.measure(words), hy + gfx.height("heading") - gfx.height(),
               words, "text_dim", theme.window, "ui")
      elseif not running and index then
        local by = y + HEADING - 32
        local bx, bw, bh = row_button(g, x0 + w, by, "Update All", true)

        target(bx, by, bw, bh, "update all", function()
          print("packages: pressed Update All")
          run("update")
        end)
        said[#said + 1] = ("updates@%d,%d=Update All@%d,%d"):format(self.x + x0 + w // 2, self.y + by + bh // 2,
                                                                    self.x + bx + bw // 2, self.y + by + bh // 2)
      end
    elseif sec.note then
      g:text(x0 + w - 2 - gfx.measure(sec.note), hy + gfx.height("heading") - gfx.height(),
             sec.note, "text_dim", theme.window, "ui")
    end

    y = y + HEADING

    -- The card, and its rows.
    local rows, card_h = {}, 0

    for _, p in ipairs(sec.rows) do
      local s = state(p)
      local rw, paint, button, ring = row_right(p, s)
      local bw = button and button ~= "more" and (gfx.measure(button) + 24 + 10) or 0
      local room = w - 12 - ICON - 12 - rw - 12 - 12
      local lines = ui.wrapped(p.kind == "bundle" and bundle_state(p) or about_of(p), room, "ui", 2)
      local rh = math.max(ROW, 8 + gfx.height("label") + #lines * gfx.height() + 8)

      rows[#rows + 1] = { p = p, s = s, rw = rw, paint = paint, button = button, bw = bw,
                          ring = ring, lines = lines, h = rh, room = room }
      card_h = card_h + rh
    end

    card_h = card_h + math.max(0, #rows - 1)

    g:fill_round(x0, y, w, card_h, theme.raised, L.card_r)
    g:frame_round(x0, y, w, card_h, theme.line_soft, L.card_r)

    for i, r in ipairs(rows) do
      local p, rh = r.p, r.h

      if i > 1 then
        g:fill(x0 + 1, y, w - 2, 1, theme.line_soft)
        y = y + 1
      end

      if y + rh > 0 and y < self.h then
        local bg = theme.raised

        if p.name == chosen then
          bg = theme.line_soft

          if i == 1 or i == #rows then
            g:fill_round(x0 + 1, y, w - 2, rh, bg, L.card_r - 1)
          else
            g:fill(x0 + 1, y, w - 2, rh, bg)
          end
        end

        local ix, iy = x0 + 12, y + (rh - ICON) // 2

        draw_icon(g, ix, iy, p, ICON)

        if r.ring then
          g:install_mark(ix, iy, ICON, r.ring)
        elseif r.s == "absent" and p.kind ~= "bundle" and not progress_of(p) then
          g:install_mark(ix, iy, ICON, "offered")
        end

        local tx = ix + ICON + 12
        local ty = y + (rh - gfx.height("label") - #r.lines * gfx.height()) // 2

        g:text(tx, ty, ui.fitted(p.title or p.name, r.room, "label"), "text", bg, "label")
        ty = ty + gfx.height("label")

        for _, line in ipairs(r.lines) do
          g:text(tx, ty, line, "text_dim", bg, "ui")
          ty = ty + gfx.height()
        end

        local right = x0 + w - 12

        if r.button and r.button ~= "more" then
          local by = y + (rh - 31) // 2
          local bx, bw, bh = row_button(g, right, by, r.button, r.button == "Install")
          local verb = r.button

          target(bx, by, bw, bh, "button " .. p.name, function() press_row_button(p, verb) end)
          said[#said + 1] = ("%s@%d,%d=%s@%d,%d"):format(p.name, self.x + x0 + w // 3, self.y + y + rh // 2,
                                                          verb, self.x + bx + bw // 2, self.y + by + bh // 2)
          right = bx - 10
        else
          said[#said + 1] = ("%s@%d,%d"):format(p.name, self.x + x0 + w // 3, self.y + y + rh // 2)
        end

        r.paint(g, right - r.rw + r.bw, y, rh)

        if r.button == "more" then
          local mx = right - 24
          target(mx - 6, y, 36, rh, "more " .. p.name, function()
            chosen = p.name
            row_menu(p, self.x + mx, self.y + y + rh - 6)
          end)
        end

        target(x0, y, w, rh, "row " .. p.name, function() choose(p) end)
      end

      y = y + rh
    end

    y = y + 6
  end

  tall = y + top + 14

  if TELL then
    local line = table.concat(said, " | ")

    if line ~= told_rows then
      told_rows = line
      print("packages: rows " .. line)
    end
  end
end

function list:wheel(n)
  local most = math.max(0, tall - self.h)

  top = math.max(0, math.min(most, top + n * ROW))
  return true
end

local function target_at(px, py)
  for _, t in ipairs(targets) do
    if px >= t.x and px < t.x + t.w and py >= t.y and py < t.y + t.h then return t.key, t.act end
  end
end

function list:mouse(action, x, y)
  return ui.click(self, action, x, y, target_at)
end

-- A right click on any row: its menu.
function list:on_context(x, y)
  for _, t in ipairs(targets) do
    local name = t.key:match("^row (.+)$")

    if name and x >= t.x and x < t.x + t.w and y >= t.y and y < t.y + t.h then
      chosen = name
      row_menu(by_name[name], self.x + x, self.y + y)
      return true
    end
  end

  return false
end

--
-- **A package's menu**: Open for one with a program, Show in Tracker for
-- one that is installed, and Remove…; Install or Update first where that
-- is what the row offers.
--
local function program_here(p)
  local program = packages.program_of(p)

  return program and fs.getattr(program) and program or nil
end

local function open(p)
  local program = program_here(p)

  if not program then return end

  print("packages: opening " .. program)
  fs.send("/Running/wm", { type = "launch", program = program, wait = false })
end

-- Kosmos's own row: a new one is on the stick and starts next.
local function waiting_restart(p)
  return p.name == "kosmos" and not running and kosmos_ready
end

local function restart()
  fs.send("/Running/wm", { type = "power", action = "restart" })
end

local function show_in_tracker(p)
  local m = packages.installed(p.name)
  local into = (m and m.into) or p.into

  if not into then return end

  fs.send("/Running/wm", { type = "launch", program = "tracker", args = files.quote(into), wait = false })
end

function row_menu(p, x, y)
  if not p then return end

  local s = state(p)
  local items = {}

  if not running and s == "absent" and index then
    items[#items + 1] = { text = "Install", on_choose = function() ask_install(p) end }
  elseif not running and s == "update" then
    items[#items + 1] = { text = "Update", on_choose = function() run("install", { p.name }) end }
  end

  if p.kind == "bundle" then
    -- Its packages are what a person opens and removes.
  elseif p.name == "kosmos" then
    if waiting_restart(p) then items[#items + 1] = { text = "Restart", on_choose = restart } end
  elseif s ~= "absent" then
    if program_here(p) then items[#items + 1] = { text = "Open", on_choose = function() open(p) end } end
    items[#items + 1] = { text = "Show in Tracker", on_choose = function() show_in_tracker(p) end }

    if not running then
      items[#items + 1] = { separator = true }
      items[#items + 1] = { text = "Remove\u{2026}", on_choose = function() ask_remove(p) end }
    end
  end

  if #items == 0 then return end

  win:open_menu(win.origin_x + x, win.origin_y + y, items)
  if TELL then print("packages: " .. p.name .. "'s menu") end
end

--
-- **The details**: the chosen package, its state, what went wrong if
-- something did, its buttons, and its facts as rows in a card.
--
local detail = ui.view{ x = DETAIL_X, y = L.head, w = DETAIL_W, h = BODY_H,
                        follow = { "right", "top", "bottom" } }
local detail_buttons = {}            -- { button, text }
local detail_said = nil
local told_buttons = nil

-- The facts, by title and in words; a fact with nothing to say left out.
local function facts_of(p, s, m)
  local out = {}

  if p.kind == "bundle" then return out end

  if s == "update" then
    out[#out + 1] = { "Installed", m and m.version or "" }
    out[#out + 1] = { "Available", p.version or "" }
  else
    out[#out + 1] = { "Version", (m and m.version) or p.version or "" }
    if waiting_restart(p) then out[#out + 1] = { "Next start", p.version } end
  end

  if (p.zip or 0) > 0 then out[#out + 1] = { "Download", files.size(p.zip) } end
  if (p.bytes or 0) > 0 then out[#out + 1] = { "On disk", files.size(p.bytes) } end
  if s ~= "absent" and (m and m.into or p.into) then out[#out + 1] = { "Location", m and m.into or p.into, keep_end = true } end

  local uses = {}

  for _, n in ipairs(words_of(p.needs)) do
    uses[#uses + 1] = USES[n] or (n:sub(1, 1):upper() .. n:sub(2))
  end

  if #uses > 0 then out[#out + 1] = { "Uses", table.concat(uses, ", ") } end

  local needs = {}

  for _, n in ipairs(words_of(p.depends)) do
    local q = by_name[n]
    needs[#needs + 1] = { title_of(n), (q and state(q) == "absent") and "Not installed" or nil }
  end

  if #needs > 0 then out[#out + 1] = { "Requires", list = needs } end

  if s ~= "absent" then
    local by = {}

    for _, n in ipairs(packages.needed_by(p.name)) do by[#by + 1] = { title_of(n) } end
    if #by > 0 then out[#out + 1] = { "Required by", list = by } end
  end

  return out
end

-- The buttons a package offers now, in order: the first is the verb.
local function actions_of(p, s)
  local out = {}
  local f = failures[p.name]

  if running then
    if s ~= "absent" and program_here(p) and not running.at[p.name] then
      out[#out + 1] = { "Open", function() open(p) end }
    end
    return out, f
  end

  if f then
    out[#out + 1] = { "Try Again", function() press_row_button(p, "Try Again") end, go = true, err = true }
    out[#out + 1] = { opened[p.name] and "Hide Details" or "Show Details",
                      function() opened[p.name] = not opened[p.name] end, err = true }
  end

  if s == "absent" then
    if index and not f then out[#out + 1] = { "Install", function() ask_install(p) end, go = true } end
  else
    if s == "update" and not f then
      out[#out + 1] = { "Update", function() run("install", { p.name }) end, go = true }
    end
    if program_here(p) then out[#out + 1] = { "Open", function() open(p) end } end

    if p.kind == "bundle" then
      -- Nothing of its own to remove.
    elseif waiting_restart(p) then
      out[#out + 1] = { "Restart", restart, go = true }
    elseif p.name ~= "kosmos" then
      out[#out + 1] = { "Remove\u{2026}", function() ask_remove(p) end }
    end
  end

  return out, f
end

local function place_buttons(self, acts, ax, ay, ex, ey)
  -- Built again only when what they say changes; moved every paint.
  local said = {}

  for _, a in ipairs(acts) do said[#said + 1] = a[1] end
  said = table.concat(said, "|") .. "@" .. tostring(chosen)

  if said ~= detail_said then
    detail_said = said

    for _, b in ipairs(detail_buttons) do self:remove(b.button) end
    detail_buttons = {}

    for _, a in ipairs(acts) do
      local b = ui.button{ text = a[1], go = a.go }
      local act, text = a[2], a[1]

      b.on_click = function()
        print("packages: pressed " .. text)
        act()
      end

      self:add(b)
      detail_buttons[#detail_buttons + 1] = { button = b, text = text, err = a.err }
    end
  end

  for _, b in ipairs(detail_buttons) do
    local bt = b.button

    if b.err then
      bt.x, bt.y = ex, ey
      ex = ex + bt.w + 8
    else
      bt.x, bt.y = ax, ay
      ax = ax + bt.w + 8
    end
  end
end

function detail:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, 1, self.h, theme.line_soft)

  local p = chosen and by_name[chosen]

  if not p then
    place_buttons(self, {}, 0, 0, 0, 0)
    return
  end

  local s, m = state(p)
  local x, y, w = 16, 18, self.w - 32
  local doing, got = progress_of(p)

  -- The icon, the title, and its state under it.
  draw_icon(g, x, y, p, 64)

  if doing == "coming" or doing == "installing" then
    g:install_mark(x, y, 64, doing == "installing" and 1 or got / math.max(1, p.zip or 1))
  elseif s == "absent" and not doing and p.kind ~= "bundle" then
    g:install_mark(x, y, 64, "offered")
  end

  local tx, room = x + 64 + 14, w - 64 - 14
  local ty = y + (64 - gfx.height("title") - gfx.height()) // 2

  g:text(tx, ty, ui.fitted(p.title or p.name, room, "title"), "text", theme.window, "title")
  ty = ty + gfx.height("title")

  local f = failures[p.name]

  if doing and doing ~= "done" and doing ~= "failed" then
    local words = running.verb == "remove" and "Removing"
                  or running.was[p.name] == "update" and "Updating" or "Installing"

    busy_status(g, tx, ty, words, theme.window)
  elseif doing == "done" then
    ui.status(g, tx, ty, { tone = "ok", text = running.was[p.name] == "update" and "Updated" or "Installed" },
              theme.window)
  elseif f then
    ui.status(g, tx, ty, { tone = "bad", text = f.verb == "update" and "Not updated"
                                               or f.verb == "remove" and "Not removed" or "Not installed" },
              theme.window)
  else
    local tone, words = "ok", "Installed"

    if p.kind == "bundle" then
      tone, words = s == "installed" and "ok" or "warn", bundle_state(p)
    elseif waiting_restart(p) then tone, words = "warn", "Restart to start it"
    elseif s == "update" then tone, words = "warn", "Update available"
    elseif s == "absent" then tone, words = "off", "Not installed" end

    ui.status(g, tx, ty, { tone = tone, text = words }, theme.window)
  end

  y = y + 64 + 12

  for _, line in ipairs(ui.wrapped(about_of(p), w, "ui", 4)) do
    g:text(x, y, line, "text", theme.window, "ui")
    y = y + gfx.height()
  end

  y = y + 12

  local acts = actions_of(p, s)
  local ex, ey = 0, 0

  --
  -- **What went wrong, on the package it belongs to** (`uireview.md` rule
  -- 8): what happened and what it means, Try Again, and `pkg`'s own words
  -- under Show Details, closed until asked for.
  --
  if f then
    local heading = (f.verb == "update" and "Couldn't update %s" or f.verb == "remove"
                     and "Couldn't remove %s" or "Couldn't install %s"):format(p.title or p.name)
    local body = f.verb == "remove" and "Some of its files may still be there."
                 or (WHY[f.word] or WHY.other)

    if f.verb == "update" and f.was and f.word ~= "skipped" then
      body = body .. (" Version %s is still installed."):format(f.was)
    end

    local hl = ui.wrapped(heading, w - 24, "label", 2)
    local bl = ui.wrapped(body, w - 24, "ui", 4)
    local pl = opened[p.name] and ui.wrapped(f.line or "", w - 40, "label", 6) or {}
    local box_h = 12 + #hl * gfx.height("label") + 2 + #bl * gfx.height() + 10 + 28 + 12
                  + (#pl > 0 and (#pl * gfx.height("label") + 18) or 0)

    -- The look's own colours, so it reads on a light look and a dark
    -- one: its raised surface, edged and titled in its colour for wrong.
    -- The mockup's fixed dark red left a dark title on a dark card.
    g:fill_round(x, y, w, box_h, theme.raised, L.card_r)
    g:frame_round(x, y, w, box_h, theme.bad, L.card_r)

    local by = y + 12

    for _, line in ipairs(hl) do
      g:text(x + 12, by, line, theme.bad, theme.raised, "label")
      by = by + gfx.height("label")
    end

    by = by + 2

    for _, line in ipairs(bl) do
      g:text(x + 12, by, line, "text", theme.raised, "ui")
      by = by + gfx.height()
    end

    by = by + 10
    ex, ey = x + 12, by
    by = by + 28 + 10

    if #pl > 0 then
      local ph = #pl * gfx.height("label") + 12

      g:fill_round(x + 12, by, w - 24, ph, theme.console, 6)

      for i, line in ipairs(pl) do
        g:text(x + 20, by + 6 + (i - 1) * gfx.height("label"), line, theme.console_text, theme.console, "label")
      end
    end

    y = y + box_h + 14
  end

  local has_row = false

  for _, a in ipairs(acts) do if not a.err then has_row = true end end

  place_buttons(self, acts, x, y, ex, ey)

  if has_row then y = y + 28 + 16 end

  -- A bundle's packages, each with its own state.
  if p.kind == "bundle" then
    local members, row = members_of(p), 36

    g:fill_round(x, y, w, #members * row, theme.raised, L.card_r)
    g:frame_round(x, y, w, #members * row, theme.line_soft, L.card_r)

    for i, mem in ipairs(members) do
      local words = mem.left_out and "Removed by you" or mem.state == "absent" and "Not installed"
                    or mem.state == "update" and "Needs an update" or "Installed"
      local ty2 = y + (row - gfx.height()) // 2

      if i > 1 then g:fill(x + 1, y, w - 2, 1, theme.line_soft) end
      draw_icon(g, x + 10, y + 6, mem.p, 24)
      g:text(x + 43, ty2, ui.fitted(mem.p.title or mem.p.name, w - 63 - gfx.measure(words), "ui"),
             "text", theme.raised, "ui")
      g:text(x + w - 10 - gfx.measure(words), ty2, words, "text_dim", theme.raised, "ui")
      y = y + row
    end
  end

  -- The facts, as rows in a card.
  local facts = facts_of(p, s, m)
  local label_w, fh = 92, gfx.height()
  local rows_h = {}
  local card_h = 0

  for i, fact in ipairs(facts) do
    local n = fact.list and #fact.list or 1

    rows_h[i] = 14 + n * fh
    card_h = card_h + rows_h[i] + (i > 1 and 1 or 0)
  end

  if #facts > 0 then
    g:fill_round(x, y, w, card_h, theme.raised, L.card_r)
    g:frame_round(x, y, w, card_h, theme.line_soft, L.card_r)

    local vx, vroom = x + 12 + label_w, w - 24 - label_w

    for i, fact in ipairs(facts) do
      if i > 1 then
        g:fill(x + 1, y, w - 2, 1, theme.line_soft)
        y = y + 1
      end

      g:text(x + 12, y + 7, fact[1], "text_dim", theme.raised, "ui")

      if fact.list then
        for j, item in ipairs(fact.list) do
          local iy = y + 7 + (j - 1) * fh
          local words = ui.fitted(item[1], vroom - (item[2] and status_width(item[2]) + 8 or 0), "ui")

          g:text(vx, iy, words, "text", theme.raised, "ui")

          if item[2] then
            ui.status(g, vx + gfx.measure(words) + 8, iy, { tone = "off", text = item[2] }, theme.raised)
          end
        end
      else
        g:text(vx, y + 7, ui.fitted(tostring(fact[2]), vroom, "ui", fact.keep_end), "text", theme.raised, "ui")
      end

      y = y + rows_h[i]
    end
  end
end

-- For its suite: where the details' buttons are, each time they change.
local function tell_buttons()
  local said = {}

  for _, b in ipairs(detail_buttons) do
    local bt = b.button

    said[#said + 1] = ("%s@%d,%d"):format(b.text, detail.x + bt.x + bt.w // 2, detail.y + bt.y + bt.h // 2)
  end

  local line = tostring(chosen) .. ": " .. table.concat(said, " | ")

  if line ~= told_buttons then
    told_buttons = line
    print("packages: buttons " .. line)
  end
end

local draw_detail = detail.draw

function detail:draw(g)
  draw_detail(self, g)
  if TELL then tell_buttons() end
end

--------------------------------------------------------------------------
-- The questions, in a sheet: what comes with an install, what goes with a
-- removal - the button saying what it does (`uireview.md` rule 7).
--------------------------------------------------------------------------

local SHEET_W = 420

-- A list of packages in a sheet: each icon, title, and a size at the right.
local function sheet_rows(list_of, size_of, y)
  local v = ui.view{ x = 20, y = y, w = SHEET_W - 40, h = #list_of * 40 + math.max(0, #list_of - 1) }

  function v:draw(g)
    g:fill_round(0, 0, self.w, self.h, theme.window, L.card_r)
    g:frame_round(0, 0, self.w, self.h, theme.line_soft, L.card_r)

    local ry = 0

    for i, q in ipairs(list_of) do
      if i > 1 then g:fill(1, ry, self.w - 2, 1, theme.line_soft) ry = ry + 1 end

      g:icon(10, ry + 4, icon_of(q), ICON)
      g:text(10 + ICON + 10, ry + (40 - gfx.height("label")) // 2, ui.fitted(q.title or q.name, self.w - 140, "label"),
             "text", theme.window, "label")

      local size = size_of(q)

      g:text(self.w - 10 - gfx.measure(size), ry + (40 - gfx.height()) // 2, size, "text_dim", theme.window, "ui")
      ry = ry + 40
    end
  end

  return v
end

-- A sheet: a title, a sentence, the packages, a line under them, Cancel and
-- the verb.
local function ask(title, sentence, list_of, size_of, under, verb, go)
  close_sheet()

  local y = 46
  local said = ui.wrapped(sentence, SHEET_W - 40, "ui", 3)
  local parts = {}

  for _, line in ipairs(said) do
    parts[#parts + 1] = ui.label{ x = 20, y = y, w = SHEET_W - 40, text = line, color = "text_dim", role = "ui" }
    y = y + gfx.height() + 2
  end

  y = y + 8

  if #list_of > 0 then
    parts[#parts + 1] = sheet_rows(list_of, size_of, y)
    y = y + parts[#parts].h + 10
  end

  if under then
    parts[#parts + 1] = ui.label{ x = 20, y = y, w = SHEET_W - 40, text = under, color = "text_dim", role = "ui" }
    y = y + gfx.height() + 12
  end

  local yes = ui.button{ text = verb, go = true }
  local no = ui.button{ text = "Cancel" }
  local h = y + yes.h + 18

  yes.x, yes.y = SHEET_W - 20 - yes.w, y
  no.x, no.y = yes.x - 8 - no.w, y

  sheet = ui.sheet{ title = title, w = SHEET_W, h = h }

  for _, part in ipairs(parts) do sheet:put(part) end
  sheet:put(no)
  sheet:put(yes)

  no.on_click = function()
    print("packages: pressed Cancel")
    close_sheet()
  end
  yes.on_click = function()
    print("packages: pressed " .. verb)
    close_sheet()
    go()
  end

  win:add(sheet)

  if TELL then
    local px, py = sheet.panel.x, sheet.panel.y

    print(("packages: sheet %s: Cancel@%d,%d | %s@%d,%d"):format(title,
          px + no.x + no.w // 2, py + no.y + no.h // 2, verb, px + yes.x + yes.w // 2, py + yes.y + yes.h // 2))
  end
end

-- "Install Both", "Install 3 Packages".
local function counted(verb, n)
  if n == 1 then return verb end
  if n == 2 then return verb .. " Both" end

  return ("%s %d Packages"):format(verb, n)
end

-- Install, with what it depends on asked about first; a package with
-- nothing to bring installs at once.
function ask_install(p)
  local plan, why = packages.plan({ p.name }, by_name)

  if not plan then
    print("packages: " .. tostring(why))
    failures[p.name] = { word = "other", verb = "install", line = why }
    return
  end

  if #plan <= 1 or p.kind == "bundle" then
    run("install", { p.name }, plan)
    return
  end

  local also, total = {}, 0

  for _, q in ipairs(plan) do
    if q.name ~= p.name then also[#also + 1] = q.title or q.name end
    total = total + (q.zip or 0)
  end

  local title = p.title or p.name
  local sentence = ("%s needs %s, so Kosmos installs %s too."):format(title, joined(also),
                                                                      #also == 1 and "it" or "them")

  -- The one asked for first, as the drawing has it.
  local shown_plan = { p }

  for _, q in ipairs(plan) do if q.name ~= p.name then shown_plan[#shown_plan + 1] = q end end

  ask("Install " .. title .. "?", sentence, shown_plan, function(q) return files.size(q.zip or 0) end,
      files.size(total) .. " to download.", counted("Install", #plan),
      function() run("install", { p.name }, plan) end)
end

function ask_remove(p)
  local needs = packages.needed_by(p.name)
  local names, going = { p.name }, { p }

  for _, n in ipairs(needs) do
    names[#names + 1] = n
    going[#going + 1] = by_name[n] or { name = n, title = n, bytes = 0 }
  end

  local title = p.title or p.name
  local sentence, under

  if #needs > 0 then
    local them = {}

    for _, n in ipairs(needs) do them[#them + 1] = title_of(n) end

    sentence = ("%s %s it, so Kosmos removes %s too."):format(
                 joined(them), #needs == 1 and "needs" or "need", #needs == 1 and "it" or "them")
    under = "The files you made with them stay."
  else
    sentence, going, under = "The files you made with it stay.", {}, nil
  end

  ask("Remove " .. title .. "?", sentence, going, function(q) return files.size(q.bytes or 0) end,
      under, counted("Remove", #names), function() run("remove", names) end)
end

win:add(head)
win:add(side_ground)
win:add(side)
win:add(list)
win:add(detail)

--------------------------------------------------------------------------
-- The clock: the index, and the action being followed.
--------------------------------------------------------------------------

local clock = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local was_running = false
local told_window = false

function clock:tick()
  step_fetch()
  follow()
  side_items()

  -- An action finished: the index again, since what is installed changed.
  if was_running and not running then fetch_index() end
  was_running = running ~= nil

  if TELL and not told_window and more.x then
    told_window = true
    print(("packages: window at %d,%d"):format(win.origin_x or 0, win.origin_y or 0))
  end
end

win:add(clock)

-- A new size, said for a harness: what the kit's follow modes made of it.
function win:on_resize(w, h)
  if TELL then
    print(("packages: laid out at %dx%d; list at %d, %d wide; details at %d, %d wide")
          :format(w, h, list.x, list.w, detail.x, detail.w))
  end
end

if not server then
  problem = "no package server"
end

recount()
fetch_index()
win.tick_every = counter_hz // 4
win:run()
