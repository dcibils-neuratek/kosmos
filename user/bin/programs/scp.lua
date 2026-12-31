-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- scp: copies to and from another computer over SSH, in one line.
--
--   scp notes.txt diego@m700:/Home/          up, into that folder
--   scp diego@m700:Movies/clip.mp4 /Home     down, from the home folder there
--   scp -P 2222 Photos diego@m700:           a folder, to a port of its own
--
-- Who to sign in as is always said, `user@`.
--
-- **The habit and the scripts, nothing new underneath** (`docs/transfer.md`
-- T8, decision 9). The file server connects, as it does for Transfer and
-- Connect to Server, and the server appears under `/Network`; then `cp
-- --job` copies, with folders, `.part` and resume, exactly as Transfer's
-- copies run. So this program asks for the server, checks its key and asks
-- for the password, and none of a file's bytes cross it. The old scp
-- protocol is not spoken: every server Kosmos meets speaks SFTP.
--
-- **The server's key** is checked against `/Home/Settings/SSH/known_hosts`
-- (`knownhosts.lua`), the same line `ssh` and Remote Terminal keep: shown and
-- asked about the first time, refused with no password sent when it changed.
--
-- **A path there** is from the server's home when it does not start with a
-- `/`, as OpenSSH's is; a folder named as the destination means "into it",
-- as `cp`'s does. A name already there is replaced, as scp does.
--
-- The server is let go of when the copy ends, unless it was already
-- connected before.

local files = use("/Kosmos/Libraries/files.lua")
local knownhosts = use("/Kosmos/Libraries/knownhosts.lua")
local askline = use("/Kosmos/Libraries/askline.lua")

local C = "/Devices/console"

local function say(text) fs.write(C, text) end

local function fail(why)
  print("scp: " .. why)
  sys.exit(1)
end

local USAGE = "scp [-P port] from to, one of them user@host:path"

--------------------------------------------------------------------------
-- The words.
--------------------------------------------------------------------------

local port = 22
local words = files.words(args, 1)
local at = 1

if words[1] == "-P" then
  port = tonumber(files.words(args, 2)[2]) or 0
  at = 3
end

local w = files.words(args)
local from, to = w[at], w[at + 1]

if not from or not to or w[at + 2] or port < 1 or port > 65535 then
  print(USAGE)
  sys.exit(2)
end

-- `user@host:path`, `host:path`, or a path here. A colon after a slash is
-- a path here; an address in brackets may hold colons of its own.
local function remote(word)
  local user, rest = word:match("^([^@/:]+)@(.+)$")
  rest = rest or word

  local host, path = rest:match("^%[([^%]]+)%]:(.*)$")
  if not host then host, path = rest:match("^([^/:]+):(.*)$") end
  if not host then return nil end

  return { user = user, host = host, path = path }
end

local far_from, far_to = remote(from), remote(to)

if (far_from and far_to) or not (far_from or far_to) then
  print("scp: one side must be a path here and the other user@host:path")
  print(USAGE)
  sys.exit(2)
end

local far = far_from or far_to

-- Who to sign in as is said: a machine with one person on it has no name
-- of its own to offer, as OpenSSH's default is the local one.
if not far.user then
  print("scp: say who to sign in as - user@" .. far.host .. ":" .. far.path)
  sys.exit(2)
end

local user = far.user

--------------------------------------------------------------------------
-- The server, connected by the file server.
--------------------------------------------------------------------------

local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local tick = (sys.info() or {}).tick_hz or 250

local where = far.host:find(":", 1, true) and ("[" .. far.host .. "]") or far.host
local address = "sftp://" .. where .. (port ~= 22 and (":" .. port) or "")

local function status()
  for _, s in ipairs(fs.share_status() or {}) do
    if s.address == address then return s.state, s.why or "" end
  end
  return "none", ""
end

-- Until the state is not one of `waiting`, or thirty seconds.
local function wait_while(waiting)
  local t = sys.ticks()
  local st, why = status()

  while waiting[st] and sys.ticks() - t < 30 * hz do
    sys.sleep(math.max(1, tick // 10))
    st, why = status()
  end

  return st, why
end

local was_connected = status() == "connected"

if not was_connected then
  local ok, no = fs.share_probe(address)
  if not ok then fail(("%s: %s"):format(far.host, tostring(no))) end

  local st, why = wait_while({ none = true, asking = true })
  if st ~= "answered" then
    fail(("%s did not answer: %s"):format(far.host, why ~= "" and why or st))
  end

  local k = fs.share_key(address)
  if not k or not k.key then fail(far.host .. " sent no key") end

  local here = knownhosts.name(far.host, port)
  local kept = knownhosts.key(here)
  local key = (tostring(k.key):gsub(".", function(c) return ("%02x"):format(c:byte()) end))

  if not kept then
    say(("The key of %s is new to this machine:\n  %s\n"):format(here, tostring(k.fingerprint)))
    say("Connect, and remember it? (yes/no) ")

    if askline.read(say, true) ~= "yes" then fail("you did not accept the server's key") end

    local remembered, not_why = knownhosts.remember(here, key)
    if not remembered then say("scp: couldn't save the key: " .. tostring(not_why) .. "\n") end
  elseif kept ~= key then
    say(("WARNING: the key of %s HAS CHANGED.\n  It is now %s.\n"):format(here, tostring(k.fingerprint)))
    say(("If someone set up the server again, remove its line from %s.\n"):format(knownhosts.FILE))
    fail("stopped, and sent no password")
  end

  say(("%s@%s's password: "):format(user, far.host))
  local password = askline.read(say, false)
  if not password then fail("cancelled") end

  ok, no = fs.share_connect(address, "", user, password, false, k.key)
  password = nil
  if not ok then fail(("%s: %s"):format(far.host, tostring(no))) end

  st, why = wait_while({ none = true, asking = true, answered = true })
  if st ~= "connected" then
    fail(("not signed in to %s: %s"):format(far.host, why ~= "" and why or st))
  end
end

-- Its place under /Network: the name it was asked by, or that name told
-- apart by its protocol or its address (`smbfs`'s `server_label`).
local label

for _, n in ipairs(fs.list("/Network") or {}) do
  if n == far.host or n == far.host .. " (SFTP)" or n == far.host .. " (" .. address:match("://(.*)$") .. ")" then
    label = n
    break
  end
end

if not label then fail(far.host .. " is connected but not under /Network") end

local root = "/Network/" .. label
local key = fs.share_key(address) or {}
local home = (key.home and key.home ~= "/") and key.home or ""

local function there(path)
  if path:sub(1, 1) == "/" then return root .. path end
  if path == "" then return root .. (home ~= "" and home or "/") end
  return files.join(root .. home, path)
end

local function let_go()
  if not was_connected then fs.share_disconnect(address) end
end

--------------------------------------------------------------------------
-- The copy, as a job.
--------------------------------------------------------------------------

local source = far_from and there(far_from.path) or files.abs(from, cwd)
local target = far_to and there(far_to.path) or files.abs(to, cwd)

if not fs.getattr(source) then
  let_go()
  fail(from .. ": no such file or folder")
end

local into = fs.getattr(target)
if into and into.kind == "directory" then target = files.join(target, source:match("([^/]+)/*$") or source) end

local job = ("/Temporary/scp-%d"):format(sys.ticks() % 1000000000)
local ok, why = fs.write(job, { copies = { { from = source, to = target } }, answer = "replace" })

if not ok then
  let_go()
  fail("couldn't save the copy's job: " .. tostring(why))
end

ok, why = run("/Kosmos/Programs/cp.lua", "--job " .. files.quote(job), false)

if not ok then
  let_go()
  fail("couldn't start cp: " .. tostring(why))
end

-- The job says how it went in its `.state`; `cp` has written its last one
-- by the time it ends, and this waits for it either way.
local state
local t = sys.ticks()

repeat
  state = fs.read(job .. ".state")
  if type(state) == "table" and state.state ~= "working" then break end
  sys.sleep(math.max(1, tick // 10))
until sys.ticks() - t > 3600 * hz

let_go()

for _, f in ipairs({ job, job .. ".state" }) do
  if fs.getattr(f) then fs.send(f, { type = "delete" }) end
end

if type(state) ~= "table" or state.state ~= "done" then
  local said = type(state) == "table" and (state.why or state.state) or "no answer from cp"

  for _, item in ipairs(type(state) == "table" and state.items or {}) do
    if item.state == "failed" then said = item.to .. ": " .. tostring(item.why) break end
  end

  fail(tostring(said))
end

print(("%s -> %s, %d file%s, %s"):format(from, to, state.files_done,
      state.files_done == 1 and "" or "s", files.size(state.bytes_done)))
