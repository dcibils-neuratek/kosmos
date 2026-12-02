-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon connect
-- kosmos: name Remote Terminal
-- kosmos: section Internet
-- Remote Terminal: the machines you use in a list, and a terminal on any of
-- them in a tab, over SSH (`docs/sshclient.md`, drawn in
-- `docs/sshclient.html`; agreed 2 December 2026, every decision as
-- recommended).
--
-- One window:
--
--   - **Hosts**, the first tab: the saved hosts with a search, the recent
--     connections under them, and the field at the top that connects to an
--     address without saving it. The chosen host on the right, with Edit...
--     and Connect. New Host... and Edit... are a sheet.
--   - **A tab a session**, each a real terminal from the VT Kit: `vi`,
--     `top` and `less` draw as in any xterm, the keys go as a terminal
--     sends them, and a resize is told to the server. When the connection
--     ends the tab keeps what it showed, dimmed, with Reconnect.
--   - **The server's key** checked against what this machine has kept
--     (`knownhosts.lua`, the `ssh` program's file): a new key is a sheet with
--     its fingerprint and *Connect and Remember*; a changed one stops the
--     connection, nothing sent, and offers *Forget the Old Key...*.
--   - **The password** asked in a sheet only after the server has proved
--     its key, as `ssh` asks; it is a Lua string here for that moment and
--     handed to the SSH Kit, which keeps it only until it is sent.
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
-- **Not here yet**, and why (`docs/sshclient.md`, steps T2 to T5):
--   - *Remember in Passwords* needs a keyring kind and door of its own
--     (`KEY_KIND_SSH`, the `sshclient` door), which is C in the keyring;
--   - signing in with this computer's key needs the same door and the SSH
--     Kit's `sign_in_key` through a signer, so there is no Keys page;
--   - keepalive needs the SSH Kit to send `keepalive@openssh.com`;
--   - scrollback needs the VT Kit to keep the lines that scroll off;
--   - the grid's drawing and keys are the Terminal's, copied below until
--     both stand on `termview.lua` (T5), which is the one copy.
-- A session's output still crosses Lua as a string a packet; the SSH Kit
-- feeding the VT Kit in C is T2's.

local ui = use("/Kosmos/Libraries/ui.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local netstream = use("/Kosmos/Libraries/netstream.lua")
local textsize = use("/Kosmos/Libraries/textsize.lua")
local termschemes = use("/Kosmos/Libraries/termschemes.lua")
local remotehosts = use("/Kosmos/Libraries/remotehosts.lua")
local knownhosts = use("/Kosmos/Libraries/knownhosts.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local ssh = use("/Kosmos/Kits/ssh")
local vtkit = use("/Kosmos/Kits/vt")

local L = ui.layout
local W, H = 920, L.head + 600
local SIDE = 16
local LEFT_W = 300
local TRIES = 3                 -- wrong passwords before the session ends
local PAD_X, PAD_Y = 12, 9      -- the grid inside its view, as the Terminal's
local TERM = "xterm-256color"

local win, err = ui.window{ title = "Remote Terminal", w = W, h = H, x = 120, y = 60,
                            header = true }

if not win then
  print("remoteterm: " .. tostring(err))
  return
end

local size = textsize.new(ui, "remoteterm")

local function say(...) print("remoteterm: " .. string.format(...)) end

--------------------------------------------------------------------------
-- Every wait, through one door.
--
-- `work` runs on the window's pass after next, so the pass in between has
-- drawn what the click changed - "Connecting..." - and `done` is handed
-- what `work` returned, or nil and why when it raised. `window:soon` runs
-- what it is given on the pass it was asked on, after the events; asking
-- again from inside it is the next pass, after a paint.
--
-- The window does not draw while `work` runs. **This becomes `window:ask`
-- when `docs/nowait.md` N3 lands**, which runs `work` on the window's worker
-- and the window keeps drawing; every wait here is already the shape that
-- needs, so only this function changes.
--------------------------------------------------------------------------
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

--------------------------------------------------------------------------
-- What the window knows.
--------------------------------------------------------------------------

local saved = remotehosts.list()      -- the saved hosts, by name
local recent = remotehosts.recent()   -- the last connections, newest first
local sessions = {}                   -- a session a tab, in the tabs' order
local chosen = nil                    -- the list's row on the right: { kind =, host = }
local detail = {}                     -- what the right side says of it, worked out once
local sheet = nil                     -- the sheet up, if any
local said = ""                       -- a sentence under the list, after something failed

local select_row, refresh_list, show_tab, connect, end_session   -- below

-- The look a session draws in: the host's scheme, or the look's own.
local function scheme_of(sess)
  return termschemes.find(sess and sess.host.colours or "") or termschemes.list[1]
end

local function label_of(h)
  return h.name or remotehosts.said(h)
end

--------------------------------------------------------------------------
-- The header and the tabs.
--------------------------------------------------------------------------

local more = ui.iconbutton{ icon = "more" }
local header = ui.header{ x = 0, y = 0, w = W, title = "Remote Terminal",
                          right = { more }, title_bar = true }

local tabs = ui.tabs{ x = 0, y = L.head, w = W, items = { { text = "Hosts" } }, on = 1 }
local TOP = L.head + tabs.h

local function current()
  return tabs.on > 1 and sessions[tabs.on - 1] or nil
end

--------------------------------------------------------------------------
-- The Hosts page.
--------------------------------------------------------------------------

local hosts_page = ui.view{ x = 0, y = TOP, w = W, h = H - TOP,
                            follow = { "left", "right", "top", "bottom" } }

local address = ui.field{ x = SIDE, y = 14, w = LEFT_W - 90, name = "Address",
                          hint = "user@address" }
local go = ui.button{ x = SIDE + LEFT_W - 82, y = 14, w = 82, text = "Connect",
                      name = "Connect to Address", go = true }
local search = ui.field{ x = SIDE, y = 52, w = LEFT_W, name = "Search", hint = "Search" }
local LIST_Y = 92
local list = ui.list{ x = SIDE, y = LIST_Y, w = LEFT_W, h = hosts_page.h - LIST_Y - 64,
                      follow = { "left", "top", "bottom" } }
local new_host = ui.button{ x = SIDE, y = hosts_page.h - 48, w = 120, text = "New Host\u{2026}",
                            follow = { "left", "bottom" } }
local foot = ui.label{ x = SIDE + 132, y = hosts_page.h - 42, w = LEFT_W - 132, text = "",
                       color = "text_dim", role = "ui", follow = { "left", "bottom" } }

-- The chosen host, on the right: its name, where it is, and each setting.
local RIGHT_X = SIDE + LEFT_W + 24
local panel = ui.view{
  x = RIGHT_X, y = 14, w = W - RIGHT_X - SIDE, h = hosts_page.h - 28,
  follow = { "left", "right", "top", "bottom" },

  draw = function(self, g)
    g:fill_round(0, 0, self.w, self.h, "sunken", L.card_r)
    g:frame_round(0, 0, self.w, self.h, "line_soft", L.card_r)

    if not chosen then
      local words = #saved == 0 and #recent == 0
                    and "No hosts yet. Type an address above, or add one with New Host\u{2026}"
                    or "Choose a host, or type an address above."

      g:text(20, 22, ui.fitted(words, self.w - 40, "ui"), "text_dim", nil, "ui")
      return
    end

    g:text(20, 18, ui.fitted(detail.title or "", self.w - 260, "label"), "text", nil, "label")
    g:text(20, 18 + gfx.height("label") + 2, ui.fitted(detail.where or "", self.w - 260, "ui"),
           "text_dim", nil, "ui")

    local y = 86

    g:fill(16, y - 12, self.w - 32, 1, "line_soft")

    for _, row in ipairs(detail.rows or {}) do
      g:text(20, y, row[1], "text_dim", nil, "ui")
      g:text(170, y, ui.fitted(tostring(row[2]), self.w - 190, "ui"), "text", nil, "ui")
      y = y + 30
    end
  end,
}

local edit = ui.button{ x = panel.w - 214, y = 18, w = 92, text = "Edit\u{2026}",
                        follow = { "right", "top" } }
local connect_chosen = ui.button{ x = panel.w - 112, y = 18, w = 92, text = "Connect",
                                  go = true, follow = { "right", "top" } }

-- The list's rows: a heading, a saved host, a recent connection.
list.draw_item = function(self, g, item, tx, y, room, on)
  if item.kind == "heading" then
    g:text(tx, y, item.text, "text_dim", nil, "ui")
    return
  end

  local name = item.kind == "host" and item.host.name or remotehosts.said(item.host)
  local right = item.kind == "host" and remotehosts.said(item.host) or (item.when or "")
  local rw = math.min(gfx.measure(right, "ui"), room // 2)

  g:text(tx, y, ui.fitted(name, room - rw - 16, "text"), "text")
  g:text(tx + room - rw - 8, y, ui.fitted(right, rw, "ui"), "text_dim", nil, "ui")

  -- A dot for a host with a session open, as the drawing has it.
  for _, s in ipairs(sessions) do
    if s.state == "open" and item.kind == "host" and s.host.name == item.host.name then
      g:fill_round(tx - 9, y + gfx.height() // 2 - 3, 6, 6, "good", 3)
      break
    end
  end
end

-- The rows, from what the window knows and what the search says.
refresh_list = function()
  local items = {}
  local shown = remotehosts.search(saved, search.text)
  local now = remotehosts.now()

  if #shown > 0 then items[#items + 1] = { kind = "heading", text = "Hosts" } end
  for _, h in ipairs(shown) do items[#items + 1] = { kind = "host", host = h } end

  if search.text:match("^%s*$") and #recent > 0 then
    items[#items + 1] = { kind = "heading", text = "Recent" }

    for _, e in ipairs(recent) do
      local when = (e.at and now) and clock.day_word(e.at, now) or ""

      items[#items + 1] = { kind = "recent", host = e, when = when }
    end
  end

  list.items = items

  -- The chosen row stays chosen, found again by what it is.
  local at = nil

  for i, it in ipairs(items) do
    if chosen and it.kind == chosen.kind
       and remotehosts.said(it.host) == remotehosts.said(chosen.host)
       and it.host.name == chosen.host.name then
      at = i
    end
  end

  if not at then
    chosen = nil
    for i, it in ipairs(items) do
      if it.kind ~= "heading" then at = i break end
    end
  end

  -- Said again from the row as it is now: a connection since changes its
  -- Last connected, a key kept its Server key.
  if at then select_row(items[at]) end

  list.selected = at or 1
  edit.hidden = chosen == nil
  connect_chosen.hidden = chosen == nil
  foot.text = said
end

--
-- **What the right side says**, worked out when a row is chosen and never
-- in a paint: the server's key read from the file, its fingerprint hashed,
-- the date turned into words.
--
select_row = function(item)
  if not item or item.kind == "heading" then return end

  chosen = item

  local h = item.host
  local here = knownhosts.name(h.address, h.port)
  local kept = knownhosts.key(here)
  local now = remotehosts.now()
  local last = h.last or h.at

  detail = {
    title = item.kind == "host" and h.name or "Recent connection",
    where = remotehosts.said(h),
    rows = {
      { "Address", h.address },
      { "Port", tostring(h.port or 22) },
      { "User", (h.user and h.user ~= "") and h.user or "Asked when connecting" },
      { "Sign in with", "Password" },
      { "Server key", kept and (knownhosts.fingerprint(kept) or "?") or "Not seen yet" },
      { "Last connected", (last and now) and clock.relative(last, now) or "Never" },
    },
  }

  if item.kind == "host" and (h.command or "") ~= "" then
    table.insert(detail.rows, { "Run on connecting", h.command })
  end

  edit.text = item.kind == "recent" and "Save\u{2026}" or "Edit\u{2026}"
  edit.hidden = false
  connect_chosen.hidden = false
end

list.on_select = function(_, item) select_row(item) end
list.on_open = function(_, item)
  if item and item.kind ~= "heading" then connect(item.host.name and remotehosts.get(item.host.name)
                                                 or item.host) end
end

search.on_change = function() refresh_list() end

--------------------------------------------------------------------------
-- A session: its terminal, drawn, and the keys it is sent.
--------------------------------------------------------------------------

local session_page = ui.view{ x = 0, y = TOP, w = W, h = H - TOP, hidden = true,
                              follow = { "left", "right", "top", "bottom" } }

local term = ui.view{ x = 0, y = 0, w = W, h = H - TOP,
                      follow = { "left", "right", "top", "bottom" } }

term.focusable = true
term.takes_tab = true            -- Tab is the far shell's, for completion

local strip = ui.view{ x = 0, y = term.h - 44, w = W, h = 44, hidden = true,
                       follow = { "left", "right", "bottom" } }
local reconnect = ui.button{ x = W - SIDE - 110, y = 8, w = 110, text = "Reconnect",
                             go = true, follow = { "right", "top" } }

-- The grid's rows and columns: as many cells of the monospace face as the
-- view holds, inside its padding.
local function grid_size()
  local face = size:face()
  local MH = math.max(1, gfx.height(face))
  local MW = math.max(1, gfx.measure("0", face))

  return math.max(1, (term.h - 2 * PAD_Y) // MH), math.max(1, (term.w - 2 * PAD_X) // MW)
end

-- A terminal from the VT Kit, the window's size now and up to the screen's.
local function new_vt()
  local rows, cols = grid_size()
  local face = size:face()
  local sw, sh = gfx.screen():size()
  local most_rows = math.max(rows, math.min(400, sh // math.max(1, gfx.height(face))))
  local most_cols = math.max(cols, math.min(1000, sw // math.max(1, gfx.measure("0", face))))

  return vtkit.new(rows, cols, most_rows, most_cols)
end

--
-- **The grid, drawn** as the Terminal draws it (`terminal.lua`,
-- `draw_grid`; one copy when both stand on `termview.lua`): a row at a time
-- from the VT Kit's runs, each run one fill where it has a colour of its
-- own and one text call. A session that ended is drawn dimmed.
--
function term:draw(g)
  local sess = current()
  local scheme = scheme_of(sess)
  local function paint(colour) return termschemes.paint(scheme, colour) end
  local ground = paint("console")

  g:fill(0, 0, self.w, self.h, ground)

  if not (sess and sess.t) then return end

  local face, px = size:face(), size:size()
  local MH = gfx.height(face)
  local MW = math.max(1, gfx.measure("0", face))
  local rows = sess.t:size()

  for r = 0, rows - 1 do
    local y = PAD_Y + r * MH

    for _, run in ipairs(sess.t:runs(r)) do
      local fg = run.fg ~= 0 and termschemes.cell(scheme, run.fg) or paint("console_text")
      local bg = run.bg ~= 0 and termschemes.cell(scheme, run.bg) or ground

      if run.reverse then fg, bg = bg, fg end

      local x = PAD_X + run.col * MW
      local w = (utf8.len(run.text) or #run.text) * MW

      if bg ~= ground then g:fill(x, y, w, MH, bg) end
      if run.text:find("[^ ]") then g:text(x, y, run.text, fg, bg, "mono", px) end
      if run.underline then g:fill(x, y + MH - 1, w, 1, fg) end
    end
  end

  if sess.state == "open" then
    local row, col, shown = sess.t:cursor()

    if shown and self.focused then
      g:fill(PAD_X + col * MW, PAD_Y + row * MH, MW, MH,
             scheme.system and "ring" or scheme.cursor)
    end
  else
    g:wash(0, 0, self.w, self.h, 0x80000000)
  end
end

function strip:draw(g)
  local sess = current()

  g:fill(0, 0, self.w, self.h, "raised")
  g:fill(0, 0, self.w, 1, "line_soft")
  g:text(SIDE, (self.h - gfx.height("ui")) // 2,
         ui.fitted(sess and sess.line or "", self.w - 2 * SIDE - 130, "ui"), "text", nil, "ui")
end

-- What a script reads of the session (`window:controls`): where it is, and
-- the rows of its grid that are not blank. What it writes goes to the far
-- side as typed, a "\r" for Return.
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

strip.control = "status"
strip.name = "Session status"

function strip:read()
  local sess = current()

  return sess and (sess.state .. ": " .. sess.line) or "no session"
end

-- The VT Kit's names for the keys the kit numbers -1 to -22, in order.
local VT_KEYS = { "up", "down", "right", "left", "home", "end", "pageup", "pagedown",
                  "insert", "delete", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8",
                  "f9", "f10", "f11", "f12" }

-- A key as the bytes a terminal sends: the VT Kit's for the keys it names,
-- in the mode the far program asked for, and the character itself for the
-- rest - Alt with a character as Escape and the character, as readline
-- reads it; Backspace as the host says.
local function bytes_of(sess, c)
  local k, mods = keys.parts(c)
  local name = VT_KEYS[-k]

  if name then
    return sess.t:key(name, mods & (keys.SHIFT | keys.ALT | keys.CTRL))
  end

  if c == 8 or c == 127 then
    return sess.host.backspace == "control-h" and "\8" or "\127"
  end

  if c >= 0 and c <= 255 then return string.char(c) end

  if k >= 0 and k <= 255 then
    if mods & keys.ALT ~= 0 then return "\27" .. string.char(k) end
    return string.char(k)
  end

  return nil
end

function term:key(c)
  local sess = current()

  if not (sess and sess.state == "open") then return false end

  local b = bytes_of(sess, c)

  if not b then return false end

  sess.pending = sess.pending .. b
  return true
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

function term:edit(kind)
  if kind == "paste" then return paste() end
  return false
end

--------------------------------------------------------------------------
-- Sheets.
--------------------------------------------------------------------------

local function close_sheet()
  local s = sheet

  sheet = nil
  if s then s:close() end
end

local function put_text(s, x, y, w, text, colour)
  local lines = ui.wrapped(text, w, "ui")

  for _, line in ipairs(lines) do
    s:put(ui.label{ x = x, y = y, w = w, text = line, color = colour or "text_dim", role = "ui" })
    y = y + gfx.height("ui") + 4
  end

  return y
end

-- A sheet's buttons along its foot, right to left: `{ text, fn, go }` each.
local function put_buttons(s, sw, sh, list_)
  local x = sw - 18

  for _, b in ipairs(list_) do
    local w = math.max(82, gfx.measure(b[1]) + 32)

    x = x - w

    local button = ui.button{ x = x, y = sh - 48, w = w, text = b[1], go = b[3] }

    button.on_click = b[2]
    s:put(button)
    x = x - 10
  end
end

--------------------------------------------------------------------------
-- A host's settings: New Host... and Edit..., one sheet.
--------------------------------------------------------------------------

local show_host_sheet

local function ask_delete(h)
  close_sheet()

  local SW, SH = 420, 160

  sheet = ui.sheet{ title = "Delete " .. h.name .. "?", w = SW, h = SH }
  put_text(sheet, 18, 48, SW - 36,
           "Its settings are taken away. The server's key stays known to this machine.")
  put_buttons(sheet, SW, SH, {
    { "Delete", function()
        close_sheet()

        local ok, why = remotehosts.remove(h.name)

        said = ok and "" or ("Not deleted: " .. tostring(why))
        say("host %s %s", h.name, ok and "deleted" or ("not deleted: " .. tostring(why)))
        saved = remotehosts.list()
        chosen = nil
        refresh_list()
        win.dirty = true
      end, true },
    { "Cancel", function() close_sheet() show_host_sheet(h, h.name) end },
  })
  win:add(sheet)
end

-- `was` is the name of the host being changed; nil for a new one.
show_host_sheet = function(h, was)
  close_sheet()

  local editing = was and remotehosts.get(was) and h or nil
  local SW, SH = 520, 470

  h = h or {}
  sheet = ui.sheet{ title = editing and ("Edit " .. h.name) or "New Host", w = SW, h = SH }

  local y = 52
  local fields = {}

  local function row(label, child)
    sheet:put(ui.label{ x = 18, y = y + 5, w = 150, text = label, color = "text_dim", role = "ui" })
    child.x, child.y = 170, y
    sheet:put(child)
    y = y + 38
    return child
  end

  fields.name = row("Name", ui.field{ w = SW - 188, name = "Name", hint = "M700",
                                      text = h.name or "" })
  fields.address = row("Address", ui.field{ w = SW - 188, name = "Host address",
                                            hint = "192.168.1.40",
                                            text = h.address or "" })
  fields.port = row("Port", ui.field{ w = 90, name = "Port", text = tostring(h.port or 22) })
  fields.user = row("User", ui.field{ w = SW - 188, name = "User", hint = "diego",
                                      text = h.user or "" })
  fields.command = row("Run on connecting", ui.field{ w = SW - 188, name = "Run on connecting",
                                                      hint = "a shell",
                                                      text = h.command or "" })

  local schemes = {}

  for _, s in ipairs(termschemes.list) do schemes[#schemes + 1] = s.name end

  fields.colours = row("Colours", ui.dropdown{ w = 180, name = "Colours", choices = schemes,
                                              value = termschemes.find(h.colours or "")
                                                      and h.colours or schemes[1] })
  fields.backspace = row("Backspace sends", ui.segments{ w = 200, name = "Backspace sends",
                                                        items = { "Delete", "Control-H" },
                                                        on = h.backspace == "control-h" and 2 or 1 })

  local why = ui.label{ x = 18, y = y + 4, w = SW - 36, text = "", color = "bad", role = "ui" }

  sheet:put(why)

  local function save()
    local colours = fields.colours.value

    if colours == schemes[1] then colours = "" end

    local new = {
      name = fields.name.text, address = fields.address.text, port = fields.port.text,
      user = fields.user.text, command = fields.command.text, colours = colours,
      backspace = fields.backspace.on == 2 and "control-h" or "delete",
      sign_in = "password", keepalive = h.keepalive, last = h.last,
    }
    local ok, kept = remotehosts.save(new, editing and editing.name or nil)

    if not ok then
      why.text = tostring(kept)
      win.dirty = true
      return
    end

    close_sheet()
    say("host %s saved, %s", kept.name, remotehosts.said(kept))
    saved = remotehosts.list()

    -- Sessions open to the host follow what it is now.
    for _, s in ipairs(sessions) do
      if editing and s.host.name == editing.name then s.host = kept end
    end

    chosen = { kind = "host", host = kept }
    refresh_list()
    select_row(chosen)
    win.dirty = true
  end

  local buttons = {
    { "Save", save, true },
    { "Cancel", function() close_sheet() end },
  }

  put_buttons(sheet, SW, SH, buttons)

  if editing then
    local del = ui.button{ x = 18, y = SH - 48, w = 130, text = "Delete Host\u{2026}" }

    del.on_click = function() ask_delete(editing) end
    sheet:put(del)
  end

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

--------------------------------------------------------------------------
-- Sessions.
--------------------------------------------------------------------------

local function tab_items()
  local items = { { text = "Hosts" } }

  for _, s in ipairs(sessions) do
    local title = s.title ~= "" and (s.label .. " \u{2014} " .. s.title) or s.label

    items[#items + 1] = { text = title, close = true }
  end

  return items
end

-- The page a tab shows, and the keyboard on it.
show_tab = function(i)
  tabs.items = tab_items()
  tabs.on = math.max(1, math.min(i, #tabs.items))

  local sess = current()

  hosts_page.hidden = sess ~= nil
  session_page.hidden = sess == nil
  header.title = sess and tabs.items[tabs.on].text or "Remote Terminal"

  if sess then
    strip.hidden = sess.state == "open"
    reconnect.hidden = sess.state ~= "closed" or sess.asking ~= nil
    win:focus_on(term)
  else
    saved, recent = remotehosts.list(), remotehosts.recent()
    refresh_list()
  end

  win.dirty = true
end

tabs.on_choose = function(_, i) show_tab(i) end
tabs.on_change = function(_, i) show_tab(i) end
tabs.on_close = function(_, i)
  if i > 1 then end_session(sessions[i - 1]) end
end

-- A session's state and the line its strip says.
local function set_state(sess, state, line)
  sess.state, sess.line = state, line or sess.line

  if sess == current() then
    strip.hidden = state == "open"
    reconnect.hidden = state ~= "closed" or sess.asking ~= nil
  end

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

-- The session over, its tab kept with what it showed.
local function closed(sess, why)
  if sess.state == "closed" then return end

  local where = knownhosts.name(sess.host.address, sess.host.port)

  say("closed %s: %s", where, tostring(why))
  log_grid(sess)
  sess.s = nil
  sess.chan = nil
  set_state(sess, "closed", why)
end

local show_asking            -- the sheet a session is waiting on: below

--
-- **A connection, made without waiting in the click**: the name looked
-- up, the TCP connection made and the SSH Kit started, through `ask`; the
-- key exchange then goes on in `on_frame`. The server's key kept for this
-- host is handed to the kit, which compares it.
--
local function start(sess)
  local h = sess.host
  local here = knownhosts.name(h.address, h.port)
  local port = (h.port or 22) ~= 22 and (" on port " .. h.port) or ""

  sess.state = "starting"       -- so a failure below is said, after a Reconnect too

  local t, bad = new_vt()

  sess.s, sess.chan, sess.title, sess.pending = nil, nil, "", ""
  sess.tries, sess.code, sess.asking, sess.event = 0, nil, nil, nil
  sess.signed = false
  if not t then
    closed(sess, "No terminal: " .. tostring(bad))
    return
  end

  sess.t = t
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
  local sess = { host = h, label = label_of(h), title = "", line = "", pending = "" }

  sessions[#sessions + 1] = sess
  show_tab(#sessions + 1)
  start(sess)
  return sess
end

-- A tab closed: the session ended, and the tab before it shown when it
-- was the one shown.
end_session = function(sess)
  if sess.s then pcall(sess.s.disconnect, sess.s, "closed") end

  for i, s in ipairs(sessions) do
    if s == sess then
      local on = tabs.on

      sess.gone = true
      table.remove(sessions, i)
      if sheet and sheet.session == sess then close_sheet() end
      say("tab %s closed", sess.label)
      show_tab(on >= i + 1 and on - 1 or on)
      break
    end
  end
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
    foot.text = said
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

  said = ""
  connect({ address = where.address, port = where.port, user = where.user or "",
            backspace = "delete", colours = "" })
end

address.on_enter = function() go.on_click() end

connect_chosen.on_click = function()
  if chosen then connect(kept_as(chosen.host)) end
end

reconnect.on_click = function()
  local sess = current()

  if sess and sess.state == "closed" then start(sess) end
end

--------------------------------------------------------------------------
-- What a session waits on a person for: a sheet over the window.
--------------------------------------------------------------------------

local function new_key_sheet(sess)
  local h, ev = sess.host, sess.event
  local SW, SH = 520, 250

  sheet = ui.sheet{ title = "First connection to " .. label_of(h), w = SW, h = SH }

  local y = put_text(sheet, 18, 48, SW - 36,
                     ("This machine has not seen %s's key before. If you can, check that "
                      .. "it matches the one the server shows."):format(h.address))

  sheet:put(ui.label{ x = 18, y = y + 10, w = 120, text = "Server key", color = "text_dim",
                      role = "ui" })
  sheet:put(ui.label{ x = 18, y = y + 32, w = SW - 36, role = "ui",
                      text = ui.fitted(ev.fingerprint, SW - 36, "ui") })

  put_buttons(sheet, SW, SH, {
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
        closed(sess, "The server's key was not accepted.")
        show_asking()
      end },
  })
end

local function password_sheet(sess)
  local h = sess.host
  local need_user = (h.user or "") == ""
  local SW, SH = 460, need_user and 260 or 220
  local who = need_user and h.address or (h.user .. "@" .. h.address)

  sheet = ui.sheet{ title = "Password for " .. who, w = SW, h = SH }

  local first = sess.tries == 0
  local y = put_text(sheet, 18, 48, SW - 36,
                     first and ("Connected to %s. Server key matches."):format(h.address)
                     or "That password was not accepted. Try again.",
                     first and "text_dim" or "bad")
  local user

  if need_user then
    sheet:put(ui.label{ x = 18, y = y + 14, w = 100, text = "User", color = "text_dim", role = "ui" })
    user = ui.field{ x = 120, y = y + 10, w = SW - 138, name = "User" }
    sheet:put(user)
    y = y + 38
  end

  sheet:put(ui.label{ x = 18, y = y + 14, w = 100, text = "Password", color = "text_dim",
                      role = "ui" })

  local password = ui.field{ x = 120, y = y + 10, w = SW - 138, name = "Password", secret = true }

  sheet:put(password)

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
    text = nil
    win:focus_on(term)
    show_asking()
  end

  password.on_enter = sign_in

  put_buttons(sheet, SW, SH, {
    { "Sign In", sign_in, true },
    { "Cancel", function()
        sess.asking = nil
        close_sheet()
        if sess.s then sess.s:disconnect("cancelled") end
        closed(sess, "Signing in was cancelled.")
        show_asking()
      end },
  })

  win:add(sheet)
  win:focus_on(need_user and user or password)
  return true
end

local function changed_key_sheet(sess)
  local h, ev = sess.host, sess.event
  local here = knownhosts.name(h.address, h.port)
  local kept = knownhosts.key(here)
  local SW, SH = 560, 330

  sheet = ui.sheet{ title = label_of(h) .. "'s key has changed", w = SW, h = SH }

  local y = put_text(sheet, 18, 48, SW - 36,
                     "The connection was stopped and nothing was sent. Someone may be "
                     .. "pretending to be this server. If it was set up again, forget the old "
                     .. "key and connect again.")

  local function line(label, value)
    sheet:put(ui.label{ x = 18, y = y + 10, w = SW - 36, text = label, color = "text_dim",
                        role = "ui" })
    sheet:put(ui.label{ x = 18, y = y + 30, w = SW - 36, role = "ui",
                        text = ui.fitted(value or "?", SW - 36, "ui") })
    y = y + 52
  end

  line("Key kept on this machine", kept and knownhosts.fingerprint(kept))
  line("Key the server showed", ev.fingerprint)

  put_buttons(sheet, SW, SH, {
    { "Close", function()
        sess.asking = nil
        close_sheet()
        set_state(sess, "closed", sess.line)
        show_asking()
      end, true },
    { "Forget the Old Key\u{2026}", function()
        close_sheet()

        local SW2, SH2 = 440, 170

        sheet = ui.sheet{ title = "Forget the old key?", w = SW2, h = SH2 }
        put_text(sheet, 18, 48, SW2 - 36,
                 ("Only if you know %s was set up again. The next connection shows "
                  .. "its new key to check."):format(h.address))
        put_buttons(sheet, SW2, SH2, {
          { "Forget", function()
              local ok, why = knownhosts.forget(here)

              say("the key of %s %s", here, ok and "forgotten" or ("not forgotten: " .. tostring(why)))
              sess.asking = nil
              close_sheet()
              start(sess)
              show_asking()
            end, true },
          { "Cancel", function()
              close_sheet()
              changed_key_sheet(sess)
              win:add(sheet)
            end },
        })
        win:add(sheet)
      end },
  })
end

--
-- **The first session waiting on a person, shown**: its tab chosen and
-- its sheet up. One sheet at a time - a sheet takes the whole window - so
-- a second session that wants one waits until the first is answered.
--
show_asking = function()
  if sheet then return end

  for i, sess in ipairs(sessions) do
    if sess.asking then
      if current() ~= sess then show_tab(i + 1) end

      if sess.asking == "new_key" then
        new_key_sheet(sess)
        win:add(sheet)
      elseif sess.asking == "changed_key" then
        changed_key_sheet(sess)
        win:add(sheet)
      elseif sess.asking == "password" then
        password_sheet(sess)
      end

      if sheet then sheet.session = sess end
      win.dirty = true
      return
    end
  end
end

--------------------------------------------------------------------------
-- The SSH Kit, stepped every pass.
--------------------------------------------------------------------------

local function handle(sess, ev)
  local h = sess.host
  local here = knownhosts.name(h.address, h.port)

  if ev.type == "host" then
    say("the key of %s is new: %s", here, ev.fingerprint)
    sess.event, sess.asking = ev, "new_key"
    set_state(sess, "connecting", "Waiting for the server's key to be accepted.")
  elseif ev.type == "host_known" then
    -- The server has proved it holds the key kept for it: only now is the
    -- password asked for, so it can never be typed for an impostor.
    say("the key of %s is the one kept", here)
    sess.asking = "password"
    set_state(sess, "connecting", "Server key matches.")
  elseif ev.type == "host_changed" then
    say("the key of %s HAS CHANGED: %s; refused", here, ev.fingerprint)
    sess.event, sess.asking = ev, "changed_key"
    closed(sess, "Stopped: the server's key has changed.")
  elseif ev.type == "refused" then
    sess.tries = sess.tries + 1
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

    if not sess.chan then
      closed(sess, "The server would not open a session.")
      return
    end

    say("signed in to %s as %s, %d by %d", here, tostring(ev.user or h.user), rows, cols)
    remotehosts.touch(h)
    set_state(sess, "open", "")
    if sess == current() and not sheet then win:focus_on(term) end
  elseif ev.type == "data" then
    sess.t:feed(ev.text)

    local reply = sess.t:reply()

    if reply ~= "" then sess.pending = sess.pending .. reply end

    local title, changed = sess.t:title()

    if changed then
      sess.title = title or ""
      tabs.items = tab_items()
      if sess == current() then header.title = tabs.items[tabs.on].text end
    end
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

  local over = s:ended()

  if over then
    closed(sess, sess.signed and ("Connection closed: " .. over) or ("Not connected: " .. over))
    changed = true
  end

  return changed
end

function win:on_frame()
  local changed = false
  local live = false

  -- Every session is stepped; only the one shown is drawn again.
  for _, sess in ipairs(sessions) do
    if step(sess) and sess == current() then changed = true end

    if sess.state ~= "closed" then live = true end
  end

  -- The window, or its text size, changed: the grid follows, and the far
  -- side is told.
  local sess = current()

  if sess and sess.t then
    local rows, cols = grid_size()
    local r0, c0 = sess.t:size()

    if rows ~= r0 or cols ~= c0 then
      sess.t:resize(rows, cols)
      rows, cols = sess.t:size()
      if sess.s and sess.chan then sess.s:resize(sess.chan, cols, rows) end
      say("the grid resized to %d by %d", rows, cols)
      changed = true
    end
  end

  if not sheet then
    for _, s in ipairs(sessions) do
      if s.asking then show_asking() changed = true break end
    end
  end

  -- Awake while a session might have something to say; asleep otherwise.
  win.poll_wait_ticks = live and 1 or nil

  return changed
end

--------------------------------------------------------------------------
-- The menu behind the dots.
--------------------------------------------------------------------------

local function more_items()
  local sess = current()
  local items = {}

  if sess then
    items[#items + 1] = { text = "Duplicate Session", on_choose = function() connect(sess.host) end }
    items[#items + 1] = { text = "Reconnect", disabled = sess.state ~= "closed",
                          on_choose = function() if sess.state == "closed" then start(sess) end end }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Paste", on_choose = function() paste() end }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Text Size", submenu = size:items() }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Disconnect", disabled = sess.state == "closed",
                          on_choose = function()
                            if sess.s then sess.s:disconnect("goodbye") end
                            closed(sess, "Disconnected.")
                          end }
    items[#items + 1] = { text = "Close Tab", on_choose = function() end_session(sess) end }
  else
    items[#items + 1] = { text = "New Host\u{2026}", on_choose = function() show_host_sheet(nil) end }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Text Size", submenu = size:items() }
  end

  return items
end

more.menu = more_items
more.on_click = function()
  win:open_menu(win.origin_x + more.x, win.origin_y + L.head, more_items())
end

function win:on_edit(kind)
  if kind == "paste" then return paste() end
  return false
end

--------------------------------------------------------------------------
-- Put together.
--------------------------------------------------------------------------

hosts_page:add(address)
hosts_page:add(go)
hosts_page:add(search)
hosts_page:add(list)
hosts_page:add(new_host)
hosts_page:add(foot)
hosts_page:add(panel)
panel:add(edit)
panel:add(connect_chosen)

session_page:add(term)
session_page:add(strip)
strip:add(reconnect)

win:add(header)
win:add(tabs)
win:add(hosts_page)
win:add(session_page)

refresh_list()
show_tab(1)

-- An address handed in - `wm remoteterm diego@m700` - connects at once.
local asked = tostring(args or ""):match("^%s*(.-)%s*$")

if asked ~= "" then
  address.text = asked
  go.on_click()
end

win:run()
