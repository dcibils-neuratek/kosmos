-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon remoteterm
-- kosmos: name Remote Terminal
-- kosmos: section Internet
-- kosmos: about A terminal on another computer, over SSH
-- kosmos: needs sshclient
-- kosmos: folders Logs, Settings/Hosts, Settings/SSH
-- Remote Terminal: the machines you use in a list, and a terminal on any of
-- them in a tab, over SSH (`docs/sshclient.md`, drawn in
-- `docs/sshclient.html`; agreed 2 December 2026, every decision as
-- recommended, and built to the drawing detail by detail on 3 December).
--
-- **Two windows, as the drawing has them**, each a process of this file:
--
--   - **Remote Terminal**, the hosts: the field at the top that connects to
--     an address without saving it, a search, the saved hosts - each with
--     its icon, its name, where it is, and a green dot while a session to
--     it is open - and the recent connections under them; New Host... and
--     Keys at the foot. The chosen host on the right: its name, Edit... and
--     Connect, its settings in a card, and its open sessions, each with
--     Show and Disconnect. Keys is this computer's key and the hosts that
--     sign in with it. New Host... and Edit... are one sheet, with a
--     Connection tab and a Terminal tab.
--   - **Remote Sessions** (`remoteterm --session host:M700`), the terminals:
--     a tab a session on the terminal's dark ground, a dot of its state on
--     each and a "+" after them, each a real terminal from the VT Kit -
--     `vi`, `top` and `less` draw as in any xterm, the keys go as a terminal
--     sends them, and a resize is told to the server. When the connection
--     ends the tab keeps what it showed, dimmed, with Connection closed and
--     Reconnect over it. The server's key and the password are sheets here,
--     over the session that asked.
--
-- **The two talk through `/Running`**, by properties: the hosts window
-- writes `open` (a host to connect to), `show` and `disconnect` of Remote
-- Sessions, starting it when it is not open, and reads its `sessions` every
-- two seconds for the dots and the Open sessions card; Remote Sessions
-- writes `edit` and `raise` of Remote Terminal for Settings... and New
-- Session.... Every one of those goes through the window's worker
-- (`window:ask`), so neither window waits on the other.
--
--   - **The server's key** is checked against what this machine has kept
--     (`knownhosts.lua`, the `ssh` program's file): a new key is a sheet
--     with its fingerprint and *Connect and Remember*; a changed one stops
--     the connection, nothing sent, and offers *Forget the Old Key...*.
--   - **The password** is asked in a sheet only after the server has
--     proved its key, as `ssh` asks; it is a Lua string here for that
--     moment and handed to the SSH Kit, which keeps it only until it is
--     sent. Ticked *Remember in Passwords*, it is kept in the keyring, kind
--     SSH, once the server has let it in, and tried first next time.
--   - **This computer's key**: a host set to sign in with it is signed in
--     by the keyring, which holds the private half and signs for the SSH
--     Kit; the window never sees it. Keys shows its fingerprint and copies
--     the public line for `authorized_keys`.
--   - **Scrollback, Copy and Log to File**: a session keeps its host's
--     Lines kept (2000 unless it says otherwise), read with the wheel or
--     Shift-Page Up; a selection with the pointer is copied; and what the
--     far side prints can be laid in a file in `/Home/Logs`.
--   - **Keepalive**: a `keepalive@openssh.com` every host's `keepalive`
--     seconds (30 when the switch is on, 0 for none), and the session ended
--     when four in a row go unanswered.
--
-- **What it stands on**: the SSH Kit and the VT Kit, as the `ssh` program
-- does; `remotehosts.lua` for the saved hosts, a file each in
-- `/Home/Settings/Hosts`, with no secret in any; `knownhosts.lua` for the
-- servers' keys; `termschemes.lua` and `textsize.lua` for the look of a
-- session, the Terminal's own.
--
-- **Nothing waits in a click.** Looking a name up, making the connection
-- and starting the SSH Kit can take seconds, so every one goes through
-- `ask` below, which lets the window draw "Connecting..." first. The key
-- exchange is no wait at all: the kit is stepped from `on_frame` with
-- whatever has arrived, so the window draws and takes keys the whole time.
--
-- **A session's bytes never cross Lua** (`docs/sshclient.md` T2): its
-- channel is bound to its VT Kit terminal (`s:bind`), so the SSH Kit feeds
-- the terminal in C and answers its replies, and a pump hands this window
-- one `output` event saying how much arrived. The grid is drawn, scrolled,
-- selected and typed into by `termview.lua`, the Terminal's own (T5).
--
-- **The keyring is reached through the `sshclient` door** (`sshclient_door`,
-- nil when init did not grant it): passwords of kind SSH, and this
-- computer's key, which only signs (`sshkeyproto.h`, `SSHID_OP_*`). Without
-- the door the windows work as before, asking for a password each time.

local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local netstream = use("/Kosmos/Libraries/netstream.lua")
local textsize = use("/Kosmos/Libraries/textsize.lua")
local termschemes = use("/Kosmos/Libraries/termschemes.lua")
local remotehosts = use("/Kosmos/Libraries/remotehosts.lua")
local knownhosts = use("/Kosmos/Libraries/knownhosts.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local termview = use("/Kosmos/Libraries/termview.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local ssh = use("/Kosmos/Kits/ssh")

local L = ui.layout
local theme = ui.theme
local PROGRAM = "/Kosmos/Apps/remoteterm.lua"
local HOSTS_NAME, SESSIONS_NAME = "Remote Terminal", "Remote Sessions"
local TRIES = 3                 -- wrong passwords before the session ends
local TERM = "xterm-256color"
local UNANSWERED = 4            -- keepalives in a row unanswered that end a session
local LOG_DIR = "/Home/Logs"
local LOG_BYTES = 1024 * 1024   -- a session's log region: one pump's output, at most
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local DOOR = sshclient_door     -- the keyring's `sshclient` door, or nil
local LISTEN_S = 2              -- the hosts window reads the sessions this often

local function say(...) print("remoteterm: " .. string.format(...)) end

-- What this process is: `--session <host>` is the sessions window, and
-- anything else the hosts window, an address handed in connecting at once.
local handed = tostring(args or ""):match("^%s*(.-)%s*$")
local SESSION_ROLE = handed:match("^%-%-session%f[%s%z]") ~= nil

if SESSION_ROLE then handed = handed:gsub("^%-%-session%s*", "") end

--------------------------------------------------------------------------
-- Shared by both windows.
--------------------------------------------------------------------------

local function label_of(h)
  return h.name or remotehosts.said(h)
end

-- What a host's password is kept under in the keyring: `ssh://address:port`.
local function service_of(h)
  return ("ssh://%s:%d"):format(h.address, h.port or 22)
end

-- **A host as one window hands it the other**: `host:M700` for a saved one,
-- `address:diego@m700:2222` for one typed and not saved.
local function spec_of(h)
  if h.name and remotehosts.get(h.name) then return "host:" .. h.name end

  return "address:" .. remotehosts.said(h)
end

local function host_of(spec)
  local kind, rest = tostring(spec or ""):match("^(%a+):(.*)$")

  if kind == "host" then return remotehosts.get(rest) end

  if kind == "address" then
    local where = remotehosts.parse(rest)

    if where then
      return { address = where.address, port = where.port, user = where.user or "",
               backspace = "delete", colours = "" }
    end
  end

  return nil
end

-- What the worker runs to write the other window's property, starting it
-- with `launch` when it is not open. True when it was told or started.
local TELL = [[
local a = ...

if fs.getattr(a.to) then
  local ok, told = pcall(fs.write, a.to .. "/" .. a.prop, a.value)

  if ok and told then return true end
end

if a.launch then
  local reply, why = fs.send("/Running/wm", { type = "launch", program = a.program,
                                              args = a.launch })

  if reply then return true, "started" end
  return nil, tostring(why)
end

return nil, "not open"
]]

-- A window brought to the front: its own handle, asked of the window manager.
local function raise(win)
  if win.handle then fs.send("/Running/wm", { type = "raise", window = win.handle }) end
end

--
-- **A group card**, as the drawing's: a rounded frame on the sunken ground,
-- `rows` of 44 each with a rule between, every row's label at the left in
-- the label face (and a dim second line), and its value against the right,
-- dim, in the monospace face when it is an address, a port or a key.
--
local ROW_H = 44
local INSET = 14

local function mono_face() return ui.sized("mono", 15) end

local function draw_card(g, x, y, w, rows)
  local h = #rows * ROW_H

  g:fill_round(x, y, w, h, theme.sunken, theme.radius.card)
  g:frame_round(x, y, w, h, theme.line_soft, theme.radius.card)

  for i, row in ipairs(rows) do
    local ry = y + (i - 1) * ROW_H

    if i > 1 then g:fill(x + 1, ry, w - 2, 1, theme.line_soft) end

    local lx = x + INSET + (row.dot and 20 or 0)

    if row.dot then
      g:fill_round(x + INSET, ry + (ROW_H - 8) // 2, 8, 8,
                   row.dot == "live" and theme.good or theme.track, 4)
    end

    local value = row[2] and tostring(row[2]) or nil
    local face = row.mono and mono_face() or "ui"
    local vw = value and math.min(gfx.measure(value, face), w // 2) or 0
    local room = w - (lx - x) - INSET - vw - 12 - (row.room or 0)

    if row.sub then
      local both = gfx.height("label") + 2 + gfx.height("ui")
      local ty = ry + (ROW_H - both) // 2

      g:text(lx, ty, ui.fitted(row[1], room, "label"), theme.text, nil, "label")
      g:text(lx, ty + gfx.height("label") + 2, ui.fitted(row.sub, room, row.sub_mono
             and mono_face() or "ui"), theme.text_dim, nil, row.sub_mono and mono_face() or "ui")
    else
      g:text(lx, ry + (ROW_H - gfx.height("label")) // 2, ui.fitted(row[1], room, "label"),
             row.dim and theme.text_dim or theme.text, nil, "label")
    end

    if value then
      g:text(x + w - INSET - vw, ry + (ROW_H - gfx.height(face)) // 2,
             ui.fitted(value, vw, face), theme.text_dim, nil, face)
    end
  end

  return y + h
end

-- A group's name above its card, in the label face, as the drawing's.
local function draw_group_label(g, x, y, words)
  g:text(x + 3, y, words, theme.text, nil, "label")
  return y + gfx.height("label") + 7
end

-- A key's fingerprint shortened as the drawing has it: `SHA256:q3Vb...8fKw`.
local function short_print(fp)
  fp = tostring(fp or "")

  local kind, body = fp:match("^(%w+):(.+)$")

  if not body or #body <= 12 then return fp end

  return kind .. ":" .. body:sub(1, 4) .. "\u{2026}" .. body:sub(-4)
end

--------------------------------------------------------------------------
-- The hosts window.
--------------------------------------------------------------------------

local function hosts_main()
  -- Tall enough for a host's settings, the tallest sheet, with its foot.
  local W, H = 900, L.head + 600
  local SIDE_W = 250
  local FOOT_H = 52

  local saved = remotehosts.list()      -- the saved hosts, by name
  local recent = remotehosts.recent()   -- the last connections, newest first
  local live = {}                       -- the sessions window's sessions, as last read
  local chosen = nil                    -- the row on the right: { kind =, host = }
  local detail = {}                     -- what the right side says of it, worked out once
  local sheet = nil                     -- the sheet up, if any
  local said = ""                       -- a sentence after something failed
  local page = "hosts"                  -- "hosts", or "keys"
  local identity = nil                  -- this computer's key, once the keyring has said
  local identity_said = nil             -- or why it has not

  local refresh_list, select_row, show_host_sheet, edit_by_name, show_page   -- below

  local win, err

  win, err = ui.window{ title = HOSTS_NAME, w = W, h = H, x = 120, y = 60, header = true,
    properties = {
      -- A host's settings, by its name: Remote Sessions' Settings....
      edit = { get = function() return chosen and chosen.host.name or "" end,
               set = function(v) edit_by_name(v) end },
      -- Brought to the front: Remote Sessions' New Session... and "+".
      raise = { get = function() return "" end, set = function() raise(win) end },
    } }

  if not win then
    print("remoteterm: " .. tostring(err))
    return
  end

  -- The other window told, through the worker; `done(ok, why)` after.
  local function tell(prop, value, launch, done)
    win:ask(TELL, { to = "/Running/" .. SESSIONS_NAME, prop = prop, value = value,
                    program = PROGRAM, launch = launch and ("--session " .. value) or nil },
            function(ok, why) if done then done(ok, why) end end, "tell " .. prop)
  end

  ------------------------------------------------------------------------
  -- The header, the side and the pane.
  ------------------------------------------------------------------------

  local more = ui.iconbutton{ icon = "more" }
  local header = ui.header{ x = 0, y = 0, w = W, title = HOSTS_NAME, right = { more },
                            title_bar = true }
  local TOP = L.head

  local side_ground = ui.view{ x = 0, y = TOP, w = SIDE_W, h = H - TOP,
                               follow = { "left", "top", "bottom" } }

  function side_ground:draw(g)
    g:fill(0, 0, self.w, self.h, "panel")
    g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)

    if page == "hosts" then
      g:fill(8, self.h - FOOT_H, self.w - 16, 1, theme.line_soft)
    end
  end

  local address = ui.field{ x = 10, y = TOP + 10, w = SIDE_W - 20 - 80, name = "Address",
                            hint = "user@address" }
  local go = ui.button{ x = SIDE_W - 10 - 74, y = TOP + 10, w = 74, text = "Connect",
                        name = "Connect to Address", go = true }
  local search = ui.field{ x = 10, y = TOP + 50, w = SIDE_W - 20, name = "Search",
                           hint = "Search", icon = "search" }
  local LIST_Y = TOP + 88
  local list = ui.sidebar{ x = 0, y = LIST_Y, w = SIDE_W - 1, h = H - LIST_Y - FOOT_H,
                           name = "Hosts", follow = { "left", "top", "bottom" } }
  local new_host = ui.button{ x = 12, y = H - FOOT_H + 10, text = "New Host\u{2026}",
                              follow = { "left", "bottom" } }

  new_host:fit()

  local keys_row = ui.sidebar{ x = SIDE_W - 110, y = H - FOOT_H + 8, w = 104, h = 36,
                               name = "Keys row", follow = { "left", "bottom" },
                               items = { { id = "keys", icon = "key", name = "Keys" } } }

  -- On the Keys page the side is two rows: Hosts and Keys.
  local nav = ui.sidebar{ x = 0, y = TOP + 10, w = SIDE_W - 1, h = 80, hidden = true,
                          name = "Pages", items = {
                            { id = "hosts", icon = "terminal", name = "Hosts" },
                            { id = "keys", icon = "key", name = "Keys" } } }

  local pane = ui.view{ x = SIDE_W, y = TOP, w = W - SIDE_W, h = H - TOP,
                        follow = { "left", "right", "top", "bottom" } }
  local edit = ui.button{ x = 0, y = 0, text = "Edit\u{2026}" }
  local connect_chosen = ui.button{ x = 0, y = 0, text = "Connect", go = true }
  local copy_key = ui.button{ x = 0, y = 0, text = "Copy Public Key", hidden = true }

  edit:fit()
  connect_chosen:fit()
  copy_key:fit()

  -- A row of the Open sessions card: its Show and Disconnect.
  local open_rows = {}

  local function open_row(i)
    local r = open_rows[i]

    if r then return r end

    r = { show = ui.button{ x = 0, y = 0, text = "Show" },
          stop = ui.button{ x = 0, y = 0, text = "Disconnect", stop = true } }
    r.show:fit()
    r.stop:fit()
    r.show.name = "Show " .. i
    r.stop.name = "Disconnect " .. i
    pane:add(r.show)
    pane:add(r.stop)
    open_rows[i] = r
    return r
  end

  -- The pane's inner column: at most 540 across, in the middle.
  local function inner()
    local w = math.min(540, pane.w - 56)

    return (pane.w - w) // 2, w
  end

  -- The sessions open to the chosen row's host, in the sessions window's order.
  local function sessions_of(h)
    local want = spec_of(h)
    local out = {}

    for _, s in ipairs(live) do
      if s.spec == want then out[#out + 1] = s end
    end

    return out
  end

  local function hero(g, x, y, w, icon, title, sub, sub_face)
    g:fill_round(x, y, 48, 48, ui.tile_colour(), theme.radius.card)
    g:line_icon(x + 9, y + 9, icon, theme.accent, 30)

    local tw = w - 62 - 200
    local th = gfx.height("title") + 2 + gfx.height(sub_face)
    local ty = y + (48 - th) // 2

    g:text(x + 62, ty, ui.fitted(title, tw, "title"), theme.text, nil, "title")
    g:text(x + 62, ty + gfx.height("title") + 2, ui.fitted(sub, tw, sub_face), theme.text_dim,
           nil, sub_face)
  end

  function pane:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)

    local x, w = inner()
    local y = 22

    for _, r in ipairs(open_rows) do r.show.hidden, r.stop.hidden = true, true end

    if page == "keys" then
      edit.hidden, connect_chosen.hidden = true, true
      hero(g, x, y, w, "key", "Keys", "Kept in Passwords", "ui")
      y = y + 48 + 18

      local fp = identity and (identity.fingerprint or "")
                 or identity_said or "Asking the keyring\u{2026}"

      copy_key.hidden = identity == nil
      copy_key.x = x + w - INSET - copy_key.w
      copy_key.y = y + (ROW_H - copy_key.h) // 2
      y = draw_card(g, x, y, w, { { "This computer\u{2019}s key", sub = short_print(fp),
                                    sub_mono = identity ~= nil,
                                    room = copy_key.w + 8 } })
      y = draw_group_label(g, x, y + 18, "Used by")

      local rows = {}

      for _, h in ipairs(saved) do
        if h.sign_in == "key" then rows[#rows + 1] = { h.name } end
      end

      if #rows == 0 then rows[1] = { "No host signs in with it yet", dim = true } end
      draw_card(g, x, y, w, rows)
      return
    end

    copy_key.hidden = true

    if not chosen then
      edit.hidden, connect_chosen.hidden = true, true

      local words = #saved == 0 and #recent == 0
                    and "No hosts yet. Type an address at the top, or add one with New Host\u{2026}"
                    or "Choose a host, or type an address at the top."

      g:text(x, y + 10, ui.fitted(words, w, "ui"), theme.text_dim, nil, "ui")
      if said ~= "" then g:text(x, y + 40, ui.fitted(said, w, "ui"), theme.bad, nil, "ui") end
      return
    end

    hero(g, x, y, w, detail.icon or "terminal", detail.title or "", detail.where or "",
         mono_face())

    connect_chosen.hidden, edit.hidden = false, false
    connect_chosen.x = x + w - connect_chosen.w
    connect_chosen.y = y + (48 - connect_chosen.h) // 2
    edit.x = connect_chosen.x - 8 - edit.w
    edit.y = connect_chosen.y
    y = y + 48 + 18
    y = draw_card(g, x, y, w, detail.rows or {})

    local open = sessions_of(chosen.host)

    if #open > 0 then
      y = draw_group_label(g, x, y + 18, "Open sessions")

      local rows = {}

      for i, s in ipairs(open) do
        local words = s.state == "open" and s.since > 0
                      and ("Connected since " .. clock.time_string(clock.at(s.since)))
                      or s.state == "closed" and "Closed"
                      or "Connecting\u{2026}"
        local r = open_row(i)

        rows[i] = { "Session " .. i, sub = words, dot = s.state == "open" and "live" or "off",
                    room = r.show.w + r.stop.w + 16 }
        r.show.hidden, r.stop.hidden = false, s.state == "closed"
        r.stop.x = x + w - INSET - r.stop.w
        r.show.x = (s.state == "closed" and (x + w - INSET) or r.stop.x - 8) - r.show.w
        r.show.y = y + (i - 1) * ROW_H + (ROW_H - r.show.h) // 2
        r.stop.y = r.show.y
        r.show.on_click = function() tell("show", s.id) end
        r.stop.on_click = function() tell("disconnect", s.id) end
      end

      y = draw_card(g, x, y, w, rows)
    end

    if said ~= "" then g:text(x, y + 14, ui.fitted(said, w, "ui"), theme.bad, nil, "ui") end
  end

  ------------------------------------------------------------------------
  -- The list.
  ------------------------------------------------------------------------

  -- Which line icon a host is drawn with: a globe for an address on the
  -- internet, a computer's screen for a `.local` name, a server otherwise
  -- (`docs/sshclient.md`, *Built to the drawing*: there is no field for it).
  local function icon_of(h)
    local a = tostring(h.address or "")

    if a:match("%.local$") then return "display" end
    if a:match("^%d+%.%d+%.%d+%.%d+$") then
      local x, y = a:match("^(%d+)%.(%d+)")

      x, y = tonumber(x), tonumber(y)
      if x == 10 or x == 127 or (x == 192 and y == 168) or (x == 172 and y >= 16 and y < 32) then
        return "terminal"
      end
      return "globe"
    end
    if a:find("%.") then return "globe" end
    return "server"
  end

  local function is_live(h)
    for _, s in ipairs(sessions_of(h)) do
      if s.state == "open" then return true end
    end

    return false
  end

  local rows_by_id = {}

  refresh_list = function()
    local items = {}
    local shown = remotehosts.search(saved, search.text)
    local now = remotehosts.now()

    rows_by_id = {}

    if #shown > 0 then items[#items + 1] = { heading = true, name = "Hosts" } end

    for _, h in ipairs(shown) do
      local id = "host:" .. h.name

      items[#items + 1] = { id = id, name = h.name, sub = remotehosts.said(h), tile = icon_of(h),
                            dot = is_live(h) and "live" or nil }
      rows_by_id[id] = { kind = "host", host = h }
    end

    if search.text:match("^%s*$") and #recent > 0 then
      items[#items + 1] = { heading = true, name = "Recent" }

      for i, e in ipairs(recent) do
        local id = "recent:" .. i
        local when = (e.at and now) and clock.day_word(e.at, now) or ""

        items[#items + 1] = { id = id, name = remotehosts.said(e), sub = when, tile = "recent",
                              dot = is_live(e) and "live" or nil }
        rows_by_id[id] = { kind = "recent", host = e }
      end
    end

    list.items = items

    -- The chosen row stays chosen, found again by what it is.
    local at = nil

    for id, row in pairs(rows_by_id) do
      if chosen and row.kind == chosen.kind
         and remotehosts.said(row.host) == remotehosts.said(chosen.host)
         and row.host.name == chosen.host.name then
        at = id
      end
    end

    if not at then
      chosen = nil
      for _, it in ipairs(items) do
        if it.id then at = it.id break end
      end
    end

    list.selected = at
    if at then select_row(rows_by_id[at]) end
    win.dirty = true
  end

  --
  -- **What the right side says**, worked out when a row is chosen and never
  -- in a paint: the server's key read from the file, its fingerprint
  -- hashed, the date turned into words.
  --
  select_row = function(row)
    if not row then return end

    chosen = row

    local h = row.host
    local here = knownhosts.name(h.address, h.port)
    local kept = knownhosts.key(here)
    local now = remotehosts.now()
    local last = h.last or h.at

    detail = {
      title = row.kind == "host" and h.name or remotehosts.said(h),
      where = row.kind == "host" and remotehosts.said(h) or "Recent connection",
      icon = row.kind == "host" and icon_of(h) or "recent",
      rows = {
        { "Address", h.address, mono = true },
        { "Port", tostring(h.port or 22), mono = true },
        { "User", (h.user and h.user ~= "") and h.user or "Asked when connecting",
          mono = (h.user or "") ~= "" },
        { "Sign in with", h.sign_in == "key" and "This computer\u{2019}s key" or "Password" },
        { "Server key", kept and short_print(knownhosts.fingerprint(kept) or "?") or "Not seen yet",
          mono = kept ~= nil },
        { "Last connected", (last and now) and clock.relative(last, now) or "Never" },
      },
    }

    edit.text = row.kind == "recent" and "Save\u{2026}" or "Edit\u{2026}"
    edit:fit()
    win.dirty = true
  end

  list.on_select = function(_, id) select_row(rows_by_id[id]) end
  search.on_change = function() refresh_list() end

  ------------------------------------------------------------------------
  -- Connecting: the sessions window told, or started with the host.
  ------------------------------------------------------------------------

  local function connect(h)
    local spec = spec_of(h)

    said = ""
    say("connect %s", spec)
    tell("open", spec, true, function(ok, why)
      if not ok then
        said = "Remote Sessions did not open: " .. tostring(why)
        win.dirty = true
      end
    end)
  end

  -- A row's host as it is kept now: a recent connection to a saved host is
  -- that host, with its settings.
  local function kept_as(h)
    return (h.name and remotehosts.get(h.name)) or h
  end

  go.on_click = function()
    local where, why = remotehosts.parse(address.text)

    if not where then
      said = why
      win.dirty = true
      return
    end

    -- A saved host typed by its address is that host, with its settings.
    for _, h in ipairs(saved) do
      if h.address == where.address and h.port == where.port
         and (not where.user or h.user == where.user) then
        connect(h)
        return
      end
    end

    connect({ address = where.address, port = where.port, user = where.user or "" })
  end

  address.on_enter = function() go.on_click() end

  connect_chosen.on_click = function()
    if chosen then connect(kept_as(chosen.host)) end
  end

  list.on_open = function(_, id)
    local row = rows_by_id[id]

    if row then connect(kept_as(row.host)) end
  end

  ------------------------------------------------------------------------
  -- Sheets.
  ------------------------------------------------------------------------

  local function close_sheet()
    local s = sheet

    sheet = nil
    if s then s:close() end
  end

  local function ask_delete(h)
    close_sheet()

    sheet = ui.sheet{ title = "Delete " .. h.name .. "?", w = 440 }
    sheet:top(52)
    sheet:text("Its settings are taken away. The server's key stays known to this machine.")
    sheet:foot{
      { "Delete", function()
          close_sheet()

          local ok, why = remotehosts.remove(h.name)

          -- Its password goes with it, if one was kept.
          if ok and DOOR and (h.user or "") ~= "" then
            local forgot = pcall(ssh.forget_password, DOOR, service_of(h), h.user)

            say("the password for %s %s", h.name, forgot and "is not kept" or "was not forgotten")
          end

          said = ok and "" or ("Not deleted: " .. tostring(why))
          say("host %s %s", h.name, ok and "deleted" or ("not deleted: " .. tostring(why)))
          saved = remotehosts.list()
          chosen = nil
          refresh_list()
        end, true, stop = true },
      { "Cancel", function() close_sheet() show_host_sheet(h, h.name) end },
    }
    win:add(sheet)
  end

  --
  -- **A host's settings, as the drawing has them**: a Connection tab -
  -- name, address, port and user in a card, then Sign in: with a password
  -- or this computer's key, the key, the keepalive and a command to run -
  -- and a Terminal tab - its colours, text size, lines kept and what
  -- Backspace sends. `was` is the name of the host being changed; nil for a
  -- new one.
  --
  show_host_sheet = function(h, was)
    close_sheet()

    local editing = was and remotehosts.get(was) and h or nil
    local SW = 560
    local FIELD = 220

    h = h or {}
    sheet = ui.sheet{ title = editing and h.name or "New Host", w = SW }
    sheet:top(50)
    sheet:tabs({ "Connection", "Terminal" }, "Settings")

    local fields = {}

    sheet:group()
    fields.name = sheet:row("Name", ui.field{ w = FIELD, name = "Name", hint = "M700",
                                               text = h.name or "" })
    fields.address = sheet:row("Address", ui.field{ w = FIELD, name = "Host address",
                                                     hint = "192.168.1.40",
                                                     text = h.address or "" })
    fields.port = sheet:row("Port", ui.field{ w = 80, name = "Port",
                                               text = tostring(h.port or 22) })
    fields.user = sheet:row("User", ui.field{ w = FIELD, name = "User", hint = "diego",
                                               text = h.user or "" })

    sheet:group("Sign in")
    fields.sign_in = sheet:row("Sign in with", ui.segments{ w = 150, name = "Sign in with",
                                                            items = { "Password", "Key" },
                                                            on = h.sign_in == "key" and 2 or 1 })
    sheet:row("Key", ui.label{ text = "This computer\u{2019}s key", role = "ui",
                               color = "text_dim" })
    fields.keepalive = sheet:row("Keep the connection alive",
                                 ui.switch{ name = "Keep the connection alive",
                                            on = (h.keepalive or 30) > 0 },
                                 ("A message every %d seconds"):format(
                                   (h.keepalive or 0) > 0 and h.keepalive or 30))
    fields.command = sheet:row("Run on connecting", ui.field{ w = FIELD, name = "Run on connecting",
                                                               hint = "a shell",
                                                               text = h.command or "" })

    sheet:page(2)
    sheet:group()

    local schemes = {}

    for _, s in ipairs(termschemes.list) do schemes[#schemes + 1] = s.name end

    local swatch = ui.view{ w = 6 * 14, h = 18 }

    fields.colours = ui.dropdown{ w = 130, name = "Colours", choices = schemes,
                                  value = termschemes.find(h.colours or "")
                                          and h.colours or schemes[1] }

    -- Six of the scheme's colours, as the drawing shows beside its name.
    function swatch:draw(g)
      local s = termschemes.find(fields.colours.value or "")

      for i = 1, 6 do
        local c = (s and not s.system) and (i == 1 and s.background or s.ansi[i])
                  or termschemes.paint(nil, nil) or theme.track

        g:fill_round((i - 1) * 14, 1, 12, 16, c or theme.track, 2)
      end
    end

    sheet:row("Colours", { swatch, fields.colours })

    local sizes, default_px = { "Window\u{2019}s own" }, textsize.STEPS

    for _, px in ipairs(default_px) do sizes[#sizes + 1] = tostring(px) end

    fields.text = sheet:row("Text size", ui.dropdown{ w = 150, name = "Text size", choices = sizes,
                                                       value = (h.text_px or 0) > 0
                                                               and tostring(h.text_px) or sizes[1] })
    fields.lines = sheet:row("Lines kept", ui.field{ w = 80, name = "Lines kept",
                                                      text = tostring(h.lines or 2000) })
    fields.backspace = sheet:row("Backspace sends", ui.segments{ w = 190, name = "Backspace sends",
                                                                 items = { "Delete", "Control-H" },
                                                                 on = h.backspace == "control-h"
                                                                      and 2 or 1 })
    sheet:page(1)

    local why = ui.label{ x = 18, y = 0, w = SW - 36, text = "", color = "bad", role = "ui" }

    local function save()
      local colours = fields.colours.value

      if colours == schemes[1] then colours = "" end

      -- The protocol is not this sheet's to change: a host Transfer reaches
      -- by FTP stays one (`remotehosts.lua`), and a new one is SFTP's.
      local new = {
        name = fields.name.text, protocol = h.protocol,
        address = fields.address.text, port = fields.port.text,
        user = fields.user.text, command = fields.command.text, colours = colours,
        backspace = fields.backspace.on == 2 and "control-h" or "delete",
        sign_in = fields.sign_in.on == 2 and "key" or "password",
        keepalive = fields.keepalive.on and (((h.keepalive or 0) > 0) and h.keepalive or 30) or 0,
        text_px = tonumber(fields.text.value) or 0,
        lines = tonumber(fields.lines.text) or h.lines,
        last = h.last,
      }
      local ok, kept = remotehosts.save(new, editing and editing.name or nil)

      if not ok then
        why.text = tostring(kept)
        sheet:show_page(1)
        win.dirty = true
        return
      end

      close_sheet()
      say("host %s saved, %s", kept.name, remotehosts.said(kept))
      saved = remotehosts.list()
      chosen = { kind = "host", host = kept }
      refresh_list()
    end

    local buttons = { { "Save", save, true }, { "Cancel", function() close_sheet() end } }

    if editing then
      buttons[#buttons + 1] = { "Delete Host\u{2026}", function() ask_delete(editing) end,
                                left = true, stop = true }
    end

    sheet:foot(buttons)

    -- Why it was not saved, just above the foot, in the gap the cards leave.
    why.y = sheet.panel.h - 56 - gfx.height("ui") - 2
    sheet:put(why)
    win:add(sheet)
    win:focus_on(fields.name)
  end

  new_host.on_click = function() show_host_sheet(nil) end

  edit.on_click = function()
    if not chosen then return end

    if chosen.kind == "host" then
      show_host_sheet(chosen.host, chosen.host.name)
    else
      -- A recent connection saved: its address, port and user filled in.
      local h = chosen.host

      show_host_sheet({ name = h.address, address = h.address, port = h.port, user = h.user })
    end
  end

  edit_by_name = function(name)
    local h = remotehosts.get(tostring(name or ""))

    raise(win)
    if not h then return end

    if page ~= "hosts" then show_page("hosts") end
    saved = remotehosts.list()
    chosen = { kind = "host", host = h }
    refresh_list()
    show_host_sheet(h, h.name)
  end

  ------------------------------------------------------------------------
  -- Keys: this computer's key, made by the keyring the first time it is
  -- asked for and never seen here but for its public half.
  ------------------------------------------------------------------------

  local function ask_identity()
    if not DOOR then
      identity_said = "The keyring was not handed to this window."
      return
    end

    -- The keyring may make the key now: on the worker's turn, not in the click.
    win:soon(function()
      win:soon(function()
        local ok, got, why = pcall(ssh.identity, DOOR)

        if ok and got then
          identity = got
          say("this computer's key: %s%s", got.fingerprint, got.made and ", made" or "")
        else
          identity_said = "The keyring did not answer: " .. tostring(ok and why or got)
        end
        win.dirty = true
      end)
    end)
  end

  copy_key.on_click = function()
    if identity and wmproto.copy(identity.line) then
      identity_said = nil
      say("this computer's public key copied")
      win.dirty = true
    end
  end

  show_page = function(which)
    page = which

    local hosts = which == "hosts"

    address.hidden, go.hidden, search.hidden, list.hidden = not hosts, not hosts, not hosts,
                                                            not hosts
    new_host.hidden, keys_row.hidden = not hosts, not hosts
    nav.hidden = hosts
    nav.selected = which
    keys_row.selected = nil

    if hosts then
      saved, recent = remotehosts.list(), remotehosts.recent()
      refresh_list()
    elseif not identity then
      ask_identity()
    end

    win.dirty = true
  end

  keys_row.on_select = function() show_page("keys") end
  nav.on_select = function(_, id) show_page(id) end

  ------------------------------------------------------------------------
  -- The sessions, read every two seconds from Remote Sessions.
  ------------------------------------------------------------------------

  local READ = [[
local ok, v = pcall(fs.read, "/Running/Remote Sessions/sessions")

return ok and type(v) == "string" and v or ""
]]
  local reading, next_read = false, 0

  local function parse(text)
    local out = {}

    for line in tostring(text or ""):gmatch("[^\n]+") do
      local id, spec, label, state, since = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(%d*)")

      if id then
        out[#out + 1] = { id = id, spec = spec, label = label, state = state,
                          since = tonumber(since) or 0 }
      end
    end

    return out
  end

  function win:on_frame()
    local now = sys.ticks()

    if not reading and now >= next_read then
      reading = true
      next_read = now + LISTEN_S * HZ

      win:ask(READ, nil, function(text)
        reading = false

        local got = parse(text)
        local before = {}

        for _, s in ipairs(live) do before[#before + 1] = s.id .. s.state .. s.since end
        for i, s in ipairs(got) do
          if before[i] ~= s.id .. s.state .. s.since then before.changed = true end
        end

        if #got ~= #live then before.changed = true end
        live = got

        -- A session that signs in writes its host's "last" and the recent
        -- list (remotehosts.touch, in Remote Sessions) and then its "since",
        -- so a change of "since" is a change too, and both are read again.
        if before.changed then
          saved, recent = remotehosts.list(), remotehosts.recent()
          refresh_list()
          win.dirty = true
        end
      end, "sessions")
    end

    win.poll_wait_ticks = 25
    return false
  end

  ------------------------------------------------------------------------
  -- The menu behind the dots.
  ------------------------------------------------------------------------

  local function more_items()
    return {
      { text = "New Host\u{2026}", on_choose = function() show_host_sheet(nil) end },
      { text = "Keys", on_choose = function() show_page("keys") end },
    }
  end

  more.menu = more_items
  more.on_click = function()
    win:open_menu(win.origin_x + more.x, win.origin_y + L.head, more_items())
  end

  ------------------------------------------------------------------------
  -- Put together.
  ------------------------------------------------------------------------

  for _, v in ipairs({ header, side_ground, address, go, search, list, new_host, keys_row, nav,
                       pane }) do
    win:add(v)
  end

  pane:add(edit)
  pane:add(connect_chosen)
  pane:add(copy_key)

  refresh_list()

  -- An address handed in - `wm remoteterm diego@m700` - connects at once.
  if handed ~= "" then
    address.text = handed
    go.on_click()
  end

  win:run()
end

--------------------------------------------------------------------------
-- The sessions window.
--------------------------------------------------------------------------

local function sessions_main()
  -- One sessions window is enough: if one is open, it is handed the host.
  if handed ~= "" and fs.getattr("/Running/" .. SESSIONS_NAME) then
    local ok, told = pcall(fs.write, "/Running/" .. SESSIONS_NAME .. "/open", handed)

    if ok and told then
      say("the open Remote Sessions connects to %s", handed)
      return
    end
  end

  local W, H = 900, L.head + 560
  local size = textsize.new(ui, "remoteterm")
  local sessions = {}                   -- a session a tab, in the tabs' order
  local sheet = nil                     -- the sheet up, if any
  local next_id = 1

  local connect, end_session, show_tab, disconnect   -- below

  local function by_id(id)
    for i, s in ipairs(sessions) do
      if tostring(s.id) == tostring(id) then return s, i end
    end

    return nil
  end

  local win, err

  win, err = ui.window{ title = SESSIONS_NAME, w = W, h = H, x = 160, y = 90, header = true,
    properties = {
      -- A host to connect to, as the hosts window hands it.
      open = { get = function() return "" end,
               set = function(v)
                 local h = host_of(v)

                 if not h then error("no such host: " .. tostring(v)) end
                 connect(h)
               end },
      -- Every session, a line each: id, host, name, state, since.
      sessions = { get = function()
                     local out = {}

                     for _, s in ipairs(sessions) do
                       out[#out + 1] = table.concat({ s.id, s.spec, s.label, s.state,
                                                      tostring(s.since or 0) }, "\t")
                     end

                     return table.concat(out, "\n")
                   end,
                   set = function() error("sessions is read only") end },
      -- A session's tab shown, and the window in front.
      show = { get = function() return "" end,
               set = function(id)
                 local _, i = by_id(id)

                 if i then show_tab(i) end
                 raise(win)
               end },
      disconnect = { get = function() return "" end,
                     set = function(id)
                       local s = by_id(id)

                       if s then disconnect(s) end
                     end },
    } }

  if not win then
    print("remoteterm: " .. tostring(err))
    return
  end

  -- The hosts window told, through the worker, started when it is not open.
  local function tell_hosts(prop, value)
    win:ask(TELL, { to = "/Running/" .. HOSTS_NAME, prop = prop, value = value,
                    program = PROGRAM, launch = (prop == "raise") and "" or nil },
            function() end, "tell " .. prop)
  end

  --
  -- **Every wait, through one door.** `work` runs on the window's pass
  -- after next, so the pass in between has drawn what the click changed -
  -- "Connecting..." - and `done` is handed what `work` returned, or nil and
  -- why when it raised. The window does not draw while `work` runs; **this
  -- becomes `window:ask` when `docs/nowait.md` N3 lands**, which runs `work`
  -- on the window's worker - the SSH Kit's connection cannot cross to it
  -- yet - and every wait here is already the shape that needs.
  --
  local function ask(work, done)
    win:soon(function()
      win:soon(function()
        local got = table.pack(pcall(work))

        if got[1] then
          done(table.unpack(got, 2, got.n))
        else
          done(nil, tostring(got[2]))
        end
      end)
    end)
  end

  -- The look a session draws in: the host's scheme, or the look's own.
  local function scheme_of(sess)
    return termschemes.find(sess and sess.host.colours or "") or termschemes.list[1]
  end

  -- A session's text size: its host's, or the window's own.
  local function size_of(h)
    if (h.text_px or 0) <= 0 then return size end

    local px = h.text_px

    return { face = function() return ui.sized("mono", px) end, size = function() return px end }
  end

  ------------------------------------------------------------------------
  -- The header and the tabs, dark: the terminal's ground.
  ------------------------------------------------------------------------

  --
  -- **The tabs are in the header row**, in place of its subject, as
  -- Chrome has them (`hig.md` 3.6, decision 3; `docs/sshclient.html`,
  -- redrawn 4 December 2026). They had a row of their own under it.
  --
  local more = ui.iconbutton{ icon = "more" }
  local tabs = ui.tabs{ items = {}, on = 1, plus = true, in_header = true }
  local header = ui.header{ x = 0, y = 0, w = W, title = "", after = { tabs },
                            right = { more }, title_bar = true }
  local TOP = L.head

  local function current()
    return sessions[tabs.on]
  end

  -- The chrome's colours from the terminal's: the tab strip a little
  -- lighter than the ground, the title bar lighter again, the rules darker.
  local function chrome(sess)
    local s = scheme_of(sess)
    local bg = termschemes.paint(s, "console") or 0xff16181d
    local fg = termschemes.paint(s, nil) or 0xffd7dae0

    if type(bg) ~= "number" or s.system then bg, fg = 0xff16181d, 0xffd7dae0 end

    header.ground, header.ink, header.rule = theme.lift(bg, 12), fg, theme.lift(bg, -10)
    tabs.ground, tabs.on_ground = theme.lift(bg, 6), bg
    tabs.ink, tabs.ink_on, tabs.rule = theme.mix(fg, bg, 400), fg, theme.lift(bg, -10)
    more.ink = theme.mix(fg, bg, 300)
  end

  ------------------------------------------------------------------------
  -- A session: its terminal, drawn, and the keys it is sent.
  ------------------------------------------------------------------------

  local term = ui.view{ x = 0, y = TOP, w = W, h = H - TOP,
                        follow = { "left", "right", "top", "bottom" } }

  term.focusable = true
  term.takes_tab = true            -- Tab is the far shell's, for completion

  -- The floating line of a closed session: its dot, its words, Reconnect.
  local pill = ui.view{ x = 0, y = 0, w = 320, h = 44, hidden = true }
  local reconnect = ui.button{ x = 0, y = 0, text = "Reconnect", go = true }

  reconnect:fit()

  -- The grid's measure, for a session not yet made.
  local function grid_size(sess)
    local tv = (sess and sess.tv) or termview.new{ size = size_of(sess and sess.host or {}) }

    return tv:grid_size(term.w, term.h)
  end

  --
  -- The grid, drawn by the session's `termview`; a session not yet signed
  -- in says how far it has got in the dim colour at the top, as the
  -- drawing's "Connecting to nas.local..."; one that ended is dimmed under
  -- its pill.
  --
  function term:draw(g)
    local sess = current()
    local s = scheme_of(sess)
    local ground = termschemes.paint(s, "console")

    if not (sess and sess.tv) then
      g:fill(0, 0, self.w, self.h, ground)
      return
    end

    sess.tv:draw(g, self.w, self.h, self.focused, sess.state == "closed")

    if sess.state ~= "open" and sess.state ~= "closed" and not sess.drew then
      local mono = sess.tv.size:face()
      local fg = termschemes.paint(s, nil) or theme.text

      g:fill(0, 0, self.w, self.h, ground)
      g:text(sess.tv.pad_x or 14, sess.tv.pad_y or 10, sess.line or "",
             theme.mix(type(fg) == "number" and fg or 0xffd7dae0,
                       type(ground) == "number" and ground or 0xff16181d, 450), nil, mono)
    end
  end

  function pill:draw(g)
    local sess = current()
    local words = sess and sess.line or ""

    g:fill_round(0, 0, self.w, self.h, 0xff3a3f49, theme.radius.window)
    g:fill_round(1, 1, self.w - 2, self.h - 2, 0xff2a2e36, theme.radius.window - 1)
    g:fill_round(16, (self.h - 8) // 2, 8, 8, 0xff8a8f99, 4)
    g:text(32, (self.h - gfx.height("ui")) // 2,
           ui.fitted(words, self.w - 32 - 16 - reconnect.w - 6, "ui"), 0xffe7e9ed, nil, "ui")
  end

  -- The pill laid out for the words it says, at the foot of the terminal.
  local function place_pill()
    local sess = current()

    pill.hidden = not (sess and sess.state == "closed" and not sess.asking)
    reconnect.hidden = pill.hidden
    if pill.hidden then return end

    local words = sess.line or ""

    pill.w = math.min(term.w - 40, 32 + gfx.measure(words, "ui") + 16 + reconnect.w + 6)
    pill.x = term.x + (term.w - pill.w) // 2
    pill.y = term.y + term.h - pill.h - 18
    reconnect.x = pill.w - 6 - reconnect.w
    reconnect.y = (pill.h - reconnect.h) // 2
  end

  -- What a script reads of the session (`window:controls`): the rows of
  -- its grid that are not blank. What it writes goes to the far side as
  -- typed, a "\r" for Return.
  term.control = "terminal"
  term.name = "Session"

  function term:read()
    local sess = current()

    if not (sess and sess.t) then return "" end

    local out = {}
    local rows = sess.t:size()

    for r = 0, rows - 1 do
      local text = sess.t:text(r)

      if text ~= "" then out[#out + 1] = text end
    end

    -- A reply is a message of 2048 bytes: the last rows, if they do not fit.
    local text = table.concat(out, "\n")

    return #text > 1500 and text:sub(-1500) or text
  end

  function term:write(value)
    local sess = current()

    if not (sess and sess.state == "open") then error("the session is not open") end

    sess.pending = sess.pending .. tostring(value)
  end

  -- The session's status, for a script: a view of its own that is never
  -- hidden, since a hidden view is not among the window's controls.
  local status = ui.view{ x = 0, y = 0, w = 1, h = 1 }

  status.control = "status"
  status.name = "Session status"

  function status:read()
    local sess = current()

    if not sess then return "no session" end

    -- And how much the terminal keeps, and whether it is being logged: what
    -- a script can check of the scrollback and the log without a picture.
    local kept = sess.t and sess.t:scrollback() or 0

    return ("%s: %s; scrollback %d%s"):format(sess.state, sess.line, kept,
                                              sess.log and ("; logging to " .. sess.log.path) or "")
  end

  -- A key: the scrollback's when it scrolls, the far side's as a terminal
  -- sends it otherwise (`termview:key`).
  function term:key(c)
    local sess = current()

    if not (sess and sess.tv and sess.t) then return false end

    local b = sess.tv:key(c)

    if b == nil then return false end
    if b == "" then
      win.dirty = true
      return true
    end
    if sess.state ~= "open" then return false end

    sess.pending = sess.pending .. b
    win.dirty = true
    return true
  end

  -- The wheel reads the scrollback; the pointer selects.
  function term:wheel(n)
    local sess = current()

    if not (sess and sess.tv and sess.tv:wheel(n)) then return false end

    win.dirty = true
    return true
  end

  function term:mouse(action, x, y)
    local sess = current()

    if not (sess and sess.tv and sess.tv:mouse(action, x, y)) then return false end

    win.dirty = true
    return true
  end

  -- Copy: the selection to the clipboard.
  local function copy()
    local sess = current()

    return sess and sess.tv and sess.tv:copy() or false
  end

  -- Paste: what the clipboard holds, sent as if typed.
  local function paste()
    local sess = current()

    if not (sess and sess.state == "open") then return false end

    local text = wmproto.paste()

    if not text or text == "" then return false end

    sess.pending = sess.pending .. text
    return true
  end

  -- Select all: the scrollback and the screen, ready to copy.
  local function select_all()
    local sess = current()

    if sess and sess.tv and sess.tv:select_all() then
      win.dirty = true
      return true
    end

    return false
  end

  -- A script's press on the session selects everything it keeps, as
  -- Select All does from the keyboard: what a Copy after it takes.
  function term:press() select_all() end

  function term:edit(kind)
    if kind == "paste" then return paste() end
    if kind == "copy" then return copy() end
    if kind == "selectall" then return select_all() end
    return false
  end

  ------------------------------------------------------------------------
  -- Sessions.
  ------------------------------------------------------------------------

  local function tab_items()
    local items = {}

    for _, s in ipairs(sessions) do
      local title = s.title ~= "" and (s.label .. " \u{2014} " .. s.title) or s.label

      items[#items + 1] = { text = title, close = true, light = s.state == "open" and "live" or "off" }
    end

    return items
  end

  -- The page a tab shows, and the keyboard on it.
  show_tab = function(i)
    tabs.items = tab_items()
    tabs.on = math.max(1, math.min(i, #tabs.items))

    local sess = current()

    chrome(sess)
    place_pill()
    if sess then win:focus_on(term) end
    win.dirty = true
  end

  tabs.on_choose = function(_, i) show_tab(i) end
  tabs.on_change = function(_, i) show_tab(i) end
  tabs.on_close = function(_, i) end_session(sessions[i]) end
  tabs.on_plus = function() tell_hosts("raise", "") end

  -- A session's state and the line it says.
  local function set_state(sess, state, line)
    sess.state, sess.line = state, line or sess.line
    tabs.items = tab_items()
    if sess == current() then place_pill() end
    win.dirty = true
  end

  -- What the grid last showed, in the log, for whoever reads it after: a
  -- suite, or a person wondering what the far side drew.
  local function log_grid(sess)
    if not sess.t then return end

    local rows = sess.t:size()

    for r = 0, rows - 1 do
      local text = sess.t:text(r)

      if text ~= "" then print(("remoteterm grid %d: %s"):format(r, text)) end
    end
  end

  --
  -- **Log to File**: the channel's output laid by the SSH Kit in a region
  -- as it feeds the terminal, and each pump's worth written on at the
  -- file's end (`output` below) - the bytes the far side sent, escapes and
  -- all, as `script` keeps them. One file a start, named by the session and
  -- the moment, in `/Home/Logs`.
  --
  local function stop_log(sess, why)
    local log = sess.log

    if not log then return end

    sess.log = nil
    if sess.s and sess.chan then pcall(sess.s.log, sess.s, sess.chan) end
    regions.free(log.region)
    say("log %s stopped, %d bytes%s: %s", log.path, log.at,
        log.lost > 0 and (", %d lost"):format(log.lost) or "", why or "asked")
    win.dirty = true
  end

  local function start_log(sess)
    if sess.log or not (sess.s and sess.chan and sess.state == "open") then return end

    local region, why = regions.make(LOG_BYTES)

    if not region then
      say("no log: %s", tostring(why))
      return
    end

    if not fs.getattr(LOG_DIR) then fs.send(LOG_DIR, { type = "mkdir" }) end

    local now = clock.now()
    local name = sess.label:gsub("[^%w%.%-]", "-")
    local path = ("%s/%s-%s.log"):format(LOG_DIR, name, now and clock.stamp(now) or "now")
    local ok, bad = pcall(sess.s.log, sess.s, sess.chan, region.at, region.size)

    if not ok then
      regions.free(region)
      say("no log: %s", tostring(bad))
      return
    end

    sess.log = { region = region, path = path, at = 0, lost = 0 }
    say("logging to %s", path)
    win.dirty = true
  end

  -- A pump's output in the log region, written on at the file's end.
  local function write_log(sess, ev)
    local log = sess.log

    if not log then return end

    log.lost = log.lost + (ev.lost or 0)
    if (ev.log or 0) == 0 then return end

    local wrote, why = fs.write_from_at(log.path, log.region.cap, log.at, ev.log, true)

    if not wrote then
      stop_log(sess, "not written: " .. tostring(why))
      return
    end

    log.at = log.at + ev.log
  end

  -- The session over, its tab kept with what it showed.
  local function closed(sess, why)
    if sess.state == "closed" then return end

    stop_log(sess, "the session ended")

    local where = knownhosts.name(sess.host.address, sess.host.port)

    say("closed %s: %s", where, tostring(why))
    log_grid(sess)
    sess.s = nil
    sess.chan = nil
    sess.since = 0
    set_state(sess, "closed", why)
  end

  local show_asking            -- the sheet a session is waiting on: below
  local try_without_asking     -- a key or a kept password first: below

  --
  -- **A connection, made without waiting in the click**: the name looked
  -- up, the TCP connection made and the SSH Kit started, through `ask`;
  -- the key exchange then goes on in `on_frame`. The server's key kept for
  -- this host is handed to the kit, which compares it.
  --
  local function start(sess)
    local h = sess.host
    local here = knownhosts.name(h.address, h.port)
    local port = (h.port or 22) ~= 22 and (" on port " .. h.port) or ""

    sess.state = "starting"       -- so a failure below is said, after a Reconnect too

    sess.tv = sess.tv or termview.new{ size = size_of(h), scheme = function() return scheme_of(sess) end }
    sess.tv.backspace = h.backspace == "control-h" and "control-h" or "delete"

    local t, bad = sess.tv:make(term.w, term.h, h.lines)

    sess.s, sess.chan, sess.title, sess.pending = nil, nil, "", ""
    sess.tries, sess.code, sess.asking, sess.event = 0, nil, nil, nil
    sess.signed, sess.drew, sess.since = false, false, 0
    sess.key_tried, sess.kept_tried, sess.trying, sess.keep = false, false, nil, nil
    sess.alive_at, sess.unanswered = nil, 0
    if not t then
      closed(sess, "No terminal: " .. tostring(bad))
      return
    end

    sess.t = t
    sess.tv.t = t
    set_state(sess, "connecting", ("Connecting to %s%s\u{2026}"):format(h.address, port))
    say("connecting to %s as %s", here, tostring(h.user))

    ask(function()
      local where, why = netstream.address(h.address)

      if not where then return nil, ("Cannot find %s: %s"):format(h.address, tostring(why)) end

      local conn, refused, words = fs.connect("/Network", where, h.port or 22)

      if not conn then return nil, ("%s: %s"):format(here, tostring(words or refused)) end

      return ssh.client(conn, knownhosts.key(here))
    end, function(s, why)
      -- Closed meanwhile, or its tab: the connection let go.
      if sess.state ~= "connecting" or sess.gone then
        if s then pcall(s.disconnect, s, "closed") end
        return
      end

      if not s then
        closed(sess, why or "the connection was not made")
        return
      end

      sess.s = s
      set_state(sess, "connecting", ("Connected to %s. Checking its key\u{2026}"):format(h.address))
    end)
  end

  -- A tab for `h`, shown, and connecting.
  connect = function(h)
    local sess = { id = next_id, host = h, spec = spec_of(h), label = label_of(h), title = "",
                   line = "", pending = "", since = 0, state = "starting" }

    next_id = next_id + 1
    sessions[#sessions + 1] = sess
    show_tab(#sessions)
    raise(win)
    start(sess)
    return sess
  end

  disconnect = function(sess)
    if sess.s then sess.s:disconnect("goodbye") end
    closed(sess, "Disconnected.")
  end

  local function close_sheet()
    local s = sheet

    sheet = nil
    if s then s:close() end
  end

  -- A tab closed: the session ended, and the tab before it shown when it
  -- was the one shown. The last tab closed closes the window.
  end_session = function(sess)
    if not sess then return end
    if sess.s then pcall(sess.s.disconnect, sess.s, "closed") end

    for i, s in ipairs(sessions) do
      if s == sess then
        local on = tabs.on

        sess.gone = true
        stop_log(sess, "the tab closed")
        table.remove(sessions, i)
        if sheet and sheet.session == sess then close_sheet() end
        say("tab %s closed", sess.label)

        if #sessions == 0 then
          win:close()
          return
        end

        show_tab(on >= i + 1 and on - 1 or on)
        break
      end
    end
  end

  reconnect.on_click = function()
    local sess = current()

    if sess and sess.state == "closed" then start(sess) end
  end

  ------------------------------------------------------------------------
  -- What a session waits on a person for: a sheet over the window.
  ------------------------------------------------------------------------

  local function new_key_sheet(sess)
    local h, ev = sess.host, sess.event

    sheet = ui.sheet{ title = "First connection to " .. label_of(h), icon = "key", w = 460 }
    sheet:top(48)
    sheet:text(("This machine has not seen %s\u{2019}s key before. If you can, check that it "
                .. "matches the one the server shows."):format(h.address))
    sheet:box("Server key", ev.fingerprint)
    sheet:foot{
      { "Connect and Remember", function()
          local here = knownhosts.name(h.address, h.port)
          local ok, why = knownhosts.remember(here, ev.key)

          say("the key of %s %s", here, ok and "kept" or ("not kept: " .. tostring(why)))
          sess.asking = "password"
          close_sheet()
          show_asking()
        end, true },
      { "Cancel", function()
          sess.asking = nil
          close_sheet()
          if sess.s then sess.s:disconnect("the key was not accepted") end
          closed(sess, "The server\u{2019}s key was not accepted.")
          show_asking()
        end },
    }
  end

  local function password_sheet(sess)
    local h = sess.host
    local need_user = (h.user or "") == ""
    local who = need_user and h.address or (h.user .. "@" .. h.address)

    sheet = ui.sheet{ title = "Password for " .. who, w = 440 }
    sheet:top(52)

    -- Only when there is something to say: the screen behind says how far
    -- the connection got, as the drawing has it.
    local first = sess.tries == 0 and not sess.said

    if not first then
      sheet:text(sess.said or "That password was not accepted. Try again.", "bad")
    end

    sess.said = nil

    local user = need_user and sheet:line(ui.field{ w = 1, name = "User", hint = "User" }) or nil
    local password = sheet:line(ui.field{ w = 1, name = "Password", hint = "Password",
                                          secret = true })

    -- Kept in the keyring once the server lets it in, never in the host's file.
    local remember = nil

    if DOOR then
      remember = sheet:line(ui.checkbox{ text = "Remember in Passwords",
                                         name = "Remember in Passwords" })
    end

    local function sign_in()
      local name = need_user and user.text:match("^%s*(.-)%s*$") or h.user

      if name == "" then return end
      if need_user then h.user = name end

      -- Handed to the kit, which keeps it only until it is sent; the field
      -- emptied, so the sheet holds nothing once it is gone.
      local text = password.text

      password.text = ""
      sess.asking = nil
      close_sheet()
      set_state(sess, "signing", ("Signing in to %s as %s\u{2026}"):format(h.address, name))
      sess.s:password(name, text)
      sess.trying = "password"

      -- Held for the keyring until the server answers, then let go.
      if remember and remember.checked and text ~= "" then
        sess.keep = { user = name, password = text }
      end
      text = nil
      win:focus_on(term)
      show_asking()
    end

    password.on_enter = sign_in

    sheet:foot{
      { "Sign In", sign_in, true },
      { "Cancel", function()
          sess.asking = nil
          close_sheet()
          if sess.s then sess.s:disconnect("cancelled") end
          closed(sess, "Signing in was cancelled.")
          show_asking()
        end },
    }

    win:add(sheet)
    win:focus_on(need_user and user or password)
    return true
  end

  local changed_key_sheet

  local function forget_sheet(sess)
    local h = sess.host
    local here = knownhosts.name(h.address, h.port)

    close_sheet()
    sheet = ui.sheet{ title = "Forget the old key?", w = 440 }
    sheet:top(52)
    sheet:text(("Only if you know %s was set up again. The next connection shows its new key "
                .. "to check."):format(h.address))
    sheet:foot{
      { "Forget", function()
          local ok, why = knownhosts.forget(here)

          say("the key of %s %s", here, ok and "forgotten" or ("not forgotten: " .. tostring(why)))
          sess.asking = nil
          close_sheet()
          start(sess)
          show_asking()
        end, true, stop = true },
      { "Cancel", function()
          close_sheet()
          changed_key_sheet(sess)
          win:add(sheet)
        end },
    }
    sheet.session = sess
    win:add(sheet)
  end

  changed_key_sheet = function(sess)
    local h, ev = sess.host, sess.event
    local here = knownhosts.name(h.address, h.port)
    local kept = knownhosts.key(here)

    sheet = ui.sheet{ title = label_of(h) .. "\u{2019}s key has changed", icon = "warning",
                      warn = true, w = 500 }
    sheet:top(48)
    sheet:text("The connection was stopped and nothing was sent. Someone may be pretending to "
               .. "be this server. If it was set up again, forget the old key and connect again.")
    sheet:box("Key kept on this machine", kept and knownhosts.fingerprint(kept) or "?", true)
    sheet:box("Key the server showed", ev.fingerprint)
    sheet:foot{
      { "Close", function()
          sess.asking = nil
          close_sheet()
          set_state(sess, "closed", sess.line)
          show_asking()
        end, true },
      { "Forget the Old Key\u{2026}", function() forget_sheet(sess) end, left = true, stop = true },
    }
  end

  --
  -- **Signing in without asking**, before a password sheet: this computer's
  -- key for a host set to it, then a password the keyring kept for it -
  -- each once a connection. Either refused, the sheet is asked for after
  -- all (`refused` in `handle`). True when a sign-in was started.
  --
  try_without_asking = function(sess)
    local h = sess.host
    local user = h.user or ""

    if not (DOOR and sess.s) or user == "" then return false end

    if h.sign_in == "key" and not sess.key_tried then
      sess.key_tried = true

      local ok, why = sess.s:sign_in_key(user, DOOR)

      if ok then
        sess.asking, sess.trying = nil, "key"
        set_state(sess, "signing", ("Signing in to %s as %s with this computer\u{2019}s key\u{2026}")
                                   :format(h.address, user))
        say("signing in to %s with this computer's key", knownhosts.name(h.address, h.port))
        return true
      end

      say("no key sign-in: %s", tostring(why))
      sess.said = "This computer\u{2019}s key could not be used: " .. tostring(why) .. "."
    end

    if not sess.kept_tried then
      sess.kept_tried = true

      local asked, password = pcall(ssh.password, DOOR, service_of(h), user)

      if asked and password and password ~= "" then
        sess.asking, sess.trying, sess.said = nil, "kept", nil
        set_state(sess, "signing", ("Signing in to %s as %s\u{2026}"):format(h.address, user))
        say("signing in to %s with the password kept for it", knownhosts.name(h.address, h.port))
        sess.s:password(user, password)
        password = nil
        return true
      end
    end

    return false
  end

  --
  -- **The first session waiting on a person, shown**: its tab chosen and
  -- its sheet up. One sheet at a time - a sheet takes the whole window - so
  -- a second session that wants one waits until the first is answered.
  --
  show_asking = function()
    if sheet then return end

    -- A sign-in started without a sheet: the next session's turn.
    for _, sess in ipairs(sessions) do
      if sess.asking == "password" and try_without_asking(sess) then win.dirty = true end
    end

    for i, sess in ipairs(sessions) do
      if sess.asking then
        if current() ~= sess then show_tab(i) end

        if sess.asking == "new_key" then
          new_key_sheet(sess)
          win:add(sheet)
        elseif sess.asking == "changed_key" then
          changed_key_sheet(sess)
          win:add(sheet)
        elseif sess.asking == "password" then
          if not try_without_asking(sess) then password_sheet(sess) end
        end

        if sheet then sheet.session = sess end
        place_pill()
        win.dirty = true
        return
      end
    end

    place_pill()
  end

  ------------------------------------------------------------------------
  -- The SSH Kit, stepped every pass.
  ------------------------------------------------------------------------

  -- The title the far side set, on its tab.
  local function retitle(sess)
    local title, changed = sess.t:title()

    if changed then
      sess.title = title or ""
      tabs.items = tab_items()
    end
  end

  local function handle(sess, ev)
    local h = sess.host
    local here = knownhosts.name(h.address, h.port)

    if ev.type == "host" then
      say("the key of %s is new: %s", here, ev.fingerprint)
      sess.event, sess.asking = ev, "new_key"
      set_state(sess, "connecting", ("Connecting to %s\u{2026}"):format(h.address))
    elseif ev.type == "host_known" then
      -- The server has proved it holds the key kept for it: only now is the
      -- password asked for, so it can never be typed for an impostor.
      say("the key of %s is the one kept", here)
      sess.asking = "password"
      set_state(sess, "connecting", ("Connected to %s. Server key matches."):format(h.address))
    elseif ev.type == "host_changed" then
      say("the key of %s HAS CHANGED: %s; refused", here, ev.fingerprint)
      sess.event, sess.asking = ev, "changed_key"
      closed(sess, "Stopped: the server\u{2019}s key has changed.")
    elseif ev.type == "refused" and (sess.trying == "key" or sess.trying == "kept") then
      -- Not a password typed: the sheet is asked for, no try counted.
      say("%s refused %s", here, sess.trying == "key" and "this computer's key"
                                 or "the password kept for it")
      sess.said = sess.trying == "key" and "The server did not let this computer\u{2019}s key in."
                  or "The password kept in Passwords was not accepted."
      sess.trying, sess.asking = nil, "password"
    elseif ev.type == "refused" then
      sess.tries = sess.tries + 1
      sess.trying, sess.keep = nil, nil
      say("%s refused a password (%d)", here, sess.tries)

      if sess.tries >= TRIES then
        if sess.s then sess.s:disconnect("too many wrong passwords") end
        closed(sess, "Too many wrong passwords.")
      else
        sess.asking = "password"
      end
    elseif ev.type == "signed_in" then
      local rows, cols = sess.t:size()
      local command = (h.command or "") ~= "" and h.command or nil

      sess.chan = sess.s:open(TERM, cols, rows, command)
      sess.signed = true

      -- A password the person asked to be remembered, kept now it has worked.
      if sess.keep and DOOR then
        local ok, why = ssh.keep_password(DOOR, service_of(h), sess.keep.user, sess.keep.password,
                                          label_of(h))

        say("the password for %s %s", here, ok and "kept in Passwords"
                                            or ("not kept: " .. tostring(why)))
      end
      sess.keep, sess.trying = nil, nil

      if not sess.chan then
        closed(sess, "The server would not open a session.")
        return
      end

      -- Its output fed to the terminal in C, from now on.
      sess.s:bind(sess.chan, sess.t)
      sess.alive_at = sys.ticks() + (h.keepalive or 30) * HZ

      -- The account as the server took it, or as the host keeps it: an empty
      -- name from the server is no name.
      local user = (ev.user ~= nil and ev.user ~= "") and ev.user or h.user
      local now = clock.now()

      say("signed in to %s as %s by %s, %d by %d", here, tostring(user),
          tostring(ev.how or "password"), rows, cols)
      remotehosts.touch(h)
      sess.since = now and now.epoch or 0
      sess.drew = true
      set_state(sess, "open", "")
      if sess == current() and not sheet then win:focus_on(term) end
    elseif ev.type == "output" then
      -- Fed to the terminal in C already: its title, and the log.
      sess.drew = true
      write_log(sess, ev)
      retitle(sess)
    elseif ev.type == "data" then
      -- Before the channel was bound: fed here, as it was.
      sess.drew = true
      sess.t:feed(ev.text)

      local reply = sess.t:reply()

      if reply ~= "" then sess.pending = sess.pending .. reply end
      retitle(sess)
    elseif ev.type == "exit" then
      sess.code = ev.code
    elseif ev.type == "close" then
      closed(sess, sess.code and sess.code ~= 0
                   and ("Connection closed, the last command said %d."):format(sess.code)
                   or "Connection closed.")
    end
  end

  local function step(sess)
    local s = sess.s

    if not s then return false end

    local changed = false

    for _, ev in ipairs(s:pump() or {}) do
      handle(sess, ev)
      changed = true
      if not sess.s then return true end
    end

    -- Keys typed and the terminal's own answers, as much as the channel takes.
    if sess.chan and sess.pending ~= "" then
      local took = s:write(sess.chan, sess.pending)

      sess.pending = sess.pending:sub(took + 1)
    end

    -- A keepalive on the host's clock; four in a row unanswered end it.
    local every = sess.host.keepalive or 30

    if sess.state == "open" and every > 0 and sess.alive_at and sys.ticks() >= sess.alive_at then
      sess.alive_at = sys.ticks() + every * HZ
      sess.unanswered = s:keepalive()

      if sess.unanswered >= UNANSWERED then
        say("%s answered none of %d keepalives", sess.label, UNANSWERED)
        s:disconnect("no answer")
        closed(sess, "The server stopped answering.")
        return true
      end
    end

    local over = s:ended()

    if over then
      closed(sess, sess.signed and ("Connection closed: " .. over) or ("Not connected: " .. over))
      changed = true
    end

    return changed
  end

  function win:on_frame()
    local changed = false
    local busy = false

    -- Every session is stepped; only the one shown is drawn again.
    for _, sess in ipairs(sessions) do
      if step(sess) and sess == current() then changed = true end

      if sess.state ~= "closed" then busy = true end
    end

    -- The window, or its text size, changed: the grid follows, and the far
    -- side is told.
    local sess = current()

    if sess and sess.t then
      local rows, cols = grid_size(sess)
      local r0, c0 = sess.t:size()

      if rows ~= r0 or cols ~= c0 then
        sess.t:resize(rows, cols)
        rows, cols = sess.t:size()
        if sess.s and sess.chan then sess.s:resize(sess.chan, cols, rows) end
        say("the grid resized to %d by %d", rows, cols)
        place_pill()
        changed = true
      end
    end

    if not sheet then
      for _, s in ipairs(sessions) do
        if s.asking then show_asking() changed = true break end
      end
    end

    -- Awake while a session might have something to say; asleep otherwise.
    win.poll_wait_ticks = busy and 1 or nil

    return changed
  end

  ------------------------------------------------------------------------
  -- The menu behind the dots, as the drawing has it.
  ------------------------------------------------------------------------

  local function more_items()
    local sess = current()
    local items = {}
    local open = sess and sess.state == "open"

    items[#items + 1] = { text = "New Session\u{2026}", on_choose = function() tell_hosts("raise", "") end }
    items[#items + 1] = { text = "Duplicate Session", disabled = not sess,
                          on_choose = function() if sess then connect(sess.host) end end }
    items[#items + 1] = { text = "Reconnect", disabled = not (sess and sess.state == "closed"),
                          on_choose = function() if sess and sess.state == "closed" then start(sess) end end }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Copy", disabled = not (sess and sess.tv and sess.tv:selected()),
                          on_choose = function() copy() end }
    items[#items + 1] = { text = "Paste", disabled = not open, on_choose = function() paste() end }
    items[#items + 1] = { text = "Clear Scrollback", disabled = not (sess and sess.t),
                          on_choose = function()
                            if sess and sess.t then
                              sess.t:clear_scrollback()
                              sess.tv:settle()
                              say("the scrollback of %s cleared", sess.label)
                              win.dirty = true
                            end
                          end }
    items[#items + 1] = { separator = true }

    if sess and sess.log then
      items[#items + 1] = { text = "Stop Logging", on_choose = function() stop_log(sess) end }
    else
      items[#items + 1] = { text = "Log to File\u{2026}", disabled = not open,
                            on_choose = function() start_log(sess) end }
    end

    items[#items + 1] = { text = "Settings\u{2026}",
                          disabled = not (sess and sess.host.name and remotehosts.get(sess.host.name)),
                          on_choose = function() tell_hosts("edit", sess.host.name) end }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Disconnect", disabled = not (sess and sess.state ~= "closed"),
                          on_choose = function() disconnect(sess) end }

    return items
  end

  more.menu = more_items
  more.on_click = function()
    win:open_menu(win.origin_x + more.x, win.origin_y + L.head, more_items())
  end

  function win:on_edit(kind)
    if kind == "paste" then return paste() end
    if kind == "copy" then return copy() end
    if kind == "selectall" then return select_all() end
    return false
  end

  ------------------------------------------------------------------------
  -- Put together.
  ------------------------------------------------------------------------

  win:add(header)
  win:add(term)
  win:add(pill)
  win:add(status)
  pill:add(reconnect)
  chrome(nil)

  local h = host_of(handed)

  if h then
    connect(h)
  else
    say("no host to connect to: %s", handed)
  end

  win:run()
end

if SESSION_ROLE then sessions_main() else hosts_main() end
