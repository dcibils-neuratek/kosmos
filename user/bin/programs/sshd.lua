-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs network profile processes audio services login ssh doors
-- sshd: this machine's command line over SSH (`docs/ssh.md`, S4).
--
--   sshd            on port 22
--   sshd 2222       on that one
--   sshd 22 keys    a key only: every password refused (the Servers
--                   window's *Sign in with*, `docs/servers-rework.html`)
--
-- From the Mac: `ssh diego@<address>`, or `ssh diego@<address> uname` for
-- one command and its exit code.
--
-- **What telnetd is, encrypted.** The same sessions - `remoteshell.lua`, a
-- console per session that its programs are handed, `cd` and `pwd`, a
-- program's exit code - over the SSH Kit, which takes the connection's
-- bytes from the Network Kit and gives this program a channel's text and
-- nothing under it. The host key is the keyring's, on its `ssh` door, and
-- never leaves it.
--
-- **Signing in** (decision 3): the machine's password, checked by the
-- keyring on its `login` door on a thread of the Crypto Kit's, as telnetd's
-- is - the same waits per address - or a key in the keyring's list, which
-- the kit asks about itself. The user name is the person's (decision 8),
-- checked in the keyring for both. **A machine with no password** lets in
-- only a key somebody added (`ssh-keys`); a password is refused until one
-- is set in Preferences' Lock page, and with neither nobody is let in.
--
-- **A terminal, or a command.** With a terminal (`ssh` with no command)
-- this is the line discipline a terminal's other end expects: a key typed
-- is echoed, Backspace takes one back, Return sends the line, Control-C
-- interrupts and Control-D on an empty line ends it - Kosmos's console is
-- lines, and the grid `vi` needs is S7's. With a command, what is written
-- goes back as it is and the command's exit code ends the channel.

local remoteshell = use("/Kosmos/Libraries/remoteshell.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local files = use("/Kosmos/Libraries/files.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local crypto = use("/Kosmos/Kits/crypto")
local ssh = use("/Kosmos/Kits/ssh")

local words = {}

for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

local port = tonumber(words[1]) or 22
local keys_only = words[2] == "keys"

if not ssh_door then
  print("sshd: this program has no access to the keyring's ssh door, "
        .. "since what started it has none")
  return
end

local fingerprint, why = ssh.host(ssh_door)

if not fingerprint then
  print("sshd: " .. tostring(why))
  return
end

local net = use("/Kosmos/Libraries/netprogram.lua").open{
  name = "sshd", port = port, wait = true, named = true,
}

if not net then return end

print(("sshd: on port %d, at %s, host key %s"):format(port, net:address(), fingerprint))

-- The keyring's `login` door (`lockproto.h`), as telnetd asks it.
local OP_CHECK = 8
local ERR_NO_PASSWORD, ERR_WAIT, ERR_BUSY, ERR_WRONG = 3, 5, 6, 11
local TRIES = 3                     -- wrong passwords before it hangs up

local PROMPT = "kosmos> "

local connections = {}
local orphans = {}                  -- checks a closed connection left

local function publish()
  local list = {}

  for _, c in ipairs(connections) do
    for _, ch in pairs(c.chans) do
      -- What the Servers window says of it: who, how they signed in, and
      -- whether it is a terminal, a command or files.
      list[#list + 1] = { from = ipv4.text(c.from), cwd = ch.sh and ch.sh.cwd,
                          running = ch.sh and ch.sh.running_name,
                          user = c.user, how = c.how, key = c.key_name, since = ch.since,
                          kind = ch.sftp and "files" or ch.pty and "terminal"
                                 or ch.sh and "command" or "session" }
    end
  end

  -- Asked again each time: the Servers window's *Make a new key* changes it
  -- in the keyring, and the next connection is answered with the new one.
  fingerprint = ssh.host(ssh_door) or fingerprint
  net:publish{ sessions = list, fingerprint = fingerprint, port = port, keys_only = keys_only }
end

--------------------------------------------------------------------------
-- A channel's output: queued, and given to the kit as its window allows.
--------------------------------------------------------------------------

local function flush(c, ch)
  while #ch.out > 0 do
    local took = c.ssh:write(ch.id, ch.out)

    if took == 0 then return end

    ch.out = ch.out:sub(took + 1)
  end

  -- Ended and all said: the exit status, then the channel closed.
  if ch.ending and not ch.ended then
    ch.ended = true
    c.ssh:exit(ch.id, ch.ending_code or 0)
  end
end

local function say(c, ch, text)
  if ch.pty then text = text:gsub("\r?\n", "\r\n") end
  ch.out = ch.out .. text
  flush(c, ch)
end

local function finish(c, ch, code)
  ch.ending, ch.ending_code = true, code
  flush(c, ch)
end

local function shell_for(c, ch, interactive)
  ch.sh = remoteshell.new{
    send = function(text) say(c, ch, text) end,
    prompt = interactive and PROMPT or false,
    ran = function(_, line)
      net:note(ipv4.text(c.from) .. "  " .. line)
      publish()
    end,
    ended = function(code) finish(c, ch, code) end,
  }

  return ch.sh
end

--------------------------------------------------------------------------
-- Keys typed into a terminal: echoed, edited, gathered into lines.
--------------------------------------------------------------------------

local function typed(c, ch, text)
  local sh = ch.sh

  if not sh then return end

  if not ch.pty then
    -- A command's input, or a shell's with no terminal: lines as they come.
    ch.partial = ch.partial .. text
    for line in ch.partial:gmatch("([^\n]*)\n") do sh:typed((line:gsub("\r$", ""))) end
    ch.partial = ch.partial:match("[^\n]*$")
    return
  end

  local i = 1

  while i <= #text do
    local b = text:byte(i)

    if ch.escape then
      -- An escape sequence - an arrow, a function key - is not a line's:
      -- what follows ESC [ up to its final byte, or the one byte after ESC.
      if ch.escape == "csi" then
        if b >= 0x40 and b <= 0x7e then ch.escape = nil end
      elseif b == 0x5b or b == 0x4f then
        ch.escape = "csi"
      else
        ch.escape = nil
      end
    elseif b == 27 then
      ch.escape = "esc"
    elseif b == 13 or b == 10 then
      if not (b == 10 and ch.last == 13) then
        say(c, ch, "\n")
        sh:typed(ch.partial)
        ch.partial = ""
      end
    elseif b == 127 or b == 8 then
      if #ch.partial > 0 then
        -- One character back, which may be several bytes of UTF-8.
        local cut = #ch.partial

        while cut > 1 and (ch.partial:byte(cut) & 0xc0) == 0x80 do cut = cut - 1 end
        ch.partial = ch.partial:sub(1, cut - 1)
        say(c, ch, "\b \b")
      end
    elseif b == 3 then
      say(c, ch, "^C\n")
      ch.partial = ""
      if sh.child then sh:interrupt() else sh:prompt() end
    elseif b == 4 then
      if ch.partial == "" and not sh.child then
        say(c, ch, "bye\n")
        finish(c, ch, 0)
      end
    elseif b == 21 then
      -- Control-U: the line so far, gone.
      say(c, ch, ("\b \b"):rep(utf8.len(ch.partial) or #ch.partial))
      ch.partial = ""
    elseif b >= 32 then
      local stop = (text:find("[%c\127]", i) or (#text + 1)) - 1
      local run = text:sub(i, stop)

      ch.partial = ch.partial .. run
      -- Echoed while the line is the session's or its program reads one.
      say(c, ch, run)
      i = stop
      b = text:byte(i)
    end

    ch.last = b
    i = i + 1
  end
end

--------------------------------------------------------------------------
-- A password, to the keyring; its answer, back to the kit.
--------------------------------------------------------------------------

local function check(c, user, password)
  if not login_door then
    c.ssh:auth(false)
    return
  end

  local secret = crypto.secret()

  if not secret:add(password) then
    c.ssh:auth(false)
    return
  end

  local from = #c.from == 4 and string.unpack(">I4", c.from) or 0
  local call = secret:send_later(login_door, OP_CHECK, { from = from, name = user })

  if not call then
    c.ssh:auth(false)
    return
  end

  c.call = call
end

local REGION = 1280 * 1024         -- a read's 256 KB and the writes after it

-- Lets a connection stay, says so on the screen, and makes the memory its
-- files go through. The kit reports a sign-in by key; one by password is
-- known where the password was checked.
local function signed_in(c)
  net:signed_in(c.conn)
  net:tell_connected(c.from, "Command line opened from " .. ipv4.text(c.from),
                     "by SSH - it can run programs on this machine")

  c.region = regions.make(REGION)
  if c.region then c.ssh:sftp_region(c.region.at, c.region.size) end
end

local function checked(c)
  local r = c.call:result()

  if r == nil then return end

  c.call = nil

  if type(r) ~= "table" then
    c.ssh:auth(false)
  elseif r.error == 0 then
    c.ssh:auth(true)
    signed_in(c)
  elseif r.error == ERR_WRONG then
    c.tries = c.tries + 1
    print(("sshd: %s: a wrong password, %d"):format(ipv4.text(c.from), c.tries))
    -- The last wrong one is answered by hanging up with the reason alone:
    -- a refusal first, and a client with no tries left exits on it
    -- without reading why.
    if c.tries >= TRIES or r.wait > 0 then
      c.ssh:disconnect("too many wrong passwords")
    else
      c.ssh:auth(false)
    end
  elseif r.error == ERR_WAIT then
    print(("sshd: %s: asked to wait %d s"):format(ipv4.text(c.from), r.wait))
    c.ssh:disconnect(("too many wrong tries from here; try again in %d seconds")
                     :format(r.wait))
  elseif r.error == ERR_NO_PASSWORD then
    -- No password on this machine: only a key lets anybody in.
    c.ssh:auth(false)
  elseif r.error == ERR_BUSY then
    c.ssh:auth(false)
  else
    c.ssh:auth(false)
  end
end

--------------------------------------------------------------------------
-- SFTP (S5): the Mac's `scp` and `sftp`, answered from the namespace - so
-- they reach what a program at the prompt reaches, and a path that is not
-- absolute is from `/Home`. A file's bytes go from the namespace into the
-- connection's region and from there to the kit, and the other way, and
-- are never a Lua string.
--------------------------------------------------------------------------

local SFTP_OK, SFTP_EOF, SFTP_NO_SUCH_FILE, SFTP_FAILURE = 0, 1, 2, 4
local FXF_WRITE, FXF_CREAT, FXF_TRUNC = 0x02, 0x08, 0x10

local function sftp_path(path)
  return files.abs(path ~= "" and path or ".", "/Home")
end

local function attrs_of(attrs)
  return { size = math.type(attrs.size) == "integer" and attrs.size or nil,
           kind = attrs.kind, mtime = attrs.mtime or attrs.modified }
end

local function longname(name, attrs)
  local dir = attrs.kind == "directory"
  return ("%s 1 kosmos kosmos %10d %s"):format(dir and "drwxr-xr-x" or "-rw-r--r--",
                                              math.type(attrs.size) == "integer" and attrs.size or 0,
                                              name)
end

local function sftp(c, ev)
  local s, chan, id = c.ssh, ev.chan, ev.id
  local op = ev.op
  local function status(code, why) s:sftp_status(chan, id, code, why) end
  local function handle_of()
    local h = c.handles[ev.handle or ""]
    if not h then status(SFTP_FAILURE, "no such handle") end
    return h
  end

  if op == "realpath" then
    local path = sftp_path(ev.path)
    local attrs = fs.getattr(path) or { kind = "directory" }
    s:sftp_name(chan, id, { { name = path, long = path, kind = attrs.kind } })
  elseif op == "stat" then
    local attrs = fs.getattr(sftp_path(ev.path))
    if not attrs then return status(SFTP_NO_SUCH_FILE, "no such file") end
    s:sftp_attrs(chan, id, attrs_of(attrs))
  elseif op == "fstat" then
    local h = handle_of()
    if not h then return end
    local attrs = fs.getattr(h.path)
    if not attrs then return status(SFTP_NO_SUCH_FILE, "gone") end
    s:sftp_attrs(chan, id, attrs_of(attrs))
  elseif op == "setstat" then
    -- A file's times and permissions are not Kosmos's to keep: agreed with.
    status(SFTP_OK)
  elseif op == "opendir" then
    local path = sftp_path(ev.path)
    local names = fs.list(path)
    if not names then return status(SFTP_NO_SUCH_FILE, "not a folder") end
    c.next_handle = c.next_handle + 1
    local h = "d" .. c.next_handle
    c.handles[h] = { path = path, names = names, at = 1 }
    s:sftp_handle(chan, id, h)
  elseif op == "readdir" then
    local h = handle_of()
    if not h then return end
    if not h.names or h.at > #h.names then return status(SFTP_EOF, "") end
    local list = {}
    while h.at <= #h.names and #list < 64 do
      local name = h.names[h.at]
      local attrs = fs.getattr(files.join(h.path, name)) or {}
      list[#list + 1] = { name = name, long = longname(name, attrs), size = attrs.size,
                          kind = attrs.kind, mtime = attrs.mtime or attrs.modified }
      h.at = h.at + 1
    end
    s:sftp_name(chan, id, list)
  elseif op == "open" then
    local path = sftp_path(ev.path)
    local writing = ev.pflags & FXF_WRITE ~= 0
    local attrs = fs.getattr(path)
    if writing then
      if attrs and attrs.kind == "directory" then
        return status(SFTP_FAILURE, "a folder")
      end
      if not attrs or ev.pflags & FXF_TRUNC ~= 0 then
        if ev.pflags & (FXF_CREAT | FXF_TRUNC) == 0 and not attrs then
          return status(SFTP_NO_SUCH_FILE, "no such file")
        end
        local ok, why = fs.write(path, "")
        if not ok then return status(SFTP_FAILURE, tostring(why)) end
      end
    elseif not attrs or attrs.kind == "directory" then
      return status(SFTP_NO_SUCH_FILE, "no such file")
    end
    c.next_handle = c.next_handle + 1
    local h = "f" .. c.next_handle
    c.handles[h] = { path = path, writing = writing }
    s:sftp_handle(chan, id, h)
  elseif op == "read" then
    local h = handle_of()
    if not h then return end
    local got, size = fs.read_into(h.path, c.region.cap, ev.offset, ev.len)
    if got and got > 0 then
      s:sftp_data(chan, id, got)
    elseif got == 0 or (size and ev.offset >= size) then
      status(SFTP_EOF, "")
    else
      status(SFTP_FAILURE, tostring(size or "could not read"))
    end
  elseif op == "write" then
    local h = handle_of()
    if not h then return end
    if not h.writing then return status(SFTP_FAILURE, "not opened for writing") end
    -- Laid down past the read's place by the kit; brought to the start,
    -- which is where a write from a region begins.
    sys.region_copy(c.region.cap, 0, c.region.cap, ev.at, ev.n)
    local wrote, why = fs.write_from_at(h.path, c.region.cap, ev.offset, ev.n, true)
    if wrote == ev.n then status(SFTP_OK) else status(SFTP_FAILURE, tostring(why)) end
  elseif op == "close" then
    if c.handles[ev.handle or ""] then
      c.handles[ev.handle] = nil
      status(SFTP_OK)
    else
      status(SFTP_FAILURE, "no such handle")
    end
  elseif op == "mkdir" then
    local ok, why = fs.send(sftp_path(ev.path), { type = "mkdir" })
    if ok then status(SFTP_OK) else status(SFTP_FAILURE, tostring(why)) end
  elseif op == "remove" or op == "rmdir" then
    local ok, why = fs.send(sftp_path(ev.path), { type = "delete" })
    if ok then status(SFTP_OK) else status(SFTP_FAILURE, tostring(why)) end
  elseif op == "rename" then
    local ok, why = files.move(sftp_path(ev.path), sftp_path(ev.path2))
    if ok then status(SFTP_OK) else status(SFTP_FAILURE, tostring(why)) end
  else
    status(8, "not here")
  end
end

--------------------------------------------------------------------------
-- What the kit says happened on a connection.
--------------------------------------------------------------------------

local function happened(c, ev)
  local ch = c.chans[ev.chan]

  if ev.type == "sftp" then
    sftp(c, ev)
  elseif ev.type == "subsystem" then
    c.chans[ev.chan] = c.chans[ev.chan] or { id = ev.chan, out = "", partial = "" }
    c.chans[ev.chan].sftp = true
    net:note(ipv4.text(c.from) .. "  files, by SFTP")
  elseif ev.type == "password" and keys_only then
    -- Refused without being looked at: the keyring is never asked, so a
    -- guess costs nothing here and teaches nothing.
    print(("sshd: %s: refused a password, keys only"):format(ipv4.text(c.from)))
    c.ssh:auth(false)
  elseif ev.type == "password" then
    check(c, ev.user, ev.password)
  elseif ev.type == "signed_in" then
    c.user = ev.user
    c.how = ev.how
    c.key_name = ev.key
    print(("sshd: %s signed in as %s, by %s%s"):format(ipv4.text(c.from), ev.user, ev.how,
          ev.key and (" (" .. ev.key .. ")") or ""))
    net:note(ipv4.text(c.from) .. "  signed in, by " .. ev.how)
    signed_in(c)
  elseif ev.type == "open" then
    c.chans[ev.chan] = { id = ev.chan, out = "", partial = "",
                         since = (fs.read("/Devices/clock") or {}).epoch }
    publish()
  elseif not ch then
    return
  elseif ev.type == "terminal" then
    ch.pty = true
  elseif ev.type == "shell" then
    local sh = shell_for(c, ch, true)

    if not sh then return finish(c, ch, 1) end

    -- What machine this is, as a Terminal starts; the prompt when it ends.
    sh:run("neofetch")
  elseif ev.type == "command" then
    local sh = shell_for(c, ch, false)

    if not sh then return finish(c, ch, 1) end

    sh:run(ev.text)
  elseif ev.type == "data" then
    typed(c, ch, ev.text)
  elseif ev.type == "eof" and ch.sftp then
    -- The client has sent its last request: SFTP's channel ends with it,
    -- as a session's does with its program - with a status of 0, which
    -- `scp` takes as success and the lack of one as failure.
    c.ssh:exit(ev.chan, 0)
  elseif ev.type == "eof" then
    if ch.sh and ch.partial ~= "" then
      ch.sh:typed(ch.partial)
      ch.partial = ""
    end
  elseif ev.type == "signal" then
    if ch.sh and ev.text == "INT" then ch.sh:interrupt() end
  elseif ev.type == "writable" then
    flush(c, ch)
  elseif ev.type == "close" then
    if ch.sh then ch.sh:close() end
    c.chans[ev.chan] = nil
    publish()
  end
end

local function open(conn, from)
  local s, why = ssh.server(conn, ssh_door)

  if not s then
    print("sshd: " .. tostring(why))
    conn:close()
    return
  end

  connections[#connections + 1] = { conn = conn, from = from, ssh = s, chans = {}, tries = 0,
                                    handles = {}, next_handle = 0 }
  net:note(ipv4.text(from) .. "  connected")
  publish()
end

local function close(at)
  local c = connections[at]

  if c.call then orphans[#orphans + 1] = c.call end
  for _, ch in pairs(c.chans) do
    if ch.sh then ch.sh:close() end
  end
  c.conn:close()
  c.ssh = nil                         -- the kit's state, before its region goes
  collectgarbage()
  if c.region then regions.free(c.region) end
  table.remove(connections, at)
  net:note(ipv4.text(c.from) .. "  gone" .. (c.why and (": " .. c.why) or ""))
  publish()
end

local function disconnect(from)
  local ended = 0

  for _, c in ipairs(connections) do
    if ipv4.text(c.from) == from then
      c.ssh:disconnect("disconnected from this machine")
      ended = ended + 1
    end
  end

  return ended
end

--------------------------------------------------------------------------
-- The loop: connections, channels and programs, in one process.
--------------------------------------------------------------------------

while true do
  local reading, writing, running = {}, {}, false

  for _, c in ipairs(connections) do
    reading[#reading + 1] = c.conn
    if c.ssh:waiting() then writing[#writing + 1] = c.conn end
    if c.call then running = true end
    for _, ch in pairs(c.chans) do
      if ch.sh and ch.sh.child then running = true end
    end
  end

  for i = #orphans, 1, -1 do
    if orphans[i]:result() ~= nil then table.remove(orphans, i) end
  end
  if #orphans > 0 then running = true end

  local ready, arrived, lost = net:poll(reading, writing, running and 1 or 25)

  if not ready then
    print("sshd: poll: " .. tostring(arrived))
    break
  end

  if lost then
    for at = #connections, 1, -1 do close(at) end
  end

  if arrived then
    local conn, from = net:accept(1)

    if conn then open(conn, from) end
  end

  for at = #connections, 1, -1 do
    local c = connections[at]
    local events = c.ssh:pump()

    for _, ev in ipairs(events or {}) do happened(c, ev) end

    if c.call then checked(c) end

    for _, ch in pairs(c.chans) do
      if ch.sh then
        local was = ch.sh.child
        ch.sh:step()
        if ch.sh.child ~= was then publish() end
        if ch.sh.leaving and not ch.ending then finish(c, ch, 0) end
      end
      flush(c, ch)
    end

    c.why = c.ssh:ended()

    if c.why or c.conn:closed() or net:late(c.conn) then close(at) end
  end

  if net:disconnects(disconnect) then break end

  local id, code = sys.wait(true)

  while id do
    for _, c in ipairs(connections) do
      for _, ch in pairs(c.chans) do
        if ch.sh and ch.sh:finished(id, code) then publish() end
      end
    end

    id, code = sys.wait(true)
  end
end

for at = #connections, 1, -1 do close(at) end
