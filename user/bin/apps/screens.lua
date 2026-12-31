-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon connect
-- kosmos: name Remote Screen
-- kosmos: section Internet
-- kosmos: about Another computer's screen in a window, over VNC
-- kosmos: folders none
-- **Remote Screen**: another computer's screen in a Kosmos window, with this
-- machine's keyboard and pointer sent back to it - a VNC client
-- (`docs/screens.md`, drawn in `docs/screens.html`). Diego, 12 October
-- 2026: "is there any way we can create a quick vnc client for kosmos so i
-- can access my mac over vnc from kosmos?". The other side of `vncd`.
--
--   screens                        the first window: machines, and an address
--   screens 192.168.1.38[:5900]    the same, that address filled in
--   screens HOST --connect         connected at once, when no password is asked
--   screens HOST --actual          shown at actual size rather than fitted
--   screens HOST --raw             asking for raw pixels only, never ZRLE
--   screens ... --tell             and saying what it does, for a test to see
--
-- **Two windows, one after the other, in one process.** The first is the
-- drawing's third - machines on the network (`_rfb._tcp`, `mdns.lua`), the
-- ones used before (the settings kit's `screens`), and an address, a port
-- and a password - drawn by the kit, so every control is reachable by name.
-- The handshake happens there, so a wrong password, a Mac offering only
-- Apple's sign-in or nothing answering is said in that window, as the
-- drawing's fourth says it. Once the server has said who it is, that
-- window closes and the screen's opens: a window that draws its own pixels,
-- the picture fitted or at actual size, its header and foot as drawn
-- (`pixelkit.lua`), and full screen a window of its own. The connection is
-- this process's and outlives each window.
--
-- **What VNC is, is the RFB kit's** (`rfb.lua`): the handshake, the
-- messages, the keysyms. **The picture's bytes never cross Lua**: they go
-- from the connection's ring into a region (`conn:read_into`), through the
-- connection's one zlib stream (`zstream:inflate`) into a second, and from
-- there into the remote screen's surface - a region too - by the Graphics
-- Kit (`surface:zrle_decode`, or `surface:unpack` for raw rectangles), all
-- in C. Lua reads twelve bytes of each rectangle's header and four of a
-- ZRLE length, and says where.
--
-- **The rate is the server's**: the next update is asked for the moment
-- one has been read, so a busy screen comes as fast as the network and
-- these steps allow, and an idle one sends nothing. The window draws what
-- changed at most sixty times a second.
--
-- Not here yet (`docs/screens.md`): the password kept in the keyring - it
-- is typed each time, and lives in this process only; Apple's own sign-in;
-- the clipboard; CopyRect, which is not asked for.

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local rfb = use("/Kosmos/Libraries/rfb.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local netstream = use("/Kosmos/Libraries/netstream.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local compress = use("/Kosmos/Kits/compress")

local L, theme = ui.layout, ui.theme
local NAME = "Remote Screen"
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local ARGS = tostring(args or "")
local TELL = ARGS:find("--tell", 1, true) ~= nil
local RAW_ONLY = ARGS:find("--raw", 1, true) ~= nil
local AT_ONCE = ARGS:find("--connect", 1, true) ~= nil
local START_ACTUAL = ARGS:find("--actual", 1, true) ~= nil
local HANDED = ARGS:match("^%s*([^%-%s]%S*)")

local function say(fmt, ...) print("screens: " .. fmt:format(...)) end
local function tell(fmt, ...) if TELL then say(fmt, ...) end end

-- "host", "host:5901", or "host:1" - a display number, as VNC writes it.
local function split_address(text)
  local host, port = tostring(text or ""):match("^%s*([^:%s]+):?(%d*)%s*$")

  port = math.tointeger(tonumber(port or ""))

  if port and port < 100 then port = 5900 + port end

  return host, port
end

--------------------------------------------------------------------------
-- **A connection**, whichever window shows it.
--------------------------------------------------------------------------

local INBOX = 1024 * 1024      -- what has arrived and not yet been read
local MOST_CUT = 16 << 20               -- the longest text taken from there
local MOST_ZRLE = 64 << 20     -- a rectangle's compressed bytes, at most

local Session = {}
Session.__index = Session

function Session.new(host, port, password)
  return setmetatable({ host = host, port = port or 5900, password = password,
                        stage = "new", out = "", got = 0, frames = 0, damage = {},
                        encoding = nil }, Session)
end

-- Where it is, as a person writes it.
function Session:where()
  return self.port == 5900 and self.host or (self.host .. ":" .. self.port)
end

-- Ended, and why: `kind` is the RFB kit's problem, or "network" or "ended".
function Session:fail(kind, why)
  if self.stage == "failed" then return end

  self.stage, self.problem, self.why = "failed", kind, why
  say("%s: %s (%s)", self:where(), tostring(why), tostring(kind))

  if self.conn then pcall(self.conn.close, self.conn) end
  self.conn = nil
end

-- The name looked up and the connection made: a wait, so the window runs it
-- through `ask`. True, or nil and the sentence.
function Session:connect()
  local where, why = netstream.address(self.host)

  if not where then
    self:fail("network", ("Couldn't find %s: %s"):format(self.host, tostring(why)))
    return nil, self.why
  end

  local conn, refused, words = fs.connect("/Network", where, self.port)

  if not conn then
    self:fail("network", ("Nothing answered at %s - is screen sharing on? (%s)")
                         :format(self:where(), tostring(words or refused)))
    return nil, self.why
  end

  local inbox, oops = regions.make(INBOX)

  if not inbox then
    pcall(conn.close, conn)
    self:fail("network", "No room for what arrives: " .. tostring(oops))
    return nil, self.why
  end

  self.conn, self.inbox, self.have, self.head = conn, inbox, 0, 0
  self.hs = rfb.client(self.password)
  self.stage = "handshake"
  self.since = sys.ticks()
  return true
end

function Session:avail() return self.have - self.head end
function Session:peek(n) return sys.region_read(self.inbox.cap, self.head, n) end
function Session:skip(n) self.head = self.head + n end

function Session:send(bytes)
  if not self.conn then return end

  self.out = self.out .. bytes
  self:flush()
end

function Session:flush()
  while self.conn and #self.out > 0 do
    local wrote = self.conn:write(self.out)

    if not wrote or wrote == 0 then return end

    self.out = self.out:sub(wrote + 1)
  end
end

-- What has arrived, after what is still unread: the unread moved to the
-- front first once it is behind half the room, so a rectangle's rows always
-- have somewhere to land.
function Session:fill()
  if not self.conn then return 0 end

  local left = self.have - self.head

  if self.head > 0 and (left == 0 or self.head > INBOX // 2) then
    if left > 0 then compress.copy_into(self.inbox.at + self.head, self.inbox.at, left) end

    self.have, self.head = left, 0
  end

  local room = INBOX - self.have
  local n = room > 0 and self.conn:read_into(self.inbox.at + self.have, room) or nil

  if n then
    self.have = self.have + n
    self.got = self.got + n
  end

  return n or 0
end

-- The remote screen's picture: a surface over a region of its own, black.
function Session:picture_of(w, h)
  if self.pic then self.pic.surface:free() regions.free(self.pic.region) end
  if self.tiles then regions.free(self.tiles) self.tiles = nil end

  local region, why = regions.make(gfx.bytes(w, h))

  if not region then return nil, why end

  local surface = gfx.wrap{ at = region.at, w = w, h = h, region = region.cap, offset = 0 }

  surface:fill(0, 0, w, h, 0xff000000)
  self.pic = { region = region, surface = surface }
  self.w, self.h = w, h
  return true
end

function Session:handshake()
  while self.stage == "handshake" and self:avail() > 0 do
    local used, reply = self.hs:take(self:peek(math.min(self:avail(), 8192)))

    if not used then
      self:fail(self.hs.problem, self.hs.why)
      return
    end

    self:skip(used)

    if reply ~= "" then self:send(reply) end

    local server = self.hs.server

    if server then
      local ok, why = self:picture_of(server.w, server.h)

      if not ok then
        self:fail("network", "No room for a " .. server.w .. "x" .. server.h .. " screen: " .. tostring(why))
        return
      end

      self.name = server.name ~= "" and server.name or self.host
      self.zstream = compress.zstream()
      self:send(rfb.set_pixel_format(rfb.NATIVE))
      self:send(rfb.set_encodings(RAW_ONLY and { rfb.RAW, rfb.DESKTOP_SIZE }
                                  or { rfb.ZRLE, rfb.RAW, rfb.DESKTOP_SIZE }))
      self:send(rfb.update_request(false, 0, 0, self.w, self.h))
      self.stage = "normal"
      say("connected to %s, %q, %dx%d, version 3.%d", self:where(), self.name, self.w, self.h,
          self.hs.minor)
      return
    end

    if used == 0 then return end
  end
end

-- A changed rectangle, for the window to draw.
function Session:changed(x, y, w, h)
  local d = self.damage

  d[#d + 1] = { x, y, w, h }
end

-- One rectangle's body, as far as its bytes have come. False to wait.
function Session:body()
  local r = self.rect

  if r.enc == rfb.RAW then
    local per = r.w * 4
    local rows = math.min(r.h - r.row, self:avail() // per)

    if rows <= 0 then return false end

    self.pic.surface:unpack(r.x, r.y + r.row, r.w, rows, rfb.NATIVE, self.inbox.at + self.head)
    self:skip(rows * per)
    r.row = r.row + rows

    if r.row >= r.h then
      self:changed(r.x, r.y, r.w, r.h)
      self.rect = nil
    end

    return true
  end

  -- ZRLE: its length, its bytes through the stream into the tiles' region
  -- as they come, and the tiles read once they are all there.
  if r.left == nil then
    if self:avail() < 4 then return false end

    r.left, r.out = string.unpack(">I4", self:peek(4)), 0
    self:skip(4)

    if r.left > MOST_ZRLE then
      self:fail("protocol", "a rectangle of more than 64 MB")
      return false
    end

    if not self.tiles then
      local t, why = regions.make(gfx.zrle_bound(self.w, self.h))

      if not t then
        self:fail("network", "No room for a rectangle's tiles: " .. tostring(why))
        return false
      end

      self.tiles = t
    end
  end

  local n = math.min(self:avail(), r.left)

  if n > 0 then
    local got, why = self.zstream:inflate(self.inbox.at + self.head, n, self.tiles.at + r.out,
                                          self.tiles.size - r.out)

    if not got then
      self:fail("protocol", "A rectangle that would not inflate: " .. tostring(why))
      return false
    end

    r.out, r.left = r.out + got, r.left - n
    self:skip(n)
  end

  if r.left > 0 then return n > 0 end

  local took, why = self.pic.surface:zrle_decode(r.x, r.y, r.w, r.h, rfb.NATIVE, self.tiles.at, r.out)

  if took ~= r.out then
    self:fail("protocol", "Tiles that are not ZRLE's: " .. tostring(why or "bytes left over"))
    return false
  end

  self:changed(r.x, r.y, r.w, r.h)
  self.rect = nil
  return true
end

-- Everything that has arrived, read: updates into the picture, the rest
-- passed over. Nothing here waits.
function Session:pump()
  if self.stage == "handshake" then self:fill() self:handshake() end
  if self.stage ~= "normal" then return end

  self:fill()

  while self.stage == "normal" do
    if self.cut then
      local n = math.min(self.cut.left, self:avail())

      if n == 0 and self.cut.left > 0 then break end

      if n > 0 then self.cut[#self.cut + 1] = self:peek(n) end
      self:skip(n)
      self.cut.left = self.cut.left - n

      if self.cut.left == 0 then
        self.copied = rfb.from_latin1(table.concat(self.cut))
        self.cut = nil
      end
    elseif self.passing and self.passing > 0 then
      local n = math.min(self.passing, self:avail())

      if n == 0 then break end

      self:skip(n)
      self.passing = self.passing - n
    elseif self.rect then
      if not self:body() then break end
    elseif self.rects_left and self.rects_left > 0 then
      if self:avail() < 12 then break end

      local x, y, w, h, enc = string.unpack(">I2I2I2I2i4", self:peek(12))

      self:skip(12)
      self.rects_left = self.rects_left - 1

      if enc == rfb.DESKTOP_SIZE then
        local ok, why = self:picture_of(w, h)

        if not ok then self:fail("network", "No room for the new size: " .. tostring(why)) break end

        self.resized = true
        say("the screen is %dx%d now", w, h)
      elseif enc ~= rfb.RAW and enc ~= rfb.ZRLE then
        self:fail("protocol", ("an encoding it was not asked for (%d)"):format(enc))
      elseif x + w > self.w or y + h > self.h then
        self:fail("protocol", ("a rectangle %dx%d at %d,%d off a %dx%d screen")
                              :format(w, h, x, y, self.w, self.h))
      elseif w > 0 and h > 0 then
        self.rect = { x = x, y = y, w = w, h = h, enc = enc, row = 0 }
        self.encoding = enc == rfb.ZRLE and "ZRLE" or "Raw"
      end
    elseif self.rects_left == 0 then
      -- An update read whole: the next asked for at once.
      self.rects_left = nil
      self.frames = self.frames + 1
      self:send(rfb.update_request(true, 0, 0, self.w, self.h))

      if self.frames == 1 then tell("the first update, %s", tostring(self.encoding)) end
    else
      if self:avail() < 1 then break end

      local kind = self:peek(1):byte()

      if kind == 0 then
        if self:avail() < 4 then break end

        self.rects_left = string.unpack(">I2", self:peek(4), 3)
        self:skip(4)
      elseif kind == 1 then
        -- SetColourMapEntries: never for true colour; passed over.
        if self:avail() < 6 then break end

        self.passing = 6 + 6 * string.unpack(">I2", self:peek(6), 5)
      elseif kind == 2 then
        self:skip(1)                                 -- Bell
      elseif kind == 3 then
        -- ServerCutText: what was copied on the other computer.
        if self:avail() < 8 then break end

        local n = string.unpack(">I4", self:peek(8), 5)

        self:skip(8)
        if n > MOST_CUT then self.passing = n else self.cut = { left = n } end
      else
        self:fail("protocol", ("a message this does not know (%d)"):format(kind))
      end
    end
  end

  if self.conn and self.conn:closed() and self:avail() == 0 then
    self:fail("ended", "The connection ended")
  end

  self:flush()
end

function Session:close()
  if self.conn then pcall(self.conn.close, self.conn) end
  self.conn = nil
  if self.pic then self.pic.surface:free() regions.free(self.pic.region) self.pic = nil end
  regions.free(self.inbox, self.tiles)
  self.inbox, self.tiles = nil, nil
end

-- Keys and the pointer, as RFB writes them.
function Session:key(down, keysym)
  if self.stage == "normal" then self:send(rfb.key_event(down, keysym)) end
end

function Session:pointer(mask, x, y)
  if self.stage == "normal" then
    self:send(rfb.pointer_event(mask, math.min(x, self.w - 1), math.min(y, self.h - 1)))
  end
end

--------------------------------------------------------------------------
-- The machines used, in the settings kit's `screens`, newest first.
--------------------------------------------------------------------------

local kept = prefs.open("screens", { recent = {} })

local function remember(s)
  local list = { { name = s.name, host = s.host, port = s.port,
                   at = (fs.read("/Devices/clock") or {}).epoch } }

  for _, r in ipairs(type(kept.recent) == "table" and kept.recent or {}) do
    if #list < 8 and not (r.host == s.host and r.port == s.port) then list[#list + 1] = r end
  end

  kept:set("recent", list)
end

--------------------------------------------------------------------------
-- **The first window** (the drawing's third): what is on the network,
-- what was used, and an address.
--------------------------------------------------------------------------

local function first_window(fill, warn)
  local W, H, SIDE = 820, 436, 230
  local win = ui.window{ title = NAME, w = W, h = H, x = 140, y = 80, header = true }

  if not win then return nil end

  local found = {}                       -- machines on the network
  local session = nil                    -- connecting, or connected
  local said = warn or ""                -- what went wrong, at the form's top
  local chosen = nil                     -- the sidebar's row
  local looked = 0

  local more = ui.iconbutton{ icon = "more", name = "more" }
  local header = ui.header{ x = 0, y = 0, w = W, title = NAME, right = { more }, title_bar = true }
  local side = ui.view{ x = 0, y = L.head, w = SIDE, h = H - L.head }

  function side:draw(g)
    g:fill(0, 0, self.w, self.h, "panel")
    g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  end

  local list = ui.sidebar{ x = 0, y = L.head + 8, w = SIDE - 1, h = H - L.head - 8,
                           name = "Machines" }
  local FX, FW = SIDE + 26 + 122, W - SIDE - 52 - 122
  local form = ui.view{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head }
  local address = ui.field{ x = FX, y = L.head + 112, w = FW, name = "Address",
                            hint = "192.168.1.38" }
  local port = ui.field{ x = FX, y = L.head + 152, w = 90, name = "Port", text = "5900" }
  local password = ui.field{ x = FX, y = L.head + 192, w = FW, name = "Password", secret = true,
                             hint = "Its screen sharing password" }
  local control = ui.checkbox{ x = FX, y = L.head + 232, name = "Control",
                               text = "Control the screen, not only watch it", checked = true }
  local connect = ui.button{ x = W - 26 - 92, y = H - 26 - 31, w = 92, text = "Connect", go = true,
                             name = "Connect" }
  local cancel = ui.button{ x = connect.x - 10 - 80, y = connect.y, w = 80, text = "Cancel",
                            name = "Cancel" }

  if fill then
    address.text = fill.host or ""
    port.text = tostring(fill.port or 5900)
    if fill.password then password.text = fill.password end
  end

  local function title_of()
    if session and session.stage ~= "failed" then return "Connecting to " .. session:where() .. "\u{2026}" end
    if chosen then return chosen.title end
    return "Connect to a screen"
  end

  function form:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)

    local x = 26
    local y = 22

    g:text(x, y, ui.fitted(title_of(), self.w - 52, "title"), theme.text, nil, "title")
    y = y + gfx.height("title") + 4
    g:text(x, y, ui.fitted("Its password is the one set in its screen sharing - on a Mac, under "
                           .. "\u{201c}VNC viewers may control screen with password\u{201d}.",
                           self.w - 52, "ui"), theme.text_dim, nil, "ui")

    if said ~= "" then
      local wy = 66 - 4

      g:fill_round(x, wy, self.w - 52, 34, theme.mix(theme.window, theme.bad, 180), theme.radius.control)
      g:text(x + 12, wy + (34 - gfx.height()) // 2, ui.fitted(said, self.w - 76, "ui"), theme.bad,
             nil, "ui")
    end

    for i, label in ipairs{ "Address", "Port", "Password" } do
      local ly = 112 + (i - 1) * 40 + (31 - gfx.height()) // 2
      g:text(x + 110 - gfx.measure(label), ly, label, theme.text_dim, nil, "ui")
    end
  end

  -- The rows: the network's, then the ones used.
  local function rows()
    local items = { { heading = true, name = "On this network" } }

    if #found == 0 then
      items[#items + 1] = { id = "none", name = "Nothing sharing its screen", dim = true }
    end

    for i, m in ipairs(found) do
      items[#items + 1] = { id = "net" .. i, name = m.name, icon = "display",
                            sub = (m.address or m.host or "") .. " \u{b7} screen sharing" }
    end

    local recent = type(kept.recent) == "table" and kept.recent or {}

    if #recent > 0 then
      items[#items + 1] = { gap = true }
      items[#items + 1] = { heading = true, name = "Recent" }
    end

    local now = (fs.read("/Devices/clock") or {}).epoch

    for i, r in ipairs(recent) do
      local when = (r.at and now) and clock.relative(r.at, now) or ""
      local where = (r.port or 5900) == 5900 and r.host or (tostring(r.host) .. ":" .. tostring(r.port))

      items[#items + 1] = { id = "recent" .. i, name = tostring(r.name or where), icon = "display",
                            sub = where .. (when ~= "" and (" \u{b7} " .. when) or "") }
    end

    list.items = items
  end

  local function browse()
    local ok, mdns = pcall(use, "/Kosmos/Libraries/mdns.lua")

    if not ok then return end

    pcall(mdns.browse, "_rfb._tcp")

    local got = select(2, pcall(mdns.instances, "_rfb._tcp"))

    found = type(got) == "table" and got or {}
    rows()
  end

  list.on_select = function(_, id)
    local recent = type(kept.recent) == "table" and kept.recent or {}
    local n = tonumber(tostring(id):match("%d+$") or "")

    if tostring(id):match("^net") and found[n] then
      local m = found[n]

      chosen = { title = m.name }
      address.text = m.address or m.host or ""
      port.text = tostring(m.port or 5900)
    elseif tostring(id):match("^recent") and recent[n] then
      local r = recent[n]

      chosen = { title = tostring(r.name or r.host) }
      address.text = tostring(r.host or "")
      port.text = tostring(r.port or 5900)
    end

    password.text = ""
    win:focus_on(password)
    win.dirty = true
  end

  local done = nil                     -- the session, once it is through

  local function go()
    if session and session.stage ~= "failed" then return end

    local host, p = split_address(address.text)
    local typed = math.tointeger(tonumber(port.text or ""))

    if not host then
      said = "Type the address of the computer whose screen you want."
      win.dirty = true
      return
    end

    p = typed or p or 5900
    session = Session.new(host, p, password.text ~= "" and password.text or nil)
    session.control = control.checked
    said = ""
    connect.disabled = true
    win.dirty = true
    tell("connecting to %s", session:where())

    -- The lookup and the connection are waits: run on the pass after next,
    -- so this one draws "Connecting..." first.
    win:soon(function()
      win:soon(function()
        session:connect()
        win.dirty = true
      end)
    end)
  end

  connect.on_click = go
  password.on_enter = go
  address.on_enter = go
  cancel.on_click = function() win:close() end

  more.on_click = function()
    win:open_menu(win.origin_x + more.x, win.origin_y + L.head, {
      { heading = true, text = "Screen" },
      { text = "Connect", disabled = session ~= nil and session.stage ~= "failed",
        on_choose = go },
      { text = "Look Again on This Network", on_choose = function() browse() win.dirty = true end },
      ui.shortcuts_foot(),
    })
  end

  function win:on_frame()
    local changed = false

    if session and session.stage ~= "failed" and session.stage ~= "new" then
      session:pump()

      if session.stage == "normal" then
        done = session
        win:close()
        return false
      end
    end

    if session and session.stage == "failed" then
      local p = session.problem

      said = p == "password" and (session.password and
               (("%s did not take that password. It is the one in its screen sharing settings, "
                 .. "not the computer's own."):format(session:where()))
               or "It asks for a password.")
             or p == "apple" and ("Only Apple's sign-in is offered - turn on \u{201c}VNC viewers may "
                                  .. "control screen with password\u{201d} on the Mac.")
             or tostring(session.why)
      tell("refused: %s", said)
      session:close()
      session = nil
      connect.disabled = false
      password.text = ""
      changed = true
    end

    -- The network looked at on the window's own clock, never in a click.
    if sys.ticks() - looked > 3 * HZ then
      looked = sys.ticks()
      browse()
      changed = true
    end

    win.poll_wait_ticks = session and 1 or nil
    return changed
  end

  rows()
  win:add(side)
  win:add(list)
  win:add(form)
  win:add(header)
  win:add(address)
  win:add(port)
  win:add(password)
  win:add(control)
  win:add(cancel)
  win:add(connect)
  win:focus_on(address.text == "" and address or password)

  if AT_ONCE and fill then win:soon(go) end

  tell("the first window, %s", fill and ("for " .. tostring(fill.host)) or "empty")
  win:run()

  return done
end

--------------------------------------------------------------------------
-- **The screen's window** (the drawing's first, second and fifth).
--------------------------------------------------------------------------

local FOOT = 26
local GROUND = 0xff0d0f14

-- The keys the desktop would keep, sent instead (the drawing's Keys menu).
local CMD, CTRL, OPT = 0xffeb, 0xffe3, 0xffe9
local KEYS = {
  { "Switch applications", "\u{2318} Tab", { CMD, 0xff09 } },
  { "Spotlight", "\u{2318} Space", { CMD, 0x20 } },
  { "Quit the application", "\u{2318} Q", { CMD, 0x71 } },
  { "Mission Control", "\u{2303} \u{2191}", { CTRL, 0xff52 } },
  { "Force quit\u{2026}", "\u{2325} \u{2318} Esc", { OPT, CMD, 0xff1b }, rule = true },
  { "Lock the Mac", "\u{2303} \u{2318} Q", { CTRL, CMD, 0x71 } },
}

local function screen_size()
  local d = fs.read("/Devices/screen") or {}

  return d.width or 1920, d.height or 1080
end

local function rate(bytes)
  if bytes >= 1048576 then return ("%.1f MB/s"):format(bytes / 1048576) end
  return ("%d KB/s"):format(bytes // 1024)
end

local function screen_window(session)
  local mode = START_ACTUAL and "actual" or "fit"
  local control = session.control ~= false
  local full = false
  local win, W, H
  local scroll_x, scroll_y = 0, 0
  local whole = 2                         -- frames to draw whole, both buffers
  local owed = {}                         -- window rectangles still to draw again
  local drew_at = 0
  local stats = { at = sys.ticks(), frames = 0, got = 0, fps = 0, rate = 0 }
  local buttons, sent = 0, {}             -- the pointer's buttons, keys held
  local held = {}                         -- Shift and Caps Lock, here
  local bar_shown = false                 -- full screen's bar
  local leave = false

  -- Its controls, placed by `draw_header`.
  local seg = { items = { { text = "Fit" }, { text = "Actual size" } } }
  local switch = { text = "Control" }
  local keys_b = { text = "Keys", chevron = true }
  local end_b = { text = "Disconnect", quiet = true }
  local dots = { icon = "more" }
  local full_b = { text = "Leave full screen" }
  local again = { text = "Connect again", go = true }

  local function top() return full and 0 or L.head end
  local function bottom() return full and H or H - FOOT end

  -- One of this screen's pixels, in the window's points: what a pixel of the
  -- other screen is shown as at its actual size.
  local function pixel()
    return win and win.sharp and 100 / win.pct or 1
  end

  -- What a frame is drawn on, and its drawing ended.
  local function begin()
    return win:surface() and (win.sharp and win:canvas() or win:surface())
  end

  local function finish(s)
    if win.sharp then win:paint_canvas(s) end
  end

  -- Where the picture is in the window, and at what scale.
  local function placement()
    local cw, ch = W, bottom() - top()
    local rw, rh = session.w or 1, session.h or 1
    local one = pixel()

    if mode == "fit" then
      local scale = math.min(one, cw / rw, ch / rh)
      local dw, dh = math.max(1, math.floor(rw * scale)), math.max(1, math.floor(rh * scale))

      return (cw - dw) // 2, top() + (ch - dh) // 2, dw, dh, scale
    end

    if one ~= 1 then rw, rh = math.floor(rw * one), math.floor(rh * one) end

    scroll_x = math.max(0, math.min(scroll_x, rw - cw))
    scroll_y = math.max(0, math.min(scroll_y, rh - ch))

    return rw < cw and (cw - rw) // 2 or -scroll_x,
           top() + (rh < ch and (ch - rh) // 2 or -scroll_y), rw, rh, one
  end

  -- The picture's part inside `cx, cy, cw, ch` of the window, drawn.
  local function draw_picture(s, cx, cy, cw, ch)
    local t, b = top(), bottom()

    cy, ch = math.max(cy, t), math.min(cy + ch, b) - math.max(cy, t)
    cx, cw = math.max(cx, 0), math.min(cx + cw, W) - math.max(cx, 0)

    if cw <= 0 or ch <= 0 then return end

    s:fill(cx, cy, cw, ch, GROUND)

    if not session.pic then return end

    local x, y, dw, dh, scale = placement()

    if scale == pixel() then
      local x0, y0 = math.max(cx, x), math.max(cy, y)
      local x1, y1 = math.min(cx + cw, x + dw), math.min(cy + ch, y + dh)

      if x1 > x0 and y1 > y0 then
        s:blit(session.pic.surface, x0 - x, y0 - y, x1 - x0, y1 - y0, x0, y0)
      end
    else
      s:stretch(session.pic.surface, 0, 0, session.w, session.h, x, y, dw, dh, nil, true,
                cx, cy, cw, ch)
    end

    -- Ended: the last picture greyed, and what to do next over it.
    if session.stage == "failed" then
      s:wash(cx, cy, cw, ch, 0x99101218)
    end
  end

  local function foot_words()
    local words = {}
    local x, y, dw, dh, scale = placement()

    if session.stage == "normal" then
      words[1] = { ("%d \u{d7} %d, shown at %d%%"):format(session.w, session.h,
                                                          math.floor(scale / pixel() * 100 + 0.5)) }
      words[2] = { session.encoding or "" }
      words[3] = { ("%d frame%s a second"):format(stats.fps, stats.fps == 1 and "" or "s") }
      words[4] = { rate(stats.rate) }
    else
      words[1] = { session.why or "" }
    end

    local _ = x + y + dw + dh
    return words
  end

  local function draw_foot(s)
    local y = H - FOOT

    s:fill(0, y, W, FOOT, theme.sunken)
    s:fill(0, y, W, 1, theme.line_soft)

    local live = session.stage == "normal"
    local ty = y + (FOOT - gfx.height()) // 2
    local x = 14

    s:disc(x + 4, y + FOOT // 2, 4, live and theme.good or theme.bad, true)
    x = x + 14

    local state = live and "Connected" or "Not connected"

    s:text(x, ty, state, theme.text, nil, "label")
    x = x + gfx.measure(state, "label") + 14

    local right = control and "Control on" or "Watching only"
    local rx = W - 14 - gfx.measure(right)

    for _, w in ipairs(foot_words()) do
      local text = ui.fitted(w[1], rx - 14 - x, "ui")

      if text ~= "" then
        s:text(x, ty, text, theme.text_dim, nil, "ui")
        x = x + gfx.measure(text) + 14
      end
    end

    if live then s:text(rx, ty, right, theme.text_dim, nil, "ui") end
  end

  -- The header's controls from the right: the three, ⋮, Disconnect, Keys,
  -- Control, Fit and Actual size - as drawn, with ⋮ the guidelines add.
  local function place_controls(right_edge, y0)
    local x = right_edge
    local function at(b, w, h)
      x = x - w
      b.x, b.y, b.w, b.h = x, y0 + (L.head - 1 - h) // 2, w, h
      x = x - L.head_gap - 4
    end

    at(dots, 26, 26)
    at(end_b, pk.button_width(end_b.text), 31)
    at(keys_b, pk.button_width(keys_b.text) + 19, 31)
    at(switch, 40 + 8 + gfx.measure(switch.text), 31)
    seg.w = gfx.measure("Actual size") * 2 + 40
    at(seg, seg.w, 28)
    return x
  end

  local function draw_header(s)
    local three = (win.lights and win.lights.w) or 68
    local room = place_controls(W - L.lights_in - three - L.head_edge, 0)
    local sub = (session.name or session.host) .. " \u{b7} " .. session:where()

    if session.name == session:where() then sub = session:where() end

    pk.header(s, 0, 0, W, NAME, sub, room)
    seg.chosen = mode == "fit" and 1 or 2
    pk.segments(s, seg)
    switch.on = control
    pk.switch(s, switch)
    keys_b.disabled = not control or session.stage ~= "normal"
    pk.button(s, keys_b)
    end_b.text = session.stage == "normal" and "Disconnect" or "Close"
    pk.button(s, end_b)
    pk.iconbutton(s, dots)
  end

  -- Full screen's bar, slid down from the top edge: the same controls, and
  -- Leave full screen.
  local function draw_bar(s)
    local name = session.name or session.host
    local bw = 24 + gfx.measure(name, "label") + 12 + gfx.measure("Actual size") * 2 + 40 + 12
               + 48 + gfx.measure("Control") + 12 + pk.button_width("Keys") + 19 + 12
               + pk.button_width(full_b.text) + 12 + pk.button_width("Disconnect") + 12
    local bx, bh = (W - bw) // 2, 48

    s:fill_round(bx, -12, bw, bh + 12, theme.mix(GROUND, theme.sunken, 900), theme.radius.card)
    s:text(bx + 12, (bh - gfx.height("label")) // 2, name, theme.text, nil, "label")

    local x = bx + 12 + gfx.measure(name, "label") + 12
    local function place(b, w, h)
      b.x, b.y, b.w, b.h = x, (bh - h) // 2, w, h
      x = x + w + 8
    end

    place(seg, gfx.measure("Actual size") * 2 + 40, 28)
    seg.chosen = mode == "fit" and 1 or 2
    pk.segments(s, seg)
    place(switch, 48 + gfx.measure("Control"), 31)
    switch.on = control
    pk.switch(s, switch)
    place(keys_b, pk.button_width("Keys") + 19, 31)
    pk.button(s, keys_b)
    place(full_b, pk.button_width(full_b.text), 31)
    pk.button(s, full_b)
    place(end_b, pk.button_width("Disconnect"), 31)
    pk.button(s, end_b)
    dots.x = nil
  end

  -- What to do once it ended: a panel over the greyed picture.
  local function draw_ended(s)
    local pw, ph = 420, 128
    local px, py = (W - pw) // 2, top() + (bottom() - top() - ph) // 2

    s:fill_round(px, py, pw, ph, theme.window, theme.radius.card)
    s:frame_round(px, py, pw, ph, theme.line_soft, theme.radius.card)
    s:text(px + 22, py + 20, "The connection ended", theme.text, nil, "heading")
    s:text(px + 22, py + 22 + gfx.height("heading") + 6,
           ui.fitted(tostring(session.why or ""), pw - 44, "ui"), theme.text_dim, nil, "ui")
    again.w, again.h = pk.button_width(again.text), 31
    again.x, again.y = px + pw - 22 - again.w, py + ph - 20 - 31
    pk.button(s, again)
  end

  local function draw_all()
    local s = begin()

    if not s then return false end

    if win.sharp then W, H = win.w, win.h else W, H = s:size() end

    if not full then draw_header(s) draw_foot(s) end

    draw_picture(s, 0, top(), W, bottom() - top())

    if full and bar_shown then draw_bar(s) end
    if session.stage == "failed" then draw_ended(s) end

    finish(s)
    owed = {}
    return win:commit{ x = 0, y = 0, w = W, h = H }
  end

  -- What changed on the remote screen, drawn - and what was drawn last
  -- time, since a commit flips two surfaces and each must catch up.
  local function draw_changes()
    local s = begin()
    local x, y, dw, dh, scale = placement()
    local now = {}

    for _, d in ipairs(session.damage) do
      local wx = math.floor(x + d[1] * scale) - 1
      local wy = math.floor(y + d[2] * scale) - 1
      local ww = math.ceil(d[3] * scale) + 3
      local wh = math.ceil(d[4] * scale) + 3

      now[#now + 1] = { wx, wy, ww, wh }
    end

    session.damage = {}

    local list = {}

    for _, r in ipairs(now) do list[#list + 1] = r end
    for _, r in ipairs(owed) do list[#list + 1] = r end

    if #list == 0 then return end

    -- One rectangle round them all: the commit's damage is one.
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge

    for _, r in ipairs(list) do
      x0, y0 = math.min(x0, r[1]), math.min(y0, r[2])
      x1, y1 = math.max(x1, r[1] + r[3]), math.max(y1, r[2] + r[4])
    end

    x0, y0 = math.max(0, x0), math.max(top(), y0)
    x1, y1 = math.min(W, x1), math.min(bottom(), y1)

    if x1 <= x0 or y1 <= y0 then owed = now return end

    draw_picture(s, x0, y0, x1 - x0, y1 - y0)

    if full and bar_shown then draw_bar(s) end

    finish(s)
    win:commit{ x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
    owed = now

    local _ = dw + dh
  end

  local function open_window()
    local sw, sh = screen_size()

    if not full then sw, sh = ui.screen() end

    if full then
      W, H = sw, sh
      win = ui.window{ title = NAME, w = W, h = H, x = 0, y = 0, direct = true, fullscreen = true }
    else
      local rw, rh = session.w, session.h
      local scale = math.min(1, (sw - 120) / rw, (sh - 140 - L.head - FOOT) / rh)

      W = math.max(760, math.floor(rw * scale))
      H = L.head + math.floor(rh * scale) + FOOT

      if mode == "actual" then
        W = math.max(W, math.min(rw, sw - 40))
        H = math.max(H, math.min(L.head + rh + FOOT, sh - 60))
      end

      win = ui.window{ title = NAME, w = W, h = H, x = 60, y = 50, direct = true, header = true,
                       resizable = true, sharp = true }
    end

    if not win or not win:surface() then
      say("no window")
      return false
    end

    if win.sharp then W, H = win.w, win.h else W, H = win:surface():size() end
    wmproto.track(win.handle, true)
    whole = 2

    tell("the screen's window, %dx%d, %s%s; the picture at %d,%d", W, H, mode,
         full and ", full screen" or "", win.origin_x + select(1, placement()),
         win.origin_y + select(2, placement()))
    return true
  end

  -- A different window: full screen and back. The connection goes on.
  local function switch_full(to)
    full = to
    bar_shown = false
    win:close()
    return open_window()
  end

  local function send_keys(list)
    for i = 1, #list do session:key(true, list[i]) end
    for i = #list, 1, -1 do session:key(false, list[i]) end
    tell("keys sent: %d", #list)
  end

  local function keys_menu(x, y)
    local items = {}

    for _, k in ipairs(KEYS) do
      if k.rule then items[#items + 1] = { separator = true } end

      items[#items + 1] = { text = k[1], hint = k[2], on_choose = function() send_keys(k[3]) end }
    end

    win:open_menu(win.origin_x + x, win.origin_y + y, items)
  end

  local reconnect

  local function dots_menu()
    local live = session.stage == "normal"
    local items = {
      { heading = true, text = "View" },
      { text = "Fit", tick = mode == "fit", on_choose = function() mode = "fit" whole = 2 end },
      { text = "Actual size", tick = mode == "actual",
        on_choose = function() mode = "actual" whole = 2 end },
      { text = full and "Leave Full Screen" or "Full Screen",
        on_choose = function() leave = "full" end },
      { heading = true, text = "Screen" },
      { text = "Control", tick = control, on_choose = function() control = not control whole = 2 end },
    }

    for _, k in ipairs(KEYS) do
      items[#items + 1] = { text = "Send " .. k[1], hint = k[2], disabled = not (live and control),
                            on_choose = function() send_keys(k[3]) end }
    end

    items[#items + 1] = { heading = true, text = "Connection" }
    items[#items + 1] = live and { text = "Disconnect", on_choose = function() leave = "close" end }
                        or { text = "Connect Again", on_choose = function() reconnect() end }
    items[#items + 1] = { text = "New Connection\u{2026}", on_choose = function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/screens.lua", wait = false })
    end }
    items[#items + 1] = ui.shortcuts_foot()

    win:open_app_menu(dots, items)
  end

  reconnect = function()
    local fresh = Session.new(session.host, session.port, session.password)

    fresh.control = control
    session:close()
    session = fresh
    whole = 2
    draw_all()

    -- The wait on the pass after this one, so "Not connected" has drawn.
    win:soon(function() session:connect() end)
  end

  -- What the other computer copied, on this one's clipboard. The window
  -- manager takes it only while this window has the keyboard.
  local function take_copied()
    local text = session.copied

    session.copied = nil

    if text and text ~= "" and control then
      local _, serial = wmproto.copy_kinds{ text = text }

      session.shared = serial
      tell("copied there: %d bytes", #text)
    end
  end

  -- This computer's text, sent ahead of the keys that paste it there.
  local function give_copied()
    local holds = wmproto.clip_kinds()

    if not holds or not (holds.sizes or {}).text or holds.serial == session.shared then return end

    local text = wmproto.paste()

    if text and text ~= "" then
      session.shared = holds.serial
      session:send(rfb.client_cut(text))
      tell("sent the clipboard: %d bytes", #text)
    end
  end

  -- The window's point as the remote screen's, or nil off the picture.
  local function remote_at(px, py)
    local x, y, dw, dh, scale = placement()

    if px < x or py < y or px >= x + dw or py >= y + dh or py < top() or py >= bottom() then
      return nil
    end

    return math.floor((px - x) / scale), math.floor((py - y) / scale)
  end

  local BUTTON = { left = 1, middle = 2, right = 4 }

  local function header_press(ev)
    local x, y = ev.x, ev.y

    if pk.inside(seg, x, y) then
      local i = pk.segment_at(seg, x, y)

      if i then mode = i == 1 and "fit" or "actual" whole = 2 end
      return true
    end

    if pk.inside(switch, x, y) then
      control = not control
      whole = 2
      return true
    end

    if pk.inside(keys_b, x, y) and not keys_b.disabled then
      keys_menu(keys_b.x, keys_b.y + keys_b.h + 4)
      return true
    end

    if pk.inside(end_b, x, y) then
      pk.hold(end_b, function() leave = "close" end)
      whole = 2
      return true
    end

    if full and pk.inside(full_b, x, y) then
      pk.hold(full_b, function() leave = "full" end)
      return true
    end

    if dots.x and pk.inside(dots, x, y) then
      dots_menu()
      return true
    end

    return false
  end

  if not open_window() then return end

  draw_all()

  while win.running and not (leave == "close") do
    session:pump()
    if session.copied then take_copied() end

    if leave == "full" then
      leave = false
      if not switch_full(not full) then break end
      draw_all()
    end

    -- Each second: frames read and bytes arrived, for the foot.
    local t = sys.ticks()

    if t - stats.at >= HZ then
      local fps, got = session.frames - stats.frames, session.got - stats.got
      local changed = fps ~= stats.fps or got ~= stats.rate

      stats.fps, stats.rate = fps, (got * HZ) // (t - stats.at)
      stats.frames, stats.got, stats.at = session.frames, session.got, t

      if changed and not full then
        local s = begin()

        draw_foot(s)
        finish(s)
        win:commit{ x = 0, y = H - FOOT, w = W, h = FOOT }
        whole = math.max(whole, 1)
      end

      if TELL and session.stage == "normal" then
        tell("meter fps=%d rate=%d frames=%d", stats.fps, stats.rate, session.frames)
      end
    end

    if session.resized then
      session.resized = false
      whole = 2
    end

    if session.stage == "failed" and not session.said_ended then
      session.said_ended = true
      whole = 2
    end

    if whole > 0 then
      whole = whole - 1
      draw_all()
      session.damage = {}
      drew_at = sys.ticks()
    elseif #session.damage > 0 or #owed > 0 then
      if sys.ticks() - drew_at >= HZ // 60 then
        draw_changes()
        drew_at = sys.ticks()
      end
    end

    local busy = session.stage == "normal" or session.stage == "handshake"
    local reply = wmproto.poll(win.handle, busy and 1 or 25)

    if not reply then break end

    for _, ev in ipairs(reply.events or {}) do
      if win:direct_event(ev) then
        -- a menu's own
      elseif ev.type == "close" then
        leave = "close"
      elseif ev.type == "resize" then
        whole = 2
      elseif ev.type == "mouse" and not ev.menu then
        local x, y = ev.x or 0, ev.y or 0

        if ev.action == "release" and pk.holding() then
          pk.release(x, y)
          whole = 2
        elseif session.stage == "failed" and ev.action == "press" and pk.inside(again, x, y) then
          reconnect()
        elseif ev.action == "press" and ((not full and y < L.head) or (full and bar_shown and y < 48))
               and header_press(ev) then
          -- one of the header's
        elseif ev.action == "press" and not full and y < L.head then
          win:take_hold(x, y)
        else
          -- Full screen's bar: down while the pointer rests at the top edge.
          if full then
            local want = y < 4 or (bar_shown and y < 56)

            if want ~= bar_shown then bar_shown = want whole = 2 end
          end

          -- At actual size, the picture follows the pointer near its edges.
          if mode == "actual" then
            local margin, step = 24, 32
            local before_x, before_y = scroll_x, scroll_y

            if x < margin then scroll_x = scroll_x - step end
            if x > W - margin then scroll_x = scroll_x + step end
            if y < top() + margin and y >= top() then scroll_y = scroll_y - step end
            if y > bottom() - margin and y < bottom() then scroll_y = scroll_y + step end

            placement()
            if scroll_x ~= before_x or scroll_y ~= before_y then whole = 2 end
          end

          local rx, ry = remote_at(x, y)

          if control and rx then
            local b = BUTTON[ev.button or "left"] or 1

            if ev.action == "press" then buttons = buttons | b
            elseif ev.action == "release" then buttons = buttons & ~b end

            session:pointer(buttons, rx, ry)

            if ev.action == "press" then tell("press at %d,%d", rx, ry) end
          end
        end
      elseif ev.type == "wheel" and control then
        local rx, ry = remote_at(ev.x or 0, ev.y or 0)

        if rx then
          local notch = (ev.n or 0) > 0 and 8 or 16

          for _ = 1, math.abs(ev.n or 0) do
            session:pointer(buttons | notch, rx, ry)
            session:pointer(buttons, rx, ry)
          end
        end
      elseif ev.type == "rawkey" and ev.code then
        local mod = rfb.modifier_of_key(ev.code)

        if mod == "shift" then held.shift = ev.down end
        if mod == "ctrl" or mod == "super" then held[mod] = ev.down end
        if mod == "caps" and ev.down then held.caps = not held.caps end

        if control and session.stage == "normal" then
          local keysyms = ev.down and rfb.keysyms_of_event(ev, held) or { sent[ev.code] }
          local keysym = table.remove(keysyms)

          -- An accent typed before a letter that does not take it.
          for _, k in ipairs(keysyms) do session:key(true, k) session:key(false, k) end

          if ev.down and (held.ctrl or held.super) and (keysym == 0x76 or keysym == 0x56) then
            give_copied()
          end

          if keysym then
            session:key(ev.down, keysym)
            sent[ev.code] = ev.down and keysym or nil
            tell("key %d %s as %x", ev.code, ev.down and "down" or "up", keysym)
          end
        end
      end
    end
  end

  -- Keys still held there, let go: a window closed with Shift down must not
  -- leave it down on the other computer.
  for _, keysym in pairs(sent) do session:key(false, keysym) end

  session:flush()
  say("disconnected from %s", session:where())
  session:close()
  if win.running then win:close() end
end

--------------------------------------------------------------------------
-- Put together.
--------------------------------------------------------------------------

local fill = nil

if HANDED then
  local host, port = split_address(HANDED)

  if host then fill = { host = host, port = port or 5900 } end
end

local session = first_window(fill)

if session then
  remember(session)
  screen_window(session)
end
