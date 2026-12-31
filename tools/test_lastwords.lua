-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A mail server's last words, held on the Mac: what it says just before it
-- closes the connection is read, whichever moment both arrive in.
--
-- The connection here is a made-up one whose last words and closing arrive
-- together, right after a read that found nothing.
--
--   build/host/lua tools/test_lastwords.lua

local checks, failed = 0, 0

local function ok(what, cond, got)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print(("  FAIL: %s (%s)"):format(what, tostring(got)))
  end
end

local stream

local function connection(first, last)
  local ready, over = first, false

  stream = {
    conn = { close = function() end, closed = function() return over end },
    write = function(_, s) return #s end,
    flush = function() end,
    close = function() end,
    done = function() return over end,
    read = function()
      local got = ready

      ready = nil

      -- Nothing was waiting: now the rest arrives, and the far end closes.
      if not got and last then ready, over, last = last, true, nil end

      return got ~= "" and got or nil
    end,
    says = function(_, words) ready = words end,
    ends = function(_, words) last = words end,
  }
end

local ticks = 0

sys = { ticks = function() return ticks end, info = function() return { tick_hz = 250 } end }
use = function(path)
  return path:match("netstream") and netstream or { path = function() return "" end }
end

netstream = dofile("user/lib/netstream.lua")
netstream.open = function() return stream end
netstream.counter = function() return 1000 end

--------------------------------------------------------------------------
-- SMTP: a message the server took is sent, however the goodbye goes.
--------------------------------------------------------------------------

local smtp = dofile("user/lib/smtp.lua")

local function sending(goodbye, taken)
  connection("220 hello\r\n")

  local job = smtp.send{ host = "mail", security = "none", from = "a@b", to = { "c@d" },
                         message = "Subject: x\r\n\r\nHello\r\n" }

  for _, said in ipairs{ "250 mail", "250 ok", "250 ok", "354 go on" } do
    job:step()
    stream:says(said .. "\r\n")
  end

  job:step()

  if taken then
    stream:says(taken .. "\r\n")
    job:step()
  end

  stream:ends(goodbye)
  for _ = 1, 4 do job:step() end

  return job
end

local job = sending("221 goodbye\r\n", "250 queued")
ok("SMTP: taken, and a goodbye that arrives with the closing", job.done and job.ok, job.why)
job = sending("", "250 queued")
ok("SMTP: taken, and closed with no goodbye", job.done and job.ok, job.why)
job = sending("250 queued\r\n")
ok("SMTP: taken, and closed at once", job.done and job.ok, job.why)
job = sending("552 too large\r\n")
ok("SMTP: refused, in the server's own words", job.done and not job.ok and job.why:find("too large", 1, true), job.why)
job = sending("")
ok("SMTP: closed before the message was taken is not sent", job.done and not job.ok, job.why)

-- STARTTLS: from the server's yes on, the plain connection is not read.
connection("220 hello\r\n")

local plain, secure = stream, nil

job = smtp.send{ host = "mail", from = "a@b", to = { "c@d" }, message = "x\r\n" }
connection("250 mail\r\n")
secure = stream
secure.tls = true
netstream.start_tls = function() return secure end

job:step()
plain:says("250-mail\r\n250 STARTTLS\r\n")
job:step()

local yes, read_after = "220 go ahead\r\n", 0

plain.read = function()
  if yes then
    local got = yes

    yes = nil
    return got
  end

  read_after = read_after + 1
end

for _ = 1, 3 do job:step() end
ok("SMTP: the plain connection is left alone once TLS is on it", read_after == 0, read_after)
ok("SMTP: and the talk goes on over TLS", job.state == "from" and not job.done, job.state)

--------------------------------------------------------------------------
-- IMAP and POP3: why the server closed, in its own words.
--------------------------------------------------------------------------

local function last_words(library, words)
  connection("", nil)
  stream:ends(words)

  local s = dofile(library).open{ host = "mail", user = "a", password = "b" }

  for _ = 1, 4 do s:step() end

  return tostring(s.broken)
end

local why = last_words("user/lib/imap.lua", "* BYE too many connections\r\n")
ok("IMAP: the goodbye's reason", why:find("too many connections", 1, true), why)
why = last_words("user/lib/pop3.lua", "-ERR mailbox in use\r\n")
ok("POP3: the refusal's reason", why:find("mailbox in use", 1, true), why)

if failed > 0 then
  print(("FAIL: %d of %d checks on a mail server's last words"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on a mail server's last words"):format(checks))
