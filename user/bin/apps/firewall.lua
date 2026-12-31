-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Firewall window: whether this computer is protected, who may reach
-- each service, and who was stopped.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon firewall
-- kosmos: name Firewall
-- kosmos: section System
-- kosmos: about Who may reach this computer, and who was stopped
-- kosmos: needs firewall
-- kosmos: words security protect block port network
-- kosmos: place incoming | Who May Connect | incoming services ports allow
-- kosmos: place activity | Blocked Connections | activity refused stopped log
-- kosmos: folders Apps read
--
--   firewall [incoming [PROGRAM] | activity]
--
-- `docs/firewall.md`, drawn in `docs/firewall.html`. Everything is asked
-- of `firewalld` on the window's worker, through `firewall.lua`. A click is
-- drawn at once and the answer after it corrects what is drawn.

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = use("/Kosmos/Libraries/theme.lua")
local firewall = use("/Kosmos/Libraries/firewall.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local files = use("/Kosmos/Libraries/files.lua")

local L = ui.layout
local W, H, SIDE = 760, 690, 200
local LOG_MOST = 100

local PAGES = { { id = "overview", name = "Overview", icon = "shield" },
                { id = "incoming", name = "Incoming", icon = "download" },
                { id = "activity", name = "Activity", icon = "activity" } }
local NAME = {}

for _, p in ipairs(PAGES) do NAME[p.id] = p.name end

local words = files.words(args or "")
local page = NAME[words[1]] and words[1] or "overview"
local open_first = page == "incoming" and words[2]     -- whose sheet to open

local win, err = ui.window{ title = "Firewall", w = W, h = H, x = 180, y = 90, header = true }

if not win then
  print("firewall: " .. tostring(err))
  return
end

local now                           -- what `firewall.look` last said
local trouble                       -- or why it said nothing
local changing = 0                  -- changes sent and not yet answered
local rebuild, reach_sheet, blocked_sheet, block_sheet, refused_sheet

local header = ui.header{ x = 0, y = 0, w = W, title = "Firewall", title_bar = true,
                          right = { ui.dots(function()
                            local items = { { heading = true, text = "Show" } }

                            for _, p in ipairs(PAGES) do
                              items[#items + 1] = { text = p.name, line = p.icon, mark = page == p.id,
                                                    on_choose = function() rebuild(p.id) end }
                            end

                            items[#items + 1] = { heading = true, text = "Services" }
                            items[#items + 1] = { text = "Open Servers", on_choose = function()
                              fs.send("/Running/wm", { type = "launch", program = "servers" })
                            end }
                            items[#items + 1] = ui.shortcuts_foot()
                            return items
                          end) } }

local cards = ui.cards{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head, width = 480,
                        scrolls = true }

local side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2, name = "Pages",
                         items = PAGES, selected = page, follow = { "left", "top", "bottom" },
                         on_select = function(_, id) rebuild(id) end }

local ground = ui.view{ x = 0, y = 0, w = SIDE, h = H, follow = { "left", "top", "bottom" } }

function ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, "line_soft")
end

win:add(ground)
win:add(side)
win:add(cards)
win:add(header)

--------------------------------------------------------------------------
-- Asking.
--------------------------------------------------------------------------

local LOOK = [[return use("/Kosmos/Libraries/firewall.lua").look(...)]]
local ACT = [[return use("/Kosmos/Libraries/firewall.lua").act(...)]]
local looking, last_look, shown = false, 0, nil

local function want() return { log = page == "activity" and LOG_MOST or nil } end

-- Whether what a page draws has changed, as one string.
local function drawn(st)
  local out = { tostring(trouble) }

  local function add(t)
    for _, v in ipairs(t) do out[#out + 1] = tostring(v) end
  end

  if st then
    add{ st.on, st.ping, st.guard, st.cut, st.home, st.vpn_home, st.here.kind, st.here.name,
         st.vpn.kind, st.vpn.name, st.stopped, st.addresses, st.line, st.first, st.last }
    for _, p in ipairs(st.programs) do add{ p.file, p.reach, table.concat(p.chosen), p.port, p.running } end
    for _, b in ipairs(st.blocks) do add{ b.address, b.left ~= nil } end
    for _, e in ipairs(page == "activity" and st.activity or {}) do add{ e.at, e.address, e.count, e.ports, e.port } end
  end

  return table.concat(out, "|")
end

local function heard(st, why)
  if st then st.activity = st.activity or now and now.activity end
  now, trouble = st, not st and tostring(why or "no answer") or nil

  if drawn(now) ~= shown then rebuild() end
end

local function look()
  if looking then return end

  looking, last_look = true, sys.ticks()
  win:ask(LOOK, want(), function(st, why)
    looking = false
    if changing == 0 then heard(st, why) end
  end, "look")
end

-- One change: `firewall[call]`, drawn first by whoever calls this.
local function act(call, ...)
  local a = want()

  a.call, a.with = call, { ... }
  changing = changing + 1
  win:ask(ACT, a, function(st, why)
    changing = changing - 1

    if not st then
      print("firewall: it did not change: " .. tostring(why))
      refused_sheet(tostring(why))
    end

    if changing == 0 and st then heard(st) elseif changing == 0 then look() end
  end, call)
  rebuild()
end

--------------------------------------------------------------------------
-- The pages.
--------------------------------------------------------------------------

local function button(text, on_click)
  local b = ui.button{ text = text, on_click = on_click }

  b:fit()
  return b
end

local function flag(name, others)
  return ui.switch{ on = now[name], on_change = function(_, on)
    now[name] = on
    act("set", { [name] = on })
  end }
end

local function state()
  if now.line then
    return { icon = "warning", ink = "bad", title = "Couldn't read the settings",
             note = ("Nobody can connect. The firewall doesn't understand line %d of its settings.")
                    :format(now.line),
             control = button("Start Over", function() act("reset") end) }
  end

  local b = { icon = "shield", ink = "good", title = "This computer is protected",
              control = flag("on") }

  b.control.name = "Firewall"

  if not now.on then
    b.icon, b.ink, b.title = "unshielded", "bad", "The firewall is off"
    b.note = "Any computer that finds this one can reach the services you turned on."
  elseif now.cut then
    b.title, b.note = "Everything is disconnected", "Nothing comes in and nothing goes out."
  elseif now.here.kind == "none" then
    b.note = "This computer is not on a network."
  elseif not now.home then
    b.note = "This is a Public network. Nobody on it can reach this computer."
  else
    b.note = "Your local network can reach only what you turned on."

    for _, p in ipairs(now.programs) do
      if p.running and p.reach == "anyone" then
        b.note = ("Others can reach only what you turned on. %s answers the internet "
                  .. "too."):format(p.name)
      end
    end
  end

  return b
end

local function network_row(n, home, call, set)
  local note

  if call == "vpn" then
    note = "This computer is " .. n.name .. " on it"
  else
    note = n.kind == "wifi" and "Wi-Fi" or "Cable"
    if now.first then note = ("%s, %s to %s"):format(note, ipv4.text(now.first), ipv4.text(now.last)) end
  end

  return { label = call == "vpn" and "VPN" or n.kind == "wifi" and n.name or "Wired network", note = note,
           control = ui.dropdown{ name = call == "vpn" and "VPN" or "Network",
                                  choices = { { true, "Home" }, { false, "Public" } }, value = home,
                                  on_change = function(_, v)
                                    now[set] = v
                                    act(call, v)
                                  end } }
end

local function overview()
  local networks = {}

  if now.here.kind ~= "none" then
    networks[1] = network_row(now.here, now.home, "network", "home")
  else
    networks[1] = { label = "Not connected" }
  end

  if now.vpn.kind ~= "none" then
    networks[2] = network_row(now.vpn, now.vpn_home, "vpn", "vpn_home")
  end

  return { { banner = state() },
           { name = "This network", rows = networks,
             note = "Home lets the services you turned on answer the computers near you. Public "
                    .. "answers nobody, for a caf\u{e9}, a hotel or an airport. A network you have not "
                    .. "used before starts as Public." },
           { name = "Today", rows = {
               { label = "Connections refused", value = tostring(now.stopped),
                 note = now.addresses == 0 and "it stopped nobody"
                        or ("from %d address%s"):format(now.addresses, now.addresses == 1 and "" or "es"),
                 control = button("Show", function() rebuild("activity") end) } } },
           { name = "In a hurry", rows = {
               { label = "Disconnect everything",
                 note = "Nothing in and nothing out, until you turn it off", control = flag("cut") } } } }
end

-- Who may reach a program. Choosing computers opens a sheet.
local function reach_control(p)
  return ui.dropdown{ name = p.name, value = p.reach,
                      choices = { { "nobody", "Nobody" }, { "chosen", "Chosen computers", more = true },
                                  { "local", "Local network" }, { "anyone", "Anyone" } },
                      on_change = function(self, v)
                        if v == "chosen" then
                          self.value = p.reach
                          reach_sheet(p, "chosen")
                          return
                        end

                        p.reach = v
                        act("program", p.file, v)
                      end }
end

-- The program's row in what was last heard, or one with nothing said yet.
local function program(file)
  for _, p in ipairs(now.programs) do
    if p.file == file then return p end
  end

  local s

  for _, v in ipairs(firewall.SERVICES) do if v.file == file then s = v end end

  return { file = file, name = s and s.name or firewall.name(file), icon = s and s.icon or "source",
           reach = "local", chosen = {}, running = false }
end

local function port_text(p, speaks)
  return (speaks and speaks .. ", " or "") .. (p.datagrams and "datagrams, " or "") .. "port " .. p.port
end

local function incoming()
  local services, others, is_service = {}, {}, {}

  for _, s in ipairs(firewall.SERVICES) do
    local p = program(s.file)

    is_service[s.file] = true
    services[#services + 1] = p.running
      and { icon = s.icon, label = s.name, note = port_text(p, s.speaks), control = reach_control(p) }
      or { icon = s.icon, label = s.name, note = "off in Servers", value = "Not running" }
  end

  for _, p in ipairs(now.programs) do
    if not is_service[p.file] then
      others[#others + 1] = { icon = p.icon, label = p.name,
                              note = p.running and port_text(p) or "not running", control = reach_control(p) }
    end
  end

  local out = { { name = "Services on this computer", rows = services,
                  note = now.on and not now.home and now.here.kind ~= "none"
                         and "This is a Public network, so nobody on it can reach any of them."
                         or "Turn services on in Servers. Everything else is closed." } }

  if #others > 0 then out[2] = { name = "Programs that accept connections", rows = others } end

  out[#out + 1] = { name = "How this computer answers",
                    rows = { { label = "Answer when another computer looks for it",
                               note = "ping, on a Home network", control = flag("ping") },
                             { label = "Block an address that fails to sign in",
                               note = "10 tries in a minute, for 15 minutes", control = flag("guard") } },
                    actions = { button("Blocked Addresses\u{2026}", function() blocked_sheet() end) } }
  return out
end

local function blocked(address)
  for _, b in ipairs(now.blocks) do
    if b.address == address then return b end
  end
end

local function event_row(e)
  local who = ipv4.text(e.address)
  local title = e.ports > 1 and ("%s, %d ports"):format(who, e.ports)
                or e.port ~= 0 and ("%s to port %d"):format(who, e.port)
                or e.why == "passwords" and who or who .. ", ping"
  local b = blocked(e.address)
  local note = firewall.why(e, e.name)
  local control

  if e.why == "passwords" then
    note = e.count .. " wrong passwords"
    if b and b.left and now.now then
      note = ("%s; blocked until %s"):format(note, clock.time_string(clock.at(now.now + b.left)))
    end
  end

  if b then
    control = button("Unblock", function() act("unblock", e.address) end)
  elseif (e.why == "chosen" or e.why == "nobody") and e.program then
    control = button("Allow\u{2026}", function() reach_sheet(program(e.program), "chosen", e.address) end)
  else
    control = button("Block\u{2026}", function() block_sheet(e.address) end)
  end

  control.name = control.text:match("^%a+") .. " " .. who
  return { lead = clock.time_string(clock.at(e.at)), label = title, note = note, control = control }
end

local function activity()
  local out, day = {}, nil

  for _, e in ipairs(now.activity or {}) do
    local d = now.now and clock.day_word(e.at, now.now) or ""

    if d ~= day then
      day = d
      out[#out + 1] = { name = d:sub(1, 1):upper() .. d:sub(2), rows = {} }
    end

    out[#out].rows[#out[#out].rows + 1] = event_row(e)
  end

  if #out == 0 then
    out[1] = { rows = { { label = now.activity and "The firewall stopped nobody"
                                 or "Reading\u{2026}" } } }
  else
    out[#out + 1] = { actions = { button("Clear", function()
      now.activity = {}
      act("clear")
    end) } }
  end

  out[#out].note = "Kosmos keeps this list for seven days on this computer. It records who and "
                   .. "where, never what they sent."
  return out
end

local PAGE = { overview = overview, incoming = incoming, activity = activity }

rebuild = function(id)
  if id and id ~= page then
    page, cards.scroll, last_look = id, 0, 0
    side.selected = id
  end

  header.sub = NAME[page]
  shown = drawn(now)
  cards:set(now and PAGE[page]() or { { banner = { icon = trouble and "warning" or "shield",
    ink = trouble and "bad" or "accent",
    title = trouble and "The firewall did not answer" or "Asking the firewall\u{2026}",
    note = trouble or "" } } })
  win.dirty = true

  if now then
    print(("firewall: %s, %s, %s; %d refused"):format(page, not now.on and "off" or now.cut and "cut" or "on",
          now.home and "Home" or "Public", now.stopped))
  end
end

--------------------------------------------------------------------------
-- The sheets.
--------------------------------------------------------------------------

local sheet

local function show(s)
  if sheet then sheet:close() end

  s.on_close = function(self) if sheet == self then sheet = nil end end
  sheet = s
  win:add(s)
end

local function close() if sheet then sheet:close() end end

-- A line in a sheet's list: words or a field, and a button at its right.
local function pick(s, x, w, what, b)
  local row = s:line(ui.view{ x = 0, y = 0, w = w, h = 40, stretch = false })

  row.x = x

  function row:draw(g)
    g:fill_round(0, 0, self.w, self.h, "sunken", theme.radius.control)
    g:frame_round(0, 0, self.w, self.h, "line_soft", theme.radius.control)
  end

  b.x, b.y = w - b.w - 8, (40 - b.h) // 2
  what.x, what.y = 12, (40 - what.h) // 2
  what.w = b.x - 20
  row:add(what)
  row:add(b)
end

-- The local network's part of an address, to begin a new one with.
local function beginning()
  return now.first and ipv4.text(now.first):match("^(%d+%.%d+%.%d+%.)") or ""
end

--
-- Who may reach `p`: one of four answers, and the computers chosen. `add` is
-- an address to begin the list with. The sheet is made again as the list
-- changes, so what is picked is kept in `picked`.
--
reach_sheet = function(p, reach, add)
  local picked = { table.unpack(p.chosen) }
  local typed, complaint

  local function put(address)
    for _, a in ipairs(picked) do if a == address then return end end
    picked[#picked + 1] = address
  end

  if add then put(add) end

  local function build()
    local sub

    for _, s in ipairs(firewall.SERVICES) do if s.file == p.file then sub = s.who end end

    local s = ui.sheet{ title = p.name, sub = sub or "Who may reach this program.", w = 430 }
    local field

    local function radio(value, text)
      s:line(ui.radio{ text = text, on = reach == value, on_change = function()
        typed = field and field.text
        reach = value
        build()
      end })
    end

    local function take()
      local address = ipv4.bytes(field.text)

      if address then put(address) end
      return address
    end

    s:top(62)
    radio("nobody", "Nobody")
    radio("chosen", "Chosen computers")

    if reach == "chosen" then
      for i, address in ipairs(picked) do
        local b = button("Remove", function()
          typed = field.text
          table.remove(picked, i)
          build()
        end)

        b.name = "Remove " .. ipv4.text(address)
        pick(s, 42, 370, ui.label{ text = ipv4.text(address), role = "ui", h = gfx.height("ui") }, b)
      end

      field = ui.field{ w = 200, text = typed or beginning(), name = "Address" }
      pick(s, 42, 370, field, button("Add", function()
        complaint = not take() and field.text .. " is not an address: it is four numbers, as in 192.168.0.31."
        typed = complaint and field.text or nil
        build()
      end))
    end

    radio("local", "Local network")
    radio("anyone", "Anyone, the internet too")
    s:text(complaint or "A computer without a fixed address may get another one later.",
           complaint and "bad" or nil)
    s:foot{ { "Save", function()
      -- An address typed and not added counts.
      if reach == "chosen" and field.text ~= beginning() and field.text ~= "" and not take() then
        complaint = field.text .. " is not an address: it is four numbers, as in 192.168.0.31."
      elseif reach == "chosen" and #picked == 0 then
        complaint = "Add a computer first, or choose Nobody."
      else
        close()
        p.reach, p.chosen = reach, reach == "chosen" and picked or {}
        act("program", p.file, reach, picked)
        return
      end

      typed = field.text
      build()
    end, true }, { "Cancel", close } }
    show(s)
    if field then win:focus_on(field) end
  end

  build()
end

blocked_sheet = function()
  local complaint, typed

  local function build()
    local s = ui.sheet{ title = "Blocked Addresses", sub = "They cannot reach this computer.", w = 430 }

    s:top(62)

    for i, b in ipairs(now.blocks) do
      local text = ipv4.text(b.address)
                   .. (b.left and (", for %d more min"):format((b.left + 59) // 60) or "")
      local unblock = button("Unblock", function()
        table.remove(now.blocks, i)
        act("unblock", b.address)
        build()
      end)

      unblock.name = "Unblock " .. ipv4.text(b.address)
      pick(s, 18, 394, ui.label{ text = text, role = "ui", h = gfx.height("ui") }, unblock)
    end

    local field = ui.field{ w = 200, text = typed or "", name = "Address", hint = "192.168.0.31" }

    pick(s, 18, 394, field, button("Block", function()
      local address = ipv4.bytes(field.text)

      typed, complaint = field.text, nil

      if not address then
        complaint = "An address is four numbers, as in 192.168.0.31."
      else
        typed = nil
        if not blocked(address) then
          now.blocks[#now.blocks + 1] = { address = address }
          act("block", address)
        end
      end

      build()
    end))

    if complaint then s:text(complaint, "bad") end
    s:foot{ { "Done", close, true } }
    show(s)
    win:focus_on(field)
  end

  build()
end

block_sheet = function(address)
  local text = ipv4.text(address)
  local s = ui.sheet{ title = ("Block %s?"):format(text), w = 400 }

  s:text("It will not reach this computer again, on any network, until you unblock it.")
  s:foot{ { "Block", function()
    close()
    now.blocks[#now.blocks + 1] = { address = address }
    act("block", address)
  end, true }, { "Cancel", close } }
  show(s)
end

refused_sheet = function(why)
  local s = ui.sheet{ title = "The firewall did not change", w = 400 }

  s:text(why:sub(1, 1):upper() .. why:sub(2) .. ".")
  s:foot{ { "Done", close, true } }
  show(s)
end

-- The program a word from another window means: its file, its file's name,
-- or a service's `id`.
local function named(word)
  for _, list in ipairs{ firewall.SERVICES, now.programs } do
    for _, p in ipairs(list) do
      if p.id == word or p.file == word or firewall.name(p.file) == word then return program(p.file) end
    end
  end
end

--------------------------------------------------------------------------

function win:on_key(c)
  if c == 27 and sheet then
    close()
    return true
  end
end

local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

function win:on_frame()
  self.poll_wait_ticks = 125

  if changing == 0 and sys.ticks() - last_look >= HZ then look() end

  if open_first and now then
    local p = named(open_first)

    if p then reach_sheet(p, p.reach) end
    open_first = nil
  end

  return false
end

rebuild()
look()
win:run()
