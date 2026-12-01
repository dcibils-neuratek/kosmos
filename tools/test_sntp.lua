-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a time server says, checked on this computer with no network.
--
-- `user/lib/sntp.lua` is the packet and the arithmetic of RFC 4330
-- (`docs/timesync.md`). Here a question is built and read back, answers
-- are built by hand as a server would send them, and every check the
-- library makes is made to fail once.
--
--   build/host/lua tools/test_sntp.lua

local sntp = dofile("user/lib/sntp.lua")

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

local function near(a, b, within) return a and b and math.abs(a - b) <= within end

local function hex(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end

-- A moment as a person reads it, in UTC, from the host's own calendar.
local function utc(t) return os.date("!%Y-%m-%d %H:%M:%S", math.floor(t)) end

------------------------------------------------------------ the two epochs

-- 1970 is 2208988800 seconds after 1900: 0x83AA7E80.
check(sntp.EPOCH_1900 == 0x83AA7E80, "1970 is 0x83AA7E80 seconds after 1900")
check(hex(sntp.stamp(0)) == "83aa7e8000000000", "1970 as NTP time: " .. hex(sntp.stamp(0)))
check(sntp.unix(sntp.stamp(0)) == 0, "and back")

-- A fraction is a 32-bit binary fraction: a half is 0x80000000.
check(hex(sntp.stamp(0.5)) == "83aa7e8080000000", "half a second: " .. hex(sntp.stamp(0.5)))
check(sntp.seconds(string.pack(">I4I4", 0x83AA7E80, 0x40000000)) == 0.25,
      "a quarter of a second read")

-- Today, to the microsecond and back.
local NOW = 1796126400.123456     -- 1 December 2026, 12:00:00.123456 UTC
check(utc(NOW) == "2026-12-01 12:00:00", "the moment the test uses: " .. utc(NOW))
check(near(sntp.seconds(sntp.stamp(NOW)), NOW, 1e-6), "today to the microsecond and back")

local whole, frac = sntp.unix(sntp.stamp(NOW))
check(whole == 1796126400 and near(frac, 0.123456, 1e-6), "the whole seconds and the fraction apart")

-- RFC 4330 section 3: with the top bit set the time is in era 0, from
-- 1968-01-20 03:14:08 UTC; with it clear, in era 1, from 2036.
check(utc(sntp.unix(string.pack(">I4I4", 0x80000000, 0))) == "1968-01-20 03:14:08",
      "the top bit set is era 0's first moment the rule reads: "
      .. utc(sntp.unix(string.pack(">I4I4", 0x80000000, 0))))
check(utc(sntp.unix(string.pack(">I4I4", 0xFFFFFFFF, 0))) == "2036-02-07 06:28:15",
      "era 0's last second")

-- Era 1's first second is NTP seconds 0 with a fraction, since all zero
-- means "not set"; and 2^32 - 2208988800 = 2085978496.
check(sntp.unix(string.pack(">I4I4", 0, 1)) == 2085978496
      and utc(2085978496) == "2036-02-07 06:28:16", "era 1 begins 2036-02-07 06:28:16")
check(utc(sntp.unix(string.pack(">I4I4", 0x7FFFFFFF, 0))) == "2104-02-26 09:42:23",
      "era 1, as far as the rule reads it: "
      .. utc(sntp.unix(string.pack(">I4I4", 0x7FFFFFFF, 0))))

-- Written past 2036, read back as the same moment.
local LATER = 2100000000          -- 2036-07-18
check(string.unpack(">I4", sntp.stamp(LATER)) == LATER + sntp.EPOCH_1900 - 4294967296,
      "a moment past 2036 is written modulo 2^32")
check(sntp.unix(sntp.stamp(LATER)) == LATER, "and read back across the wrap")

check(sntp.unix(string.rep("\0", 8)) == nil, "all zero is no time")

------------------------------------------------------------ the question

local stamp = sntp.stamp(NOW)
local ask = sntp.request(stamp)

check(#ask == 48, "a question is 48 bytes")
check(ask:byte(1) == 0x23, ("LI 0, version 4, client mode: 0x23, got 0x%02x"):format(ask:byte(1)))
check(ask:sub(2, 40) == string.rep("\0", 39), "every field before the transmit stamp is zero")
check(ask:sub(41, 48) == stamp, "the transmit stamp is ours")

local q = sntp.decode(ask)
check(q and q.mode == sntp.CLIENT and q.version == 4 and q.transmit
      and near(q.transmit, NOW, 1e-6), "the question reads back as itself")

check(not pcall(sntp.request, "short"), "a stamp that is not 8 bytes is refused")

------------------------------------------------------------ an answer

--
-- An answer as a stratum 2 server sends one, built field by field: the
-- client's clock is 100 seconds slow, the way out takes 40 ms and the way
-- back 60, and the server holds it 1 ms.
--
local function answer(fields)
  local f = setmetatable(fields or {}, { __index = {
    leap = 0, version = 4, mode = 4, stratum = 2, poll = 6, precision = -23,
    delay = 0x00000800, dispersion = 0x00001000, ref_id = "\192\168\1\1",
    reference = sntp.stamp(NOW + 99.5), originate = stamp,
    receive = sntp.stamp(NOW + 100.04), transmit = sntp.stamp(NOW + 100.041),
  } })

  return string.pack(">BBbbI4I4c4c8c8c8c8",
                     (f.leap << 6) | (f.version << 3) | f.mode, f.stratum, f.poll,
                     f.precision, f.delay, f.dispersion, f.ref_id, f.reference,
                     f.originate, f.receive, f.transmit)
end

local r = sntp.decode(answer())

check(r and r.leap == 0 and r.version == 4 and r.mode == 4 and r.stratum == 2
      and r.poll == 6 and r.precision == -23, "the header read")
check(r.root_delay == 0x800 / 65536 and r.root_dispersion == 0x1000 / 65536,
      "root delay and dispersion are 16.16 seconds")
check(r.ref_id == "\192\168\1\1", "the reference id is four bytes")
check(near(r.receive, NOW + 100.04, 1e-6) and near(r.transmit, NOW + 100.041, 1e-6),
      "the server's two times")
check(sntp.check(r, stamp) == true, "a good answer is believed")

-- Signed root delay: 0xFFFF8000 is minus half a second.
check(sntp.decode(answer({ delay = 0xFFFF8000 })).root_delay == -0.5, "a negative root delay")

-- An authenticator after the 48 bytes is ignored; fewer than 48 is not an answer.
check(sntp.decode(answer() .. string.rep("\1", 20)) ~= nil, "bytes past 48 are let be")
check(sntp.decode(answer():sub(1, 47)) == nil, "47 bytes are not an answer")
check(sntp.decode(nil) == nil, "nothing is not an answer")

------------------------------------------------------------ the arithmetic

-- RFC 4330 section 5, with the answer above: T1 = NOW, T4 = NOW + 0.101 by
-- our clock. The way out 40 ms, held 1 ms, the way back 60 ms: the delay
-- is 100 ms, and the offset 100 s less half the 20 ms the two ways differ
-- by, which is the error the formula admits to.
local offset, delay = sntp.offset(NOW, r.receive, r.transmit, NOW + 0.101)
check(near(delay, 0.100, 1e-5), ("the round trip is 100 ms: %.6f"):format(delay))
check(near(offset, 99.990, 1e-5), ("the clock is 99.99 s slow: %.6f"):format(offset))

-- Symmetric ways, a clock 100 s slow: exactly 100.
offset, delay = sntp.offset(0, 100.1, 100.2, 0.3)
check(near(offset, 100, 1e-9) and near(delay, 0.2, 1e-9), "symmetric: 100 s slow, 200 ms")

-- A clock that is right: nought.
offset, delay = sntp.offset(10, 11, 11.5, 12.5)
check(offset == 0 and delay == 2, "a clock that is right is off by nought")

-- A clock that is fast reads negative.
offset = sntp.offset(1000, 940.05, 940.06, 1000.11)
check(near(offset, -60, 1e-9), ("a minute fast is -60: %.6f"):format(offset))

------------------------------------------------------------ the checks, failing

local function refused(fields, why, kiss)
  local ok, reason, code = sntp.check(sntp.decode(answer(fields)), stamp)

  check(ok == nil and reason == why and code == kiss,
        ("refused with %q, got %s"):format(why, tostring(reason)))
end

refused({ mode = 3 }, "that was not a time server's answer")
refused({ mode = 5 }, "that was not a time server's answer")
refused({ version = 2 }, "the time server answered in version 2")
refused({ originate = sntp.stamp(NOW + 1) }, "that answer was not to our question")
refused({ stratum = 0, ref_id = "RATE" }, "the time server refused (RATE)", "RATE")
refused({ stratum = 0, ref_id = "DENY" }, "the time server refused (DENY)", "DENY")
refused({ stratum = 16 }, "the time server's stratum is 16")
refused({ leap = 3 }, "the time server's own clock is not set")
refused({ transmit = string.rep("\0", 8) }, "the time server sent no time")

-- Leap indicators 1 and 2 only warn of a leap second; the time is good.
check(sntp.check(sntp.decode(answer({ leap = 1 })), stamp) == true, "a leap second coming is fine")
check(sntp.check(sntp.decode(answer({ version = 3 })), stamp) == true, "a version 3 server is fine")

if failed == 0 then
  print(("PASS: %d checks on SNTP (the 1900 and 1970 epochs, the 2036 wrap "
         .. "both ways, the question, an answer field by field, RFC 4330's "
         .. "offset and delay, and every refusal)."):format(checks))
else
  print(("FAIL: %d of %d checks"):format(failed, checks))
  os.exit(1)
end
