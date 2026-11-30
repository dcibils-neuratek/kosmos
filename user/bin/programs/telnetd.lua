-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network profile processes audio services login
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
-- A connection from outside this machine's own subnet is closed
-- unanswered, and nothing beyond the router can make one. Ended with
-- `kill`.
-- It does not ask the console for Control-C, which on the M700 would be
-- the keyboard controller asked ten times a second (`testing.md` 18.287).
--
-- **And a file back, as text**: `get <path>` prints it in base64 between a
-- `BEGIN` and an `END` line. Telnet is text - a byte of 255 means something
-- to it - and one port serving both is simpler than a second server beside
-- this one. `kosmos_telnet.py get` undoes it; `put` is the other way.

local con = use("/Kosmos/Kits/console")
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
  name = "telnetd", port = port, wait = true, named = true, neighbours = true,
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
    list[#list + 1] = { from = ipv4.text(s.from), cwd = s.cwd,
                        running = s.running_name }
  end

  net:publish{ sessions = list }
end

local function send(s, text)
  -- A console's lines end in a newline; a Telnet line ends in both.
  s.out = s.out .. text:gsub("\r?\n", "\r\n")
end

local function prompt(s)
  send(s, PROMPT)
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
        if command == IP then s.interrupts = s.interrupts + 1 end
        i = i + 1
      end
    elseif b == 3 then
      s.interrupts = s.interrupts + 1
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

  local done = 0

  while done < attrs.size do
    local want = math.min(WINDOW, attrs.size - done)
    local got = fs.read_into(path, region, done, want)

    if got ~= want then
      send(s, "get: stopped after " .. done .. " bytes\n")
      return
    end

    local text = compress.base64(sys.region_read(region, 0, want))

    for at = 1, #text, 76 do
      s.out = s.out .. text:sub(at, at + 75) .. "\r\n"
    end

    done = done + want
  end

  send(s, "END\n")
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
-- A line typed: a word this process answers, or a program.
--------------------------------------------------------------------------

-- A path typed in a session is from where that session is, made whole by
-- `files.abs` - which walks `.` and `..` as this once did for itself.
local function launch(s, text)
  -- The first word, quoted when it has a space, and the rest exactly as
  -- typed for the program to read the same way (`files.words`).
  local first, rest = files.words(text, 1)
  local name = first[1]

  if not name then return prompt(s) end

  if name == "exit" or name == "logout" then
    send(s, "bye\n")
    s.leaving = true
    return
  end

  if name == "cd" then
    local target = files.abs(files.words(rest)[1], s.cwd)

    if fs.list(target) then
      s.cwd = target
    else
      send(s, "cd: " .. target .. ": not a folder\n")
    end

    return prompt(s)
  end

  if name == "pwd" then
    send(s, s.cwd .. "\n")
    return prompt(s)
  end

  if name == "help" then
    local out = {}

    for _, dir in ipairs({ "/Kosmos/Programs", "/Kosmos/Apps" }) do
      for _, f in ipairs(fs.list(dir) or {}) do
        out[#out + 1] = f:gsub("%.lua$", "")
      end
    end

    send(s, "this session's own: cd pwd get put help exit\n"
            .. "programs, and applications to `open`:\n  "
            .. table.concat(out, "  ") .. "\n")
    return prompt(s)
  end

  if name == "get" then
    get(s, files.abs(files.words(rest)[1], s.cwd))
    return prompt(s)
  end

  if name == "put" then
    local said = files.words(rest)
    local where, size = said[1], tonumber(said[2] or "")

    if #said ~= 2 or not size or size ~= math.floor(size) or size < 0 then
      send(s, "put: put <path> <size>, then the file in base64, then END\n")
      return prompt(s)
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
      return prompt(s)
    end

    -- The lines that follow are the file's, until END.
    s.receiving = { path = files.abs(where, s.cwd), size = tonumber(size), parts = {} }
    return
  end

  local path

  if name:match("%.lua$") or name:find("/", 1, true) then
    path = files.abs(name, s.cwd)
  else
    local page

    path, page = fs.program(name)

    -- A retired window's name: System Monitor on its page (`ns.program`).
    if page then rest = page .. ((rest and rest ~= "") and (" " .. rest) or "") end
  end

  if not path or not fs.getattr(path) then
    send(s, name .. ": no such program\n")
    return prompt(s)
  end

  -- Handed this session as its console, detached, as the Terminal does;
  -- its output arrives as `write`s, and its end through `sys.wait`.
  local ok, err, id = run(path, rest, true,
                          { ["/Devices/console"] = { cap = s.ep, proto = "console" } },
                          s.cwd)

  if ok then
    s.child = id
    s.running_name = name
    net:note(ipv4.text(s.from) .. "  " .. text:match("^%s*(.-)%s*$"))
    publish()
  else
    send(s, name .. ": " .. tostring(err) .. "\n")
    prompt(s)
  end
end

--------------------------------------------------------------------------
-- The console protocol, answered for each session's programs.
--------------------------------------------------------------------------

local function serve_console(s)
  while true do
    local bytes, who = sys.receive_raw(s.ep, true)

    if not bytes then return end

    local req = con.decode_request(bytes)
    local reply

    if not req then
      reply = { error = con.ERR_BAD_OP }
    elseif req.op == con.WRITE then
      send(s, req.text)
      reply = {}
    elseif req.op == con.READ then
      -- A line typed while the program runs is its; none yet, and the reply
      -- waits for one rather than saying there is nothing.
      if #s.lines > 0 then
        reply = { line = table.remove(s.lines, 1) }
      else
        s.reader = who
      end
    elseif req.op == con.POLL then
      reply = { seen = s.interrupts > 0 and 1 or 0 }
      s.interrupts = 0
    elseif req.op == con.KEYS then
      reply = {}
    else
      reply = { error = con.ERR_BAD_OP }
    end

    if reply then
      pcall(sys.reply_raw, who, con.encode_reply(reply))
    end
  end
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

local function open(conn, from)
  local s = { conn = conn, from = from, ep = sys.endpoint(), cwd = "/Home",
              out = "", partial = "", lines = {}, interrupts = 0, tries = 0 }

  if not s.ep then
    conn:write("telnetd: no endpoint for a console\r\n")
    conn:close()
    return
  end

  sessions[#sessions + 1] = s
  net:note(ipv4.text(from) .. "  connected")
  publish()

  -- Said to whoever is at the machine, once a session (`netprogram`'s
  -- `tell_connected`). A banner rather than an alert kept until closed:
  -- what stays for as long as somebody is connected is the Deskbar's status
  -- icon (`roadmap.md`, 7d), and a banner says when it began.
  net:tell_connected(from, "Command line opened from " .. ipv4.text(from),
                     "by Telnet - it can run programs on this machine")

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
  launch(s, "neofetch")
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
    launch(s, "neofetch")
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
      launch(s, "neofetch")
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
  sys.destroy(s.ep)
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
    if s.child or s.call then running = true end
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
      piece = s.conn:read()
    end

    serve_console(s)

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
    elseif s.receiving then
      -- still arriving
    elseif s.reader and #s.lines > 0 then
      pcall(sys.reply_raw, s.reader,
            con.encode_reply({ line = table.remove(s.lines, 1) }))
      s.reader = nil
    elseif not s.child and not s.leaving and #s.lines > 0 then
      launch(s, table.remove(s.lines, 1))
    end

    while #s.out > 0 do
      local wrote = s.conn:write(s.out)

      if not wrote or wrote == 0 then break end

      s.out = s.out:sub(wrote + 1)
    end

    if s.conn:closed() or (s.leaving and #s.out == 0) then
      close(at)
    end
  end

  -- A request from the Servers window: end an address's sessions.
  net:disconnects(disconnect)

  -- Whichever child ended, the session it was running in has a prompt.
  local id, code = sys.wait(true)

  while id do
    for _, s in ipairs(sessions) do
      if s.child == id then
        serve_console(s)
        s.child = nil
        s.running_name = nil
        publish()

        if s.reader then
          pcall(sys.reply_raw, s.reader, con.encode_reply({ error = con.ERR_BAD_OP }))
          s.reader = nil
        end

        if code and code ~= 0 then send(s, ("(exit code %d)\n"):format(code)) end

        prompt(s)
      end
    end

    id, code = sys.wait(true)
  end

end

for at = #sessions, 1, -1 do close(at) end
