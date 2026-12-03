-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs sshclient
-- ssh: another machine's command line, over SSH (`docs/ssh.md`, S8).
--
--   ssh diego@m700                  a terminal there
--   ssh -p 2222 diego@192.168.1.35  on that port
--   ssh diego@m700 uname -a         one command, and its exit code
--
-- **In the Terminal it is a terminal.** It asks the Terminal for a grid
-- (`CON_OP_GRID`) and the server for a pseudo-terminal named
-- `xterm-256color` of the grid's size, and passes bytes both ways
-- untouched: `vi`, `top` and `less` there draw as they do in the Mac's
-- Terminal, the arrows and Escape reach them, and a resize of the window
-- is told to the server. **At the machine's own prompt**, which is lines,
-- a line typed goes as a line and what comes back is printed.
--
-- **The server's key** is checked against `/Home/Settings/SSH/known_hosts`,
-- a line a server: `host:port` and its key in hex, read and written through
-- `knownhosts.lua`, the one door Remote Terminal uses too. The first time,
-- its fingerprint is shown and the person is asked; a key that has changed
-- is refused, and the line to take out is named.
--
-- **This computer's key first**, when the program was handed the keyring's
-- `sshclient` door (`docs/sshclient.md` T4, `docs/transfer.md` T2): the
-- keyring signs, and the key never comes here. A server that does not take
-- it is asked for a password after, as before.
--
-- **The password** is read with no echo and handed to the SSH Kit, which
-- keeps it only until it is sent. It is a Lua string here for that moment,
-- as it is in `telnetd` (`docs/login.md`, *One place where Lua does hold
-- the password*), and dropped.
--
-- The connection's bytes never reach this program: the kit reads and
-- writes the Network Kit's connection itself, and this sees a channel's
-- text.

local ssh = use("/Kosmos/Kits/ssh")
local netstream = use("/Kosmos/Libraries/netstream.lua")
local files = use("/Kosmos/Libraries/files.lua")
local knownhosts = use("/Kosmos/Libraries/knownhosts.lua")

local C = "/Devices/console"
local KNOWN = knownhosts.FILE
local TRIES = 3

-- The words up to `user@host` are ours; whatever follows is the command,
-- as typed.
local port = 22
local lead = files.words(args, 1)
local most = 1

-- **`ssh --key`** prints this computer's public key, the line a server's
-- `~/.ssh/authorized_keys` takes, as `ssh-keygen -y` would; the keyring
-- makes the key the first time it is asked, and the private half never
-- leaves it. Remote Terminal's This Computer's Key... is the same key.
if lead[1] == "--key" then
  if not sshclient_door then
    print("ssh: this program was not handed the keyring's sshclient door")
    sys.exit(1)
  end

  local got, why = ssh.identity(sshclient_door)

  if not got then
    print("ssh: the keyring did not answer: " .. tostring(why))
    sys.exit(1)
  end

  print(got.line)
  print(got.fingerprint .. (got.made and ", made just now" or ""))
  sys.exit(0)
end

if lead[1] == "-p" then
  port = tonumber(files.words(args, 2)[2]) or 0
  most = 3
end

local words, rest = files.words(args, most)
local user, host = tostring(words[most] or ""):match("^([^@]+)@(.+)$")
local command = rest ~= "" and rest or nil

if not user or port < 1 or port > 65535 then
  print("ssh [-p port] user@host [command], or ssh --key")
  sys.exit(2)
end

--------------------------------------------------------------------------
-- The console: a grid in the Terminal when there is no command, or lines.
--------------------------------------------------------------------------

local rows, cols

if not command then rows, cols = fs.console_grid(C, true) end

local grid = rows ~= nil

-- Our own words: a grid takes CR LF, the line view a newline.
local function say(text)
  fs.write(C, grid and text:gsub("\n", "\r\n") or text)
end

local function finish(code, why)
  if why then say("ssh: " .. why .. "\n") end
  if grid then fs.console_grid(C, false) end
  sys.exit(code)
end

-- A line typed, with or without its echo; nil on Control-C or Control-D.
local function read_line(echo)
  local got = ""

  while true do
    local bytes = fs.raw_keys(C)

    if not bytes then return nil end

    for k = 1, #bytes do
      local b = bytes:sub(k, k)

      if b == "\r" or b == "\n" then
        say("\n")
        return got
      elseif b == "\3" or (b == "\4" and got == "") then
        say("\n")
        return nil
      elseif b == "\127" or b == "\b" then
        if #got > 0 then
          got = got:sub(1, -2)
          if echo then say("\b \b") end
        end
      elseif b:byte() >= 32 then
        got = got .. b
        if echo then say(b) end
      end
    end
  end
end

--------------------------------------------------------------------------
-- The server's key, as this machine knows it.
--------------------------------------------------------------------------

local here = knownhosts.name(host, port)

local function known_key()
  return knownhosts.key(here)
end

local function remember(key)
  local ok, why = knownhosts.remember(here, key)

  if not ok then say("ssh: the key was not kept: " .. tostring(why) .. "\n") end
end

--------------------------------------------------------------------------
-- The connection.
--------------------------------------------------------------------------

local where, why = netstream.address(host)

if not where then finish(1, ("cannot look up %s: %s"):format(host, tostring(why))) end

local conn, refused, said = fs.connect("/Network", where, port)

if not conn then finish(1, ("%s: %s"):format(here, tostring(said or refused))) end

local known = known_key()
local s, bad = ssh.client(conn, known)

if not s then finish(1, bad) end

local tries = 0
local key_tried = false
local chan = nil
local code = nil
local line = ""             -- lines mode: what is being typed

local function ask_password()
  tries = tries + 1

  if tries > TRIES then
    s:disconnect("too many wrong passwords")
    finish(1, "too many wrong passwords")
  end

  say(("%s@%s's password: "):format(user, host))

  local password = read_line(false)

  if not password then
    s:disconnect("cancelled")
    finish(1, nil)
  end

  s:password(user, password)
  password = nil
end

-- This computer's key, when the keyring's door was handed over and the
-- keyring has one to sign with; the password otherwise.
local function sign_in()
  if sshclient_door and not key_tried then
    key_tried = true
    if s:sign_in_key(user, sshclient_door) then return end
  end
  ask_password()
end

local function handle(ev)
  if ev.type == "host" then
    say(("The key of %s is new to this machine:\n  %s\n"):format(here, ev.fingerprint))
    say("Connect, and remember it? (yes/no) ")

    local yes = read_line(true)

    if yes ~= "yes" then
      s:disconnect("the key was not accepted")
      finish(1, "the server's key was not accepted")
    end

    remember(ev.key)
    sign_in()
  elseif ev.type == "host_known" then
    -- The server has proved it holds the key kept for it: only now is
    -- the password asked for, so it can never be typed for an impostor.
    sign_in()
  elseif ev.type == "host_changed" then
    say(("THE KEY OF %s HAS CHANGED:\n  %s\n"):format(here, ev.fingerprint))
    say(("Somebody may be in the middle. If the machine was set up again, take its line out of %s.\n")
        :format(KNOWN))
    finish(1, nil)
  elseif ev.type == "refused" then
    -- This computer's key not taken is no wrong password: asked for one.
    if key_tried and tries == 0 then ask_password() return end
    say("Refused.\n")
    ask_password()
  elseif ev.type == "signed_in" then
    chan = s:open(grid and "xterm-256color" or nil, cols or 80, rows or 24, command)
    if not chan then finish(1, "the server would not open a session") end
  elseif ev.type == "data" then
    local text = ev.text

    if not grid then text = text:gsub("\r\n", "\n"):gsub("\r", "") end
    if #text > 0 then fs.write(C, text) end
  elseif ev.type == "exit" then
    code = ev.code
  elseif ev.type == "close" then
    finish(code or 0, nil)
  end
end

while true do
  for _, ev in ipairs(s:pump() or {}) do handle(ev) end

  local over = s:ended()

  if over then finish(code or 255, "the connection ended: " .. over) end

  -- Keys, waiting at most a tick for them - so the network is looked at
  -- again as often as there is anything to look at.
  local bytes, resized, r2, c2 = fs.raw_keys(C, 1)

  if resized and chan then
    rows, cols = r2, c2
    s:resize(chan, cols, rows)
  end

  if bytes and #bytes > 0 and chan then
    if grid or command then
      s:write(chan, bytes)
    else
      -- Lines: echoed here, and sent when Return ends one.
      for k = 1, #bytes do
        local b = bytes:sub(k, k)

        if b == "\r" or b == "\n" then
          say("\n")
          s:write(chan, line .. "\n")
          line = ""
        elseif b == "\4" and line == "" then
          s:eof(chan)
        elseif b == "\3" then
          say("^C\n")
          s:write(chan, "\3")
          line = ""
        elseif b == "\127" or b == "\b" then
          if #line > 0 then line = line:sub(1, -2) say("\b \b") end
        elseif b:byte() >= 32 then
          line = line .. b
          say(b)
        end
      end
    end
  end
end
