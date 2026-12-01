-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a time server says, in and out of its 48 bytes: SNTP, RFC 4330
-- (`docs/timesync.md`).
--
--   local sntp = use("/Kosmos/Libraries/sntp.lua")
--   local stamp = sntp.stamp(now)              -- 8 bytes: when we asked
--   local ask = sntp.request(stamp)            -- 48 bytes, to port 123
--   local r, why = sntp.decode(reply)          -- the fields, or nil and why
--   local ok, why = sntp.check(r, stamp)       -- an answer to our question?
--   local offset, delay = sntp.offset(t1, r.receive, r.transmit, t4)
--
-- Only the packet and the arithmetic. Who sends it, when, from which
-- port, and what is done with the answer belong to the program that asks
-- (`docs/timesync.md`, *Who asks*); nothing here touches the network or
-- the clock, which is what lets `tools/test_sntp.lua` hold every line of
-- it on the Mac.
--
-- **Times are seconds since 1970, as numbers with a fraction.** A double
-- carries 53 bits, which at today's 1.8 billion seconds leaves the
-- fraction good to about a quarter of a microsecond - finer than a reply
-- that crossed a network can be trusted to anyway.
--
-- **NTP counts from 1900 in 32 bits, and the count runs out on 7 February
-- 2036.** RFC 4330 section 3 says how to read it across that: a seconds
-- field whose top bit is set is in 1968-2036, and one whose top bit is
-- clear is in 2036-2104. `unix` follows that rule and `stamp` writes the
-- seconds modulo 2^32, which is the same rule the other way.
--

local sntp = {}

-- Seconds from 1 January 1900 to 1 January 1970: 70 years, 17 of them leap.
sntp.EPOCH_1900 = 2208988800

sntp.PORT = 123
sntp.BYTES = 48

-- The modes a packet says it is (RFC 4330 section 4).
sntp.CLIENT = 3
sntp.SERVER = 4
sntp.BROADCAST = 5

-- The header, the five numbers after it, and the four timestamps, each as
-- its 8 bytes: big-endian throughout, as the network sends it.
local LAYOUT = ">BBbbI4I4c4c8c8c8c8"

local TWO_32 = 4294967296

--
-- **Eight bytes of NTP time into seconds since 1970**: the whole seconds
-- and the fraction, apart, so a caller that wants them exact has them.
-- Nil for an all-zero stamp, which in a reply means "not set".
--
function sntp.unix(bytes)
  local secs, frac = string.unpack(">I4I4", bytes)

  if secs == 0 and frac == 0 then return nil end

  -- Era 0 when the top bit is set (1968-2036), era 1 when it is clear.
  if secs & 0x80000000 ~= 0 then
    secs = secs - sntp.EPOCH_1900
  else
    secs = secs + TWO_32 - sntp.EPOCH_1900
  end

  return secs, frac / TWO_32
end

-- The same, as one number.
function sntp.seconds(bytes)
  local secs, frac = sntp.unix(bytes)

  if not secs then return nil end

  return secs + frac
end

--
-- **Seconds since 1970 into eight bytes of NTP time**, a fraction
-- allowed. The seconds are written modulo 2^32, which past 2036 is era 1
-- and reads back through `unix` as the same moment.
--
function sntp.stamp(unix)
  local whole = math.floor(unix)
  local frac = math.floor((unix - whole) * TWO_32)

  if frac >= TWO_32 then frac = TWO_32 - 1 end

  return string.pack(">I4I4", (whole + sntp.EPOCH_1900) % TWO_32, frac)
end

--
-- **The question**: 48 bytes, version 4, client mode, and every field
-- zero but the transmit timestamp (RFC 4330 section 5). `stamp` is the
-- 8 bytes that go there - `sntp.stamp` of now, or eight random bytes,
-- which RFC 4330 allows since the server only copies them back - and the
-- reply's originate must equal them (`check`).
--
function sntp.request(stamp)
  assert(type(stamp) == "string" and #stamp == 8, "a stamp is 8 bytes")

  local zero = string.rep("\0", 8)

  -- LI 0, VN 4, Mode 3: 00 100 011.
  return string.pack(LAYOUT, (0 << 6) | (4 << 3) | sntp.CLIENT, 0, 0, 0, 0, 0,
                     "\0\0\0\0", zero, zero, zero, stamp)
end

--
-- **An answer, read.** Nil and a reason when it is not 48 bytes or more
-- (a server may add an authenticator after them, which is ignored here).
--
-- The timestamps come back twice: as seconds since 1970 (`receive`,
-- `transmit`, ...; nil when the server left them zero) and as the 8 bytes
-- they were (`originate_bytes`, ...), because `check` compares bytes.
--
function sntp.decode(bytes)
  if type(bytes) ~= "string" or #bytes < sntp.BYTES then
    return nil, "a time server's answer is 48 bytes"
  end

  local first, stratum, poll, precision, delay, dispersion, ref_id,
        reference, originate, receive, transmit = string.unpack(LAYOUT, bytes)

  return {
    leap = first >> 6,
    version = (first >> 3) & 7,
    mode = first & 7,
    stratum = stratum,
    poll = poll,
    precision = precision,

    -- Signed 16.16 and unsigned 16.16 seconds (RFC 4330 section 4).
    root_delay = (delay >= 0x80000000 and delay - TWO_32 or delay) / 65536,
    root_dispersion = dispersion / 65536,

    -- Four bytes: a stratum 1 server's source ("GPS", "PPS"), an upstream
    -- server's address, or - at stratum 0 - the kiss code (`check`).
    ref_id = ref_id,

    reference = sntp.seconds(reference),
    originate = sntp.seconds(originate),
    receive = sntp.seconds(receive),
    transmit = sntp.seconds(transmit),

    originate_bytes = originate,
    receive_bytes = receive,
    transmit_bytes = transmit,
  }
end

--
-- **Is this an answer to what we asked, and one to believe?** RFC 4330
-- section 5's checks, each with the reason a person would be shown:
--
-- - from a server (mode 4), in version 3 or 4;
-- - with the stamp we sent copied back, which keeps out a reply nobody
--   asked for - anyone not on the path has to guess eight bytes;
-- - a transmit time that is set;
-- - a server that says it is synchronised: leap indicator 3 means its own
--   clock is not, and stratum 0 is a "kiss of death", a refusal whose
--   four-letter code is in `ref_id`. `kiss` is that code, so the caller
--   can stop asking a server that said DENY or RSTR and wait longer after
--   RATE, as section 8 requires.
--
-- True, or nil, the reason and the kiss code when there is one.
--
function sntp.check(r, stamp)
  if r.mode ~= sntp.SERVER then
    return nil, "that was not a time server's answer"
  end

  if r.version < 3 or r.version > 4 then
    return nil, ("the time server answered in version %d"):format(r.version)
  end

  if r.originate_bytes ~= stamp then
    return nil, "that answer was not to our question"
  end

  if r.stratum == 0 then
    local kiss = r.ref_id:gsub("%z+$", "")

    return nil, ("the time server refused (%s)"):format(kiss), kiss
  end

  if r.stratum > 15 then
    return nil, ("the time server's stratum is %d"):format(r.stratum)
  end

  if r.leap == 3 then
    return nil, "the time server's own clock is not set"
  end

  if not r.transmit then
    return nil, "the time server sent no time"
  end

  return true
end

--
-- **How far our clock is from the server's, and how long the question
-- took** (RFC 4330 section 5):
--
--   delay  = (T4 - T1) - (T3 - T2)
--   offset = ((T2 - T1) + (T3 - T4)) / 2
--
-- T1 is when we sent, T2 when the server received, T3 when it sent back,
-- T4 when we received; T1 and T4 are by our clock, T2 and T3 by its. The
-- offset is what to add to our clock to agree with the server's, assuming
-- the way there took as long as the way back.
--
function sntp.offset(t1, t2, t3, t4)
  return ((t2 - t1) + (t3 - t4)) / 2, (t4 - t1) - (t3 - t2)
end

return sntp
