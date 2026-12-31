-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network profile processes audio services login update
-- telnetd: this machine's command line, over the network.
--
--   telnetd            on port 23
--   telnetd 2323       on that one
--
-- From the Mac: `nc <address> 23`, Homebrew's `telnet`, or
-- `tools/kosmos_telnet.py` for what is run from a script.
--
-- **So the Mac can run commands on the M700** (`roadmap.md`, remote; Diego,
-- 29 September: "Can we just implement a Telnet server and client?") - a
-- log, a profile, `diagnose`, without a stick carried back and forth.
--
-- **A Terminal whose window is a TCP connection.** A program run here is
-- handed this process as its `/Devices/console`, exactly as the Terminal
-- hands itself: what it writes goes down the connection, and a line typed at
-- the other end is what its `read` gets. No program can tell, which is the
-- design rather than a trick - a name resolves to a capability, and "the
-- console" is whatever it was handed.
--
-- **Telnet as far as a line needs.** The client echoes and sends a line at a
-- time, which is what it does when a server negotiates nothing, and this
-- negotiates nothing: every option offered is refused, so the conversation
-- stays plain text, a line in and lines out. Control-C arrives as a byte or
-- as Telnet's interrupt, and is what `interrupted()` answers.
--
-- **The machine's password, when it has one** (`docs/login.md` L5): a
-- connection is asked `Password:` before anything else, with the client's
-- echo turned off for that one line (Telnet's `WILL ECHO`), and the keyring
-- checks it on its `login` door, counting wrong tries per address apart
-- from the keyboard's. Three wrong close the connection. The check is made
-- on a thread of the Crypto Kit's (`secret:send_later`), so only the
-- connection that asked waits for Argon2id; every other session goes on.
-- **On a machine with no password** it serves only if the boot line
-- started it (`opt/kosmos/telnetd`, D4) - whoever wrote that line chose it
-- - and says so to each connection; started from the Servers window or at
-- start, it refuses until a password is set in Preferences' Lock page.
-- Who may connect is the firewall's to say (`docs/firewall.md`). Ended with
-- `kill`.
-- It does not ask the console for Control-C, which on the M700 would be
-- the keyboard controller asked ten times a second (`testing.md` 18.287).
--
-- **And a file back, as text**: `get <path>` prints it in base64 between a
-- `BEGIN` and an `END` line. Telnet is text - a byte of 255 means something
-- to it - and one port serving both is simpler than a second server beside
-- this one. `kosmos_telnet.py get` undoes it; `put` is the other way.

local remoteshell = use("/Kosmos/Libraries/remoteshell.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local compress = use("/Kosmos/Kits/compress")   -- base64, for `get` and `put`
local files = use("/Kosmos/Libraries/files.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local words = {}

for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

local port = tonumber(words[1]) or 23
local crypto = use("/Kosmos/Kits/crypto")

--
-- **Asked of the keyring** (`lockproto.h`): how the machine stands, on the
-- `login` door init hands this program alone (`login_grant`). No door - a
-- telnetd started by something that was not handed it - is a machine whose
-- password cannot be checked, which is served only as one with none is.
--
local OP_STATE, OP_CHECK = 1, 8
local ERR_NO_PASSWORD, ERR_WAIT, ERR_BUSY, ERR_WRONG = 3, 5, 6, 11
local TRIES = 3                     -- wrong ones before the connection closes

-- Started by the boot line, on its port: the one way a machine with no
-- password serves a shell, as `vncd`'s `LENT_BY_BOOT` is for the screen.
local BY_BOOT = tonumber(sys.boot("opt/kosmos/telnetd") or "") == port

local function has_password()
  if not login_door then return false end

  local r = crypto.secret():send(login_door, OP_STATE)

  return type(r) == "table" and r.state ~= 0
end

if not has_password() and not BY_BOOT then
  print("telnetd: this machine has no password - set one in Preferences' "
        .. "Lock page first; a shell for anyone on the network is not served")
  return
end

--
-- **What every program that serves the network begins with**, from
-- `netprogram.lua`: a card, the port listened on - **waiting for an
-- address rather than leaving** (`testing.md` 18.352), since a stick and a
-- network boot both start this before DHCP has answered - its folder in
-- `/Temporary` for the Servers window, a name in `/Running` for that
-- window's Disconnect, and only this machine's own subnet let in.
--
local net = use("/Kosmos/Libraries/netprogram.lua").open{
  name = "telnetd", port = port, wait = true, named = true,
}

if not net then return end

-- The address is DHCP's, and may change; asked again whenever somebody
-- connects.
print(("telnetd: on port %d, at %s"):format(port, net:address()))

--------------------------------------------------------------------------
-- The sessions: one connection each, and each its own console.
--------------------------------------------------------------------------

local IAC, SB, SE = 255, 250, 240
local WILL, WONT, DO, DONT = 251, 252, 253, 254
local ECHO = 1                      -- Telnet's echo option (RFC 857)
local IP = 244                      -- Telnet's "interrupt process"

local PROMPT = "kosmos> "

local sessions = {}

--------------------------------------------------------------------------
-- What the Servers window reads (`user/bin/apps/servers.lua`): the state and
-- the sessions under `/Temporary/telnetd`, and its last lines - written when
-- they change, since this does not know a window is watching. The same
-- arrangement `httpd` has with it, and the same library keeps it.
--------------------------------------------------------------------------

local function publish()
  local list = {}

  for _, s in ipairs(sessions) do
    list[#list + 1] = { from = ipv4.text(s.from), cwd = s.sh.cwd,
                        running = s.sh.running_name }
  end

  net:publish{ sessions = list }
end

local function send(s, text)
  -- A console's lines end in a newline; a Telnet line ends in both.
  s.out = s.out .. text:gsub("\r?\n", "\r\n")
end

local function prompt(s)
  s.sh:prompt()
end

--
-- Bytes from the connection: Telnet's commands taken out - every option
-- refused, an interrupt noted - and what is left gathered into lines.
--
-- **A command can arrive in two reads.** IAC at the end of one and its
-- verb, or a verb and its option, at the start of the next: what is cut
-- off is kept in `s.carry` and read again in front of what comes after.
-- Before 0.11.508 the IAC was taken alone and the verb and option bytes
-- were typed into the line as characters.
--
-- **Plain bytes are taken as a run**, one slice appended per run rather
-- than one string made per byte, so a pasted line costs its length and
-- not its length squared.
--
local SPECIAL = "[%z\3\10\13\255]"

-- What somebody who has not signed in may send ahead: bytes with no end of
-- line, and lines.
local STRANGER_BYTES, STRANGER_LINES = 4096, 64

local function take(s, bytes)
  if s.carry then
    bytes, s.carry = s.carry .. bytes, nil
  end

  local i = 1

  while i <= #bytes do
    local b = bytes:byte(i)

    if s.iac == "sub" then
      if b == IAC then
        local next_ = bytes:byte(i + 1)

        if next_ == nil then
          s.carry = "\255"
          return
        elseif next_ == SE then
          s.iac = nil
        end

        i = i + 1
      end
    elseif b == IAC then
      local command, option = bytes:byte(i + 1), bytes:byte(i + 2)
      local needs_option = command == DO or command == DONT
                           or command == WILL or command == WONT

      if command == nil or (needs_option and option == nil) then
        s.carry = bytes:sub(i)
        return
      end

      if command == IAC then
        s.partial = s.partial .. "\255"
        i = i + 1
      elseif command == DO or command == DONT then
        -- The client agreeing that this side echoes - while a password is
        -- asked, which is when this offered it - is not refused: refusing
        -- would take the offer back and the password would show.
        if command == DO and not (option == ECHO and s.asking) then
          s.out = s.out .. string.char(IAC, WONT, option)
        end
        i = i + 2
      elseif command == WILL or command == WONT then
        if command == WILL then
          s.out = s.out .. string.char(IAC, DONT, option)
        end
        i = i + 2
      elseif command == SB then
        s.iac = "sub"
        i = i + 1
      else
        if command == IP then s.sh:interrupt() end
        i = i + 1
      end
    elseif b == 3 then
      s.sh:interrupt()
    elseif b == 10 or b == 13 then
      -- CR LF, CR NUL or LF: one end of line, however it came.
      if not (b == 10 and s.last == 13) then
        s.lines[#s.lines + 1] = s.partial
        s.partial = ""
      end
    elseif b ~= 0 then
      -- A run of plain bytes, up to the next one with a meaning.
      local stop = (bytes:find(SPECIAL, i) or (#bytes + 1)) - 1
      s.partial = s.partial .. bytes:sub(i, stop)
      i = stop
      b = bytes:byte(i)
    end

    s.last = b
    i = i + 1
  end
end

--------------------------------------------------------------------------
-- A file, as base64 - `get`. The encoding is the Compression Kit's, in C,
-- since 5 October 2026; this was a loop over bytes in Lua, a second copy
-- of the one Cafesa3D had in the 3D Kit.
--------------------------------------------------------------------------

-- A window of the file: a line is 57 bytes, and three to a group, so no
-- window but the last ends in padding.
local WINDOW = 57 * 1024

-- One, kept: a region is not given back, so one a `get` would be a leak.
local window = nil

local function get(s, path)
  local attrs = fs.getattr(path)

  if not attrs or attrs.kind == "directory" or math.type(attrs.size) ~= "integer" then
    send(s, "get: " .. path .. ": not a file\n")
    return
  end

  window = window or sys.memory(WINDOW // 4096 + 1)

  local region = window

  if not region then
    send(s, "get: no room to read " .. path .. "\n")
    return
  end

  send(s, ("BEGIN %d %s\n"):format(attrs.size, path))

  s.sending = { path = path, size = attrs.size, done = 0 }
end

-- The next window of the file a `get` is sending, once the last has gone.
local function send_more(s)
  local file = s.sending

  if file.done >= file.size then
    s.sending = nil
    send(s, "END\n")
    prompt(s)
    return
  end

  local want = math.min(WINDOW, file.size - file.done)

  if fs.read_into(file.path, window, file.done, want) ~= want then
    s.sending = nil
    send(s, "get: stopped after " .. file.done .. " bytes\n")
    prompt(s)
    return
  end

  local text = compress.base64(sys.region_read(window, 0, want))

  s.out = s.out .. text:gsub(("."):rep(76), "%0\r\n")
  if #text % 76 ~= 0 then s.out = s.out .. "\r\n" end
  file.done = file.done + want
end

--------------------------------------------------------------------------
-- A file sent here, as base64 - `put`, `get`'s mirror.
--
-- `put <path> <size>`, then the file in base64 a line at a time, then a line
-- saying `END`: so a Lua application written on the Mac lands in `/Home/Apps`
-- and runs (`roadmap.md`, remote; Diego: "We could also even write Lua apps
-- in the Mac and push them to the m700"). The folders on the way are made.
-- Written whole, from a region, as a file is written here - one the file's
-- size, made for it and given back after (`regions.write_string`). It was
-- one kept and grown when a larger file came, on the belief that a region
-- is not given back, and each one it grew past was never given back.
--------------------------------------------------------------------------

local function put_done(s)
  local p = s.receiving

  s.receiving = nil

  -- Refused rather than raised: a line that is not base64 says where.
  local decoded, bytes = pcall(compress.unbase64, table.concat(p.parts))

  if not decoded then
    send(s, "put: " .. p.path .. ": " .. tostring(bytes) .. "\n")
    return
  end

  if #bytes ~= p.size then
    send(s, ("put: %s: %d bytes arrived of %d; not written\n"):format(p.path, #bytes, p.size))
    return
  end

  files.make_folder(files.parent(p.path))

  local wrote, why = regions.write_string(p.path, bytes)

  if wrote then
    send(s, ("put: %s, %d bytes\n"):format(p.path, #bytes))
  else
    send(s, "put: " .. p.path .. ": " .. tostring(why) .. "\n")
  end
end

--------------------------------------------------------------------------
-- What a line typed reaches: the session's own words and programs are
-- `remoteshell.lua`'s; `get` and `put` are this server's, since a file
-- carried as base64 is Telnet's way and not SSH's.
--------------------------------------------------------------------------

local WORDS = {}

function WORDS.get(sh, rest)
  get(sh.owner, files.abs(files.words(rest)[1], sh.cwd))
  if not sh.owner.sending then sh:prompt() end
end

function WORDS.put(sh, rest)
  local s = sh.owner
  local said = files.words(rest)
  local where, size = said[1], tonumber(said[2] or "")

  if #said ~= 2 or not size or size ~= math.floor(size) or size < 0 then
    send(s, "put: put <path> <size>, then the file in base64, then END\n")
    return sh:prompt()
  end

  -- **What fits, from the machine** and not a number compiled in: while
  -- it arrives a put holds its lines, their concatenation and the bytes
  -- decoded - about 3.3 times the file - so a file is taken when four
  -- times it is free. It was 64 MB, and dEQP-VK on `anv` is 80
  -- (`testing.md` 18.934).
  local room = ((sys.info() or {}).pages_free or 65536) * 4096 // 4

  if size > room then
    send(s, ("put: %d bytes is more than this machine has room to take (%d)\n")
              :format(size, room))
    return sh:prompt()
  end

  -- The lines that follow are the file's, until END.
  s.receiving = { path = files.abs(where, sh.cwd), size = tonumber(size), parts = {} }
end

local function launch(s, text)
  s.sh:run(text)
  publish()
end

-- `Password:`, with the client's echo turned off for its one line.
local function ask(s)
  print(("telnetd: %s asked for the password"):format(ipv4.text(s.from)))
  s.asking = true
  s.out = s.out .. string.char(IAC, WILL, ECHO) .. "Password: "
end

-- Checks a closed connection left behind, collected as they finish: the
-- kit keeps each until its answer is read.
local orphans = {}

-- Somebody may use the machine: said to whoever is at it, once a session, as
-- a banner. The Deskbar's status icon stays while they are connected.
local function welcome(s)
  net:signed_in(s.conn)
  net:tell_connected(s.from, "Command line opened from " .. ipv4.text(s.from),
                     "by Telnet - it can run programs on this machine")
  launch(s, "neofetch")
end

local function open(conn, from)
  local s = { conn = conn, from = from, out = "", partial = "", lines = {}, tries = 0 }

  s.sh = remoteshell.new{
    send = function(text) send(s, text) end,
    prompt = PROMPT,
    words = WORDS,
    ran = function(name, line)
      net:note(ipv4.text(from) .. "  " .. line)
      publish()
    end,
  }

  if not s.sh then
    conn:write("telnetd: no endpoint for a console\r\n")
    conn:close()
    return
  end

  s.sh.owner = s

  sessions[#sessions + 1] = s
  net:note(ipv4.text(from) .. "  connected")
  publish()

  -- A machine with a password asks for it first; one with none serves
  -- only because the boot line said to, and says what that means.
  if has_password() then
    ask(s)
    return
  end

  if not BY_BOOT then
    send(s, "This machine has no password, and this command line was not "
            .. "started by its boot line: set a password in Preferences' Lock page.\n")
    s.leaving = true
    return
  end

  send(s, "This machine has no password: anyone on this network has this shell.\n")

  -- What machine this is, as a Terminal starts; the prompt comes when it ends.
  welcome(s)
end

-- The line typed at `Password:`, to the keyring - on the kit's thread, so
-- this loop goes on serving every other session while the hash runs. The
-- line was a Lua string, as every line here is; it is handed over and
-- dropped (`docs/login.md`, *One place where Lua does hold the password*).
local function check(s, line)
  s.out = s.out .. string.char(IAC, WONT, ECHO) .. "\r\n"

  local secret = crypto.secret()

  if not secret:add(line) then
    send(s, "That is longer than any password here.\n")
    s.tries = s.tries + 1
    if s.tries >= TRIES then s.leaving = true else ask(s) end
    return
  end

  -- The keyring counts tries by address, as the number four bytes make
  -- (`lockproto.h`, `from`); `s.from` is the bytes the stack carries.
  local from = #s.from == 4 and string.unpack(">I4", s.from) or 0
  local call, why = secret:send_later(login_door, OP_CHECK, { from = from })

  if not call then
    send(s, "The password could not be checked: " .. tostring(why) .. "\n")
    s.leaving = true
    return
  end

  s.call = call
  print(("telnetd: %s: the password with the keyring"):format(ipv4.text(s.from)))
end

-- The keyring's answer to a connection's password, once it has one.
local function checked(s)
  local r = s.call:result()

  if r == nil then return end

  s.call = nil

  if type(r) ~= "table" then
    send(s, "The keyring did not answer.\n")
    s.leaving = true
  elseif r.error == 0 then
    s.asking = false
    print(("telnetd: %s signed in"):format(ipv4.text(s.from)))
    net:note(ipv4.text(s.from) .. "  signed in")
    welcome(s)
  elseif r.error == ERR_WRONG then
    s.tries = s.tries + 1
    print(("telnetd: %s: a wrong password, %d"):format(ipv4.text(s.from), s.tries))
    if s.tries >= TRIES or r.wait > 0 then
      send(s, "Wrong password. Too many tries; the connection is closed.\n")
      s.leaving = true
    else
      send(s, "Wrong password.\n")
      ask(s)
    end
  elseif r.error == ERR_WAIT then
    print(("telnetd: %s: asked to wait %d s"):format(ipv4.text(s.from), r.wait))
    send(s, ("Too many wrong tries from here; try again in %d seconds.\n"):format(r.wait))
    s.leaving = true
  elseif r.error == ERR_BUSY then
    send(s, "The keyring is checking another password; type it again.\n")
    ask(s)
  elseif r.error == ERR_NO_PASSWORD then
    -- The password was removed while this was asked: as a machine with none.
    s.asking = false
    if BY_BOOT then
      welcome(s)
    else
      send(s, "This machine has no password any more; set one first.\n")
      s.leaving = true
    end
  else
    send(s, ("The password could not be checked (%d).\n"):format(r.error))
    s.leaving = true
  end
end

local function close(at)
  local s = sessions[at]

  if s.call then orphans[#orphans + 1] = s.call end
  s.conn:close()
  s.sh:close()
  table.remove(sessions, at)
  net:note(ipv4.text(s.from) .. "  gone")
  publish()
end

-- A Disconnect from the Servers window: that address's sessions told, and
-- ended once what they were told has gone.
local function disconnect(from)
  local ended = 0

  for _, s in ipairs(sessions) do
    if ipv4.text(s.from) == from then
      s.out = s.out .. "\r\ndisconnected from this machine\r\n"
      s.leaving = true
      ended = ended + 1
    end
  end

  return ended
end

--------------------------------------------------------------------------
-- The loop: connections, consoles and children, in one process.
--------------------------------------------------------------------------

while true do
  local reading, writing, running = {}, {}, false

  for _, s in ipairs(sessions) do
    reading[#reading + 1] = s.conn

    if #s.out > 0 then writing[#writing + 1] = s.conn end
    if s.sh.child or s.call then running = true end
  end

  -- A closed connection's check, collected when the keyring answers it.
  for i = #orphans, 1, -1 do
    if orphans[i]:result() ~= nil then table.remove(orphans, i) end
  end
  if #orphans > 0 then running = true end

  -- A child's output arrives on its console, which the network cannot wake
  -- this for: a tick while one runs, a tenth of a second otherwise.
  local ready, arrived, lost = net:poll(reading, writing, running and 1 or 25)

  if not ready then
    print("telnetd: poll: " .. tostring(arrived))
    break
  end

  -- The network stack started again, knowing none of these connections:
  -- each session ended, and the listener is already listening again.
  if lost then
    for at = #sessions, 1, -1 do close(at) end
  end

  -- Somebody new, from this network; anybody else was turned away.
  if arrived then
    local conn, from = net:accept(1)

    if conn then open(conn, from) end
  end

  for at = #sessions, 1, -1 do
    local s = sessions[at]
    local piece = s.conn:read()

    while piece do
      take(s, piece)

      if (s.asking or s.call)
         and (#s.partial > STRANGER_BYTES or #s.lines > STRANGER_LINES) then
        s.flooding = true
        break
      end

      piece = s.conn:read()
    end

    s.sh:serve()

    -- A file coming in takes every line until its END, in one pass over
    -- what has arrived. It took them one `table.remove(s.lines, 1)` at a
    -- time, which moves every line behind the first: a 58 MB file is a
    -- million lines of base64, and arriving faster than they were taken they
    -- piled up until each took longer than the last - and this loop, which
    -- is every session's and the listener's, stopped answering anybody
    -- (`testing.md` 18.933). What follows END is kept for what comes next.
    if s.receiving and #s.lines > 0 then
      local lines, parts = s.lines, s.receiving.parts
      local rest = {}

      s.lines = rest

      for k = 1, #lines do
        local line = lines[k]

        if not s.receiving then
          rest[#rest + 1] = line
        elseif line == "END" then
          put_done(s)
          prompt(s)
        else
          parts[#parts + 1] = line
        end
      end
    end

    -- The password: its answer, or the line that is it. Nothing else is
    -- read from a connection until it is right.
    if s.call then
      checked(s)
    elseif s.asking and not s.leaving and #s.lines > 0 then
      check(s, table.remove(s.lines, 1))
    end

    -- A line for a program that asked, or for this session to run.
    if s.asking or s.call then
      -- still asking
    elseif s.receiving or s.sending then
      -- a file still on its way
    else
      -- The rest are the shell's: for its program, or to run - one line,
      -- and only when it takes it now. A line handed while a program runs
      -- and reads nothing would wait in the shell's queue, past a `put`
      -- that should have taken it as the file's (`testing.md` 18.1077).
      if #s.lines > 0 and not s.sh.leaving and #s.sh.lines == 0
         and (s.sh.reader or not s.sh.child) then
        s.sh:typed(table.remove(s.lines, 1))
      end
      local was = s.sh.child
      s.sh:step()
      if s.sh.child ~= was then publish() end
      if s.sh.leaving then s.leaving = true end
    end

    if s.sending and #s.out == 0 then send_more(s) end

    while #s.out > 0 do
      local wrote = s.conn:write(s.out)

      if not wrote or wrote == 0 then break end

      s.out = s.out:sub(wrote + 1)
    end

    if s.conn:closed() or s.flooding or net:late(s.conn)
       or (s.leaving and #s.out == 0 and not s.sending) then
      close(at)
    end
  end

  -- A request from the Servers window: end an address's sessions.
  if net:disconnects(disconnect) then break end

  -- Whichever child ended, the session it was running in has a prompt.
  local id, code = sys.wait(true)

  while id do
    for _, s in ipairs(sessions) do
      if s.sh:finished(id, code) then publish() end
    end

    id, code = sys.wait(true)
  end

end

for at = #sessions, 1, -1 do close(at) end
