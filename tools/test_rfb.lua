-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The RFB kit on the host (`user/lib/rfb.lua`, `docs/screens.md` step 1):
-- both sides of VNC's protocol, held to what RFC 6143 says without a
-- machine booted.
--
--   build/host/lua tools/test_rfb.lua [control]
--
--   - VNC Authentication's answer: the key handed to DES is the password
--     with each byte's bits reversed, held to a key worked out by hand, and
--     the DES itself is this Mac's OpenSSL's - so the answer is what a real
--     server computes;
--   - keys both ways: every key a code has a keysym for, plain and with
--     Shift, read back by the server's side as that key, and Caps Lock
--     applying to letters only;
--   - the client's handshake against servers of 3.3, 3.7 and 3.8, with no
--     password, with VNC Authentication right and wrong, offering only
--     Apple's sign-in, refusing with a reason - each fed whole and a byte
--     at a time, which must come to the same thing;
--   - every client message the length the server side reads it as.
--
-- A control, named, breaks one thing and must fail: `unreversed` hands DES
-- the password as it is, which is what VNC servers famously do not do.

local control = arg and arg[1]
local failures, checks = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failures = failures + 1
    print("not ok - " .. what)
  end
end

local function hex(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end

-- DES by OpenSSL, the one VNC's servers use: the block under the key.
local function openssl_des(key, data)
  local path = os.tmpname()
  local f = assert(io.open(path, "wb"))

  f:write(data)
  f:close()

  local into = path .. ".out"

  os.execute(("openssl enc -des-ecb -provider legacy -provider default -nopad -K %s -in %s -out %s 2>/dev/null")
             :format(hex(key), path, into))

  local g = io.open(into, "rb")
  local out = g and g:read("a") or ""

  if g then g:close() end
  os.remove(path)
  os.remove(into)
  return out
end

-- "password", each byte's bits reversed, by hand: p 0x70 -> 0x0e, a 0x61 ->
-- 0x86, s 0x73 -> 0xce, w 0x77 -> 0xee, o 0x6f -> 0xf6, r 0x72 -> 0x4e,
-- d 0x64 -> 0x26.
local REVERSED = "0e86ceceeef64e26"
local keys_seen = {}

local crypto = {
  des = function(key, data)
    keys_seen[#keys_seen + 1] = hex(key)
    if control == "unreversed" then key = "password" end
    return openssl_des(key, data)
  end,
}

function use(path)
  if path == "/Kosmos/Kits/crypto" then return crypto end

  local name = path:match("^/Kosmos/Libraries/(.+)$")
  assert(name, "no such library here: " .. path)
  return dofile("user/lib/" .. name)
end

local rfb = use("/Kosmos/Libraries/rfb.lua")

-- VNC Authentication.
do
  local chal = "0123456789abcdef"
  local got = rfb.answer("password", chal)

  check(keys_seen[1] == REVERSED, "the DES key is the password's bits reversed: " .. tostring(keys_seen[1]))
  check(#got == 16 and got == openssl_des(string.char(0x0e, 0x86, 0xce, 0xce, 0xee, 0xf6, 0x4e, 0x26),
                                          chal),
        "the answer is the challenge under the reversed key, by OpenSSL")
  check(rfb.answer("passwordLONGER", chal) == got, "past eight characters a password is not read")
end

-- The clipboard's text both ways.
do
  check(rfb.from_latin1("caf\233\r\nx") == "caf\195\169\nx", "Latin-1 to UTF-8")
  check(rfb.client_cut("ab") == "\6\0\0\0\0\0\0\2ab" and rfb.server_cut("ab") == "\3\0\0\0\0\0\0\2ab",
        "the cut text of each side")
  check(rfb.to_latin1("caf\195\169 \226\130\172") == "caf\233 ?", "UTF-8 to Latin-1")
end

-- Keys both ways.
do
  local both = 0

  for code = 1, 130 do
    for _, shift in ipairs{ false, true } do
      local keysym = rfb.keysym_of_key(code, { shift = shift })

      if keysym then
        local back = rfb.key_of_keysym({}, keysym, true)

        -- Shift and the rest are only modifiers on the server's side; a
        -- printable keysym or a special one names its key.
        -- The keypad's Enter is Return to the server, as a keyboard's is.
        if not rfb.modifier_of_key(code) and keysym ~= 0xff8d then
          check(back == code, ("code %d (%s) as keysym %x came back as %s")
                              :format(code, shift and "shifted" or "plain", keysym, tostring(back)))
          both = both + 1
        end
      end
    end
  end

  check(both > 120, "every key a code has a keysym for went both ways: " .. both)
  check(rfb.keysym_of_key(30, {}) == 0x61 and rfb.keysym_of_key(30, { shift = true }) == 0x41,
        "A is a, and A with Shift")
  check(rfb.keysym_of_key(30, { caps = true }) == 0x41
        and rfb.keysym_of_key(30, { caps = true, shift = true }) == 0x61,
        "Caps Lock turns a letter, and Shift turns it back")
  check(rfb.keysym_of_key(2, { caps = true }) == 0x31, "Caps Lock leaves a digit alone")
  check(rfb.keysym_of_key(28, {}) == 0xff0d and rfb.keysym_of_key(42, {}) == 0xffe1
        and rfb.keysym_of_key(125, {}) == 0xffeb and rfb.keysym_of_key(1, {}) == 0xff1b,
        "Return, Shift, Super and Escape are X's keysyms")

  -- A layout that is not US: ñ where US has a semicolon, é on no key.
  local latam = rfb.layout{ keys = {
    AC10 = { "ñ", "Ñ", "~", "", code = 39, dead = { [4] = true } },
    AD11 = { "´", "¨", "", "", code = 26, dead = { true, true } },
    AB08 = { ",", ";", "", "", code = 51 },
    AD01 = { "q", "Q", "@", "", code = 16 },
    AD03 = { "e", "E", "€", "", code = 18 } } }

  local function types(keysym, code, text, held)
    local c, chars, ev = rfb.key_of_keysym(held or {}, keysym, true, latam)

    check(c == code and chars == text and ev.text == text,
          ("keysym %x typed %q on key %s"):format(keysym, tostring(chars), tostring(c)))
    return ev
  end

  check(types(0xf1, 39, "ñ").base == 0xf1, "ñ's key types ñ alone")
  types(0xd1, 39, "Ñ", { shift = true })
  types(0x3b, 51, ";")
  types(0x40, 16, "@", { altgr = true })
  types(0x20ac, 18, "€")
  types(0x010020ac, 18, "€")
  types(0xe9, 0, "é")
  check(select(2, rfb.key_of_keysym({ ctrl = true }, 0x71, true, latam)) == "\17", "Control Q")

  -- What a key needs held around it, for what reads keys (Linux's window).
  local function needs(keysym, held)
    local out = {}

    for i, m in ipairs(rfb.modifiers_for(held or {}, keysym, latam)) do
      out[i] = m[1] .. (m[2] and "+" or "-")
    end

    return table.concat(out, " ")
  end

  check(needs(0x3b) == "42+", "a ; without Shift needs it on this layout")
  check(needs(0x3b, { shift = true }) == "" and needs(0x2c) == "", "nothing needed when it is right")
  check(needs(0x2c, { shift = true }) == "42-", "a comma sent with Shift lets it go")
  check(needs(0x40, { shift = true }) == "42- 100+", "US Shift 2 is AltGr Q here")
  check(needs(0x3b, { ctrl = true }) == "" and needs(0x51, { caps = true }) == "" and needs(0xe9) == "",
        "Control, Caps Lock and a character on no key left alone")
  check(rfb.key_of_keysym({}, 0x0100d800, true, latam) == nil
        and rfb.key_of_keysym({}, 0xfe51, true, latam) == nil, "what is no character types nothing")

  local function sent(ev, held)
    local out = {}

    for i, k in ipairs(rfb.keysyms_of_event(ev, held or {})) do out[i] = ("%x"):format(k) end
    return table.concat(out, " ")
  end

  check(sent{ code = 39, text = "ñ", base = 0xf1, mods = 0 } == "f1", "ñ sent")
  check(sent{ code = 18, text = "€", base = 0x65, mods = 16 } == "10020ac", "the euro sent")
  check(sent{ code = 26, text = "", dead = true, mods = 0 } == "", "an accent waiting sends nothing")
  check(sent{ code = 22, text = "ú", base = 0x75, mods = 0 } == "fa", "an accent with its letter")
  check(sent{ code = 45, text = "´x", base = 0x78, mods = 0 } == "b4 78", "an accent and a letter apart")
  check(sent({ code = 47, text = "", base = 0x76, mods = 2 }, { ctrl = true }) == "76", "Control V")
  check(sent{ code = 100, mods = 16 } == "fe03" and sent{ code = 100, mods = 4 } == "ffea",
        "AltGr is AltGr only on a layout that has it")
  check(sent{ code = 103, text = "", mods = 0 } == "ff52" and sent{ code = 30 } == "61",
        "an arrow, and an event with no text")

  check(rfb.modifier_of_key(29) == "ctrl" and rfb.modifier_of_key(30) == nil, "which keys are modifiers")
end

-- The client's handshake, against a scripted server: `script` is a list of
-- what the server says, each answered by what the client must send; fed
-- whole, or a byte at a time.
local function talk(password, script, bytewise)
  local hs = rfb.client(password)
  local pending, sent = "", {}

  for _, said in ipairs(script) do
    pending = pending .. said

    local feed = bytewise and 1 or #pending
    local seen = bytewise and "" or nil

    if bytewise then
      -- What has arrived grows a byte at a time; the client takes what it can.
      local buffer, at = "", 1

      while at <= #pending do
        buffer = buffer .. pending:sub(at, at)
        at = at + 1

        local used, reply = hs:take(buffer)

        if not used then return nil, hs, sent end
        if reply ~= "" then sent[#sent + 1] = reply end
        buffer = buffer:sub(used + 1)
      end

      pending = buffer
    else
      while true do
        local used, reply = hs:take(pending:sub(1, feed))

        if not used then return nil, hs, sent end
        if reply ~= "" then sent[#sent + 1] = reply end
        if used == 0 then break end

        pending = pending:sub(used + 1)
        feed = #pending
      end
    end

    local _ = seen
  end

  return hs.server, hs, sent
end

local INIT = string.pack(">I2I2", 800, 600) .. rfb.format_bytes(rfb.NATIVE) .. string.pack(">s4", "Mac")

for _, bytewise in ipairs{ false, true } do
  local how = bytewise and " (a byte at a time)" or ""

  -- 3.3, no password.
  local server, hs, sent = talk(nil, { "RFB 003.003\n", string.pack(">I4", 1), INIT }, bytewise)

  check(server and server.w == 800 and server.h == 600 and server.name == "Mac",
        "3.3 with no password reaches ServerInit" .. how)
  check(sent[1] == "RFB 003.003\n" and sent[2] == "\1", "3.3: the version, then ClientInit shared" .. how)

  -- 3.3, VNC Authentication right.
  local chal = "ABCDEFGHIJKLMNOP"
  server, hs, sent = talk("password", { "RFB 003.003\n", string.pack(">I4", 2) .. chal,
                                        string.pack(">I4", 0), INIT }, bytewise)
  check(server ~= nil, "3.3 with the password reaches ServerInit" .. how)
  check(sent[2] == rfb.answer("password", chal), "3.3: the challenge answered" .. how)

  -- 3.3, the wrong password.
  server, hs = talk("wrong", { "RFB 003.003\n", string.pack(">I4", 2) .. chal, string.pack(">I4", 1) },
                    bytewise)
  check(server == nil and hs.problem == "password", "3.3: a refused password is said as one" .. how)

  -- 3.3, the server refuses outright.
  server, hs = talk(nil, { "RFB 003.003\n", string.pack(">I4", 0) .. string.pack(">s4", "too many") },
                    bytewise)
  check(server == nil and hs.problem == "refused" and hs.why == "too many",
        "3.3: a refusal says the server's reason" .. how)

  -- 3.8 from a Mac: Apple's sign-in and VNC's, the password right.
  server, hs, sent = talk("password", { "RFB 003.889\n", "\2\30\2", chal, string.pack(">I4", 0), INIT },
                          bytewise)
  check(server ~= nil and sent[1] == "RFB 003.008\n" and sent[2] == "\2",
        "3.889 is answered as 3.8, VNC Authentication chosen over Apple's" .. how)

  -- 3.8, Apple's alone.
  server, hs = talk("password", { "RFB 003.889\n", "\1\30" }, bytewise)
  check(server == nil and hs.problem == "apple", "a Mac offering only Apple's sign-in is said so" .. how)

  -- 3.8, the wrong password, with a reason.
  server, hs = talk("nope", { "RFB 003.008\n", "\1\2", chal,
                              string.pack(">I4", 1) .. string.pack(">s4", "Authentication failed") },
                    bytewise)
  check(server == nil and hs.problem == "password" and hs.said == "Authentication failed",
        "3.8: a refused password, and the server's words" .. how)

  -- 3.8, none: a result is still said.
  server = talk(nil, { "RFB 003.008\n", "\1\1", string.pack(">I4", 0), INIT }, bytewise)
  check(server ~= nil, "3.8 with no password reaches ServerInit after its result" .. how)

  -- 3.7, none: no result.
  server = talk(nil, { "RFB 003.007\n", "\1\1", INIT }, bytewise)
  check(server ~= nil, "3.7 with no password reaches ServerInit with no result" .. how)

  -- A password asked for and none given.
  server, hs = talk(nil, { "RFB 003.008\n", "\1\2" }, bytewise)
  check(server == nil and hs.problem == "password", "a password asked for and none kept" .. how)

  -- Not VNC.
  server, hs = talk(nil, { "SSH-2.0-Open\n" }, bytewise)
  check(server == nil and hs.problem == "protocol", "something that is not VNC" .. how)
end

-- Every client message the length the server side reads.
check(#rfb.set_pixel_format(rfb.NATIVE) == rfb.CLIENT_SIZE[0], "SetPixelFormat's length")
check(#rfb.update_request(true, 0, 0, 10, 10) == rfb.CLIENT_SIZE[3], "FramebufferUpdateRequest's length")
check(#rfb.key_event(true, 0x61) == rfb.CLIENT_SIZE[4], "KeyEvent's length")
check(#rfb.pointer_event(1, 5, 6) == rfb.CLIENT_SIZE[5], "PointerEvent's length")
check(#rfb.set_encodings{ rfb.ZRLE, rfb.RAW } == rfb.CLIENT_SIZE[2] + 8, "SetEncodings' length")
check(select(2, string.unpack(">BxI2i4i4", rfb.set_encodings{ rfb.ZRLE, rfb.DESKTOP_SIZE })) == 2,
      "SetEncodings counts its encodings")
do
  local f, truecolour = rfb.read_format(rfb.format_bytes(rfb.NATIVE))

  check(truecolour and f.bpp == 32 and f.rshift == 16 and f.bmax == 255 and not f.big,
        "a format read back from its bytes")
end

if failures > 0 then
  print(("FAIL: %d of %d checks on the RFB kit"):format(failures, checks))
  os.exit(1)
end

print(("PASS: %d checks on the RFB kit - VNC's DES by OpenSSL, keys both ways, the client's "
       .. "handshake against 3.3, 3.7 and 3.8 whole and a byte at a time"):format(checks))
