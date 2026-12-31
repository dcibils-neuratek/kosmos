-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The keyring's `lock` and `login` doors, at the prompt, for the suite
-- `x86-lock-keyring` (`docs/login.md`, L2) and nothing else.
--
--   locktest state                    how the machine stands
--   locktest set <new> [hint...]      a first password
--   locktest unlock <password>
--   locktest change <old> <new> [hint...]
--   locktest remove <password>
--   locktest forgot <new> [hint...]   only in a boot that says lock=forgot
--   locktest measure
--   locktest check <password> <a.b.c.d>   on `login`: held until known
--   locktest at-boot on|off <password>    the person signed in at boot (D18)
--
-- Handed `lock_door` and `login_door` by init only when the boot line says
-- `opt/kosmos/locktest=1`, and only to this file as the image serves it
-- (`locktest_grant`); on a machine in use it is handed nothing. Every run
-- ends with the line `locktest-end`, which is what the suite waits for.

local crypto = use("/Kosmos/Kits/crypto")
local words = use("/Kosmos/Libraries/files.lua").words(args)
local verb = words[1]

local OP = { state = 1, unlock = 2, set = 3, change = 4, remove = 5,
             forgot = 6, measure = 7, check = 8, ["at-boot"] = 9 }
local STATES = { [0] = "none", "sealed", "open" }
local VERDICTS = { [0] = "none", "checking", "right", "wrong", "failed" }
local PULSE_DONE = 0x4c4f434b
local TICKS = 250                 -- TICK_HZ, kernel/kernel.h

local function secret(text)
  local s = crypto.secret()
  if text and not s:add(text) then
    print("locktest: too long")
  end
  return s
end

local function rest(from)
  local t = {}
  for i = from, #words do t[#t + 1] = words[i] end
  return table.concat(t, " ")
end

local function say(r)
  print(("locktest: state %s, verdict %s, tries %d, wait %d, passes %d, memory %d, checks %d%s%s"):format(
    STATES[r.state] or tostring(r.state), VERDICTS[r.verdict] or tostring(r.verdict),
    r.tries, r.wait, r.passes, r.memory_kib, r.checks,
    (r.forgot and ", forgot" or "") .. (r.at_boot and ", at boot" or ""),
    #r.hint > 0 and (", hint " .. r.hint) or ""))
end

local function ipv4(text)
  local a, b, c, d = (text or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return 0 end
  return ((tonumber(a) * 256 + tonumber(b)) * 256 + tonumber(c)) * 256 + tonumber(d)
end

local function finish()
  print("locktest-end")
end

if verb == "check" then
  if not login_door then
    print("locktest: this program has no access to the login door")
    return finish()
  end

  local r, why = secret(words[2]):send(login_door, OP.check, { from = ipv4(words[3]) })
  if not r then
    print("locktest: " .. tostring(why))
  elseif r.error == 0 then
    print("locktest: right")
  elseif r.error == 11 then
    print(("locktest: wrong, tries %d, wait %d"):format(r.tries, r.wait))
  else
    print(("locktest: error %d, tries %d, wait %d"):format(r.error, r.tries, r.wait))
  end
  return finish()
end

if not lock_door then
  print("locktest: this program has no access to the lock door")
  return finish()
end

local op = OP[verb or ""]
if op == nil or op == OP.check then
  print("usage: locktest state | set | unlock | change | remove | forgot | measure | check | at-boot")
  return finish()
end

if op == OP.state then
  local r, why = secret():send(lock_door, OP.state)
  if r then say(r) else print("locktest: " .. tostring(why)) end
  return finish()
end

local ep = sys.endpoint()
local options = { notify = ep }
local s

if op == OP.unlock or op == OP.remove then
  s = secret(words[2])
elseif op == OP["at-boot"] then
  s = secret(words[3])
  options.at_boot = words[2] == "on"
elseif op == OP.change then
  s = secret(words[2])
  options.fresh, options.hint = secret(words[3]), rest(4)
elseif op == OP.set or op == OP.forgot then
  s = secret()
  options.fresh, options.hint = secret(words[2]), rest(3)
else
  s = secret()
end

local r, why = s:send(lock_door, op, options)
if not r then
  print("locktest: " .. tostring(why))
  return finish()
end

if r.error ~= 0 then
  print(("locktest: error %d, tries %d, wait %d"):format(r.error, r.tries, r.wait))
  return finish()
end

print("locktest: taken")

-- The pulse, within two minutes: Argon2id's 64 MiB under TCG takes seconds.
local news = sys.receive(ep, false, 120 * TICKS)
if type(news) == "table" and news.pulse and news.code == PULSE_DONE then
  print(("locktest: pulsed, %d checks"):format(news.value))
else
  print("locktest: no pulse")
end

r, why = secret():send(lock_door, OP.state)
if r then say(r) else print("locktest: " .. tostring(why)) end
if op == OP.measure and r then
  print(("locktest: a check takes %d ms"):format(r.check_ms))
end
finish()
