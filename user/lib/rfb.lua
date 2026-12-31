-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **The RFB kit**: VNC's protocol, both sides of it (`docs/screens.md`,
-- step 1).
--
--   local rfb = use("/Kosmos/Libraries/rfb.lua")
--   rfb.version(text)                     -> major, minor, or nil
--   rfb.format_bytes(f)                   a pixel format's sixteen bytes
--   rfb.read_format(bytes, at)            -> the table, from sixteen bytes
--   rfb.answer(password, challenge)       VNC Authentication's sixteen bytes
--   rfb.key_of_keysym(held, keysym, down) -> a keyboard's code and characters
--   rfb.layout(keys)                      -> a keyboard layout, for the last argument above
--   rfb.keysym_of_key(code, held)         -> an X keysym, for a key's code
--   rfb.keysyms_of_event(ev, held)        -> the keysyms a `rawkey` event is sent as
--   rfb.client_init(shared)  rfb.set_pixel_format(f)  rfb.set_encodings(list)
--   rfb.update_request(incremental, x, y, w, h)
--   rfb.key_event(down, keysym)   rfb.pointer_event(mask, x, y)
--   rfb.server_init(w, h, f, name)  rfb.update_header(n)
--   rfb.rect_header(x, y, w, h, encoding)
--   rfb.CLIENT_SIZE[kind]                 a client message's fixed length
--   rfb.client(password)                  the client's handshake, a step at a time
--
-- **Taken out of `vncd`**, which used to be the one place RFB lived: a
-- server's half of the messages, its pixel format, VNC Authentication's
-- DES and a viewer's keysyms turned into a keyboard's keys. Remote Screen
-- is the other side of the same conversation, and a second copy of RFB is
-- the defect `CLAUDE.md`'s premise names - so what both sides say is here,
-- and `vncd` keeps only being a server and Remote Screen only being a
-- window.
--
-- **What is not here, and why**: the bytes of a picture. A rectangle's
-- pixels go from the network's ring into a region, through the Compression
-- Kit's inflater and the Graphics Kit's tile reader into a surface, all in
-- C (`conn:read_into`, `zstream:inflate`, `surface:zrle_decode`,
-- `surface:unpack`) - this file reads twelve bytes of each rectangle's
-- header and says what they mean.
--
-- **RFB is RFC 6143.** Versions 3.3, 3.7 and 3.8 differ only in the
-- handshake - who chooses the security, and whether its result is said -
-- and every server that matters speaks one of them: TigerVNC and RealVNC
-- 3.8, macOS's Screen Sharing 3.889 (which is 3.8 with Apple's own types
-- offered beside), QEMU 3.8, and `vncd` 3.3.

local rfb = {}

local crypto = use("/Kosmos/Kits/crypto")

-- Encodings, as SetEncodings and each rectangle number them.
rfb.RAW, rfb.COPYRECT, rfb.ZRLE = 0, 1, 16
rfb.DESKTOP_SIZE = -223           -- a pseudo-encoding: the screen changed size

-- Security types.
rfb.NONE, rfb.VNC_AUTH, rfb.APPLE = 1, 2, 30

-- Client to server, by type, and how long each is when it is fixed - a
-- SetEncodings and a ClientCutText say more after these.
rfb.CLIENT_SIZE = { [0] = 20, [2] = 4, [3] = 10, [4] = 8, [5] = 6, [6] = 8 }

-- This surface's own pixel: 32 bits, little-endian, red at 16. What `vncd`
-- serves unless asked otherwise, and what Remote Screen asks a server for,
-- which makes every pixel that arrives a copy.
rfb.NATIVE = { bpp = 32, depth = 24, big = false, rmax = 255, gmax = 255,
               bmax = 255, rshift = 16, gshift = 8, bshift = 0 }

-- Text as the protocol's cut text has it, Latin-1 with "?" for what that
-- has no letter for, and as Kosmos has it, UTF-8. Lines end in "\n".
function rfb.to_latin1(text)
  return (text:gsub(utf8.charpattern, function(c)
    if #c == 1 then return nil end

    local ok, code = pcall(utf8.codepoint, c)

    return ok and code < 256 and string.char(code) or "?"
  end):gsub("\r\n", "\n"))
end

function rfb.from_latin1(text)
  return (text:gsub("[\128-\255]", function(c) return utf8.char(c:byte()) end)
              :gsub("\r\n", "\n"))
end

-- "RFB 003.008\n" -> 3, 8; nil for anything that is not a version.
function rfb.version(text)
  local major, minor = tostring(text):match("^RFB (%d%d%d)%.(%d%d%d)\n")

  if not major then return nil end

  return tonumber(major), tonumber(minor)
end

function rfb.format_bytes(f)
  return string.pack(">BBBBI2I2I2BBBxxx", f.bpp, f.depth, f.big and 1 or 0, 1,
                     f.rmax, f.gmax, f.bmax, f.rshift, f.gshift, f.bshift)
end

-- A pixel format from its sixteen bytes at `at`: the table, and whether it
-- is true colour - the only kind either side here speaks.
function rfb.read_format(bytes, at)
  local bpp, depth, big, truecolour, rmax, gmax, bmax, rs, gs, bs =
    string.unpack(">BBBBI2I2I2BBB", bytes, at or 1)

  return { bpp = bpp, depth = depth, big = big ~= 0, rmax = rmax, gmax = gmax,
           bmax = bmax, rshift = rs, gshift = gs, bshift = bs }, truecolour ~= 0
end

--
-- **VNC Authentication**: the challenge under DES, the key being the
-- password's first eight bytes with each byte's bits reversed - the one
-- quirk of VNC's DES - block by block. Both sides compute it: `vncd` to
-- compare, Remote Screen to answer. The cipher is the Crypto Kit's, in C.
-- Weak, as `vncd` says: eight characters and a cipher broken since 1998.
--
function rfb.answer(pass, chal)
  local key = {}

  for i = 1, 8 do
    local b, r = pass:byte(i) or 0, 0

    for _ = 1, 8 do
      r = (r << 1) | (b & 1)
      b = b >> 1
    end

    key[i] = string.char(r)
  end

  return crypto.des(table.concat(key), chal)
end

--------------------------------------------------------------------------
-- Keys, both ways.
--
-- An X keysym - which is what RFB sends - and a keyboard's code, evdev's
-- numbering, as `hal/keys.c` and every `rawkey` event number them. The US
-- layout, as the kernel's table is: one table of rows here, read both ways,
-- so the two directions cannot disagree.
--------------------------------------------------------------------------

local CODE_OF = {}              -- a printable keysym -> its key's code
local PLAIN, SHIFTED = {}, {}   -- a key's code -> its keysym, and with Shift

do
  local rows = {
    { "1234567890-=", "!@#$%^&*()_+", 2 },
    { "qwertyuiop[]", "QWERTYUIOP{}", 16 },
    { "asdfghjkl;'`", 'ASDFGHJKL:"~', 30 },
    { "zxcvbnm,./", "ZXCVBNM<>?", 44 },
  }

  for _, r in ipairs(rows) do
    for i = 1, #r[1] do
      local code = r[3] + i - 1

      CODE_OF[r[1]:byte(i)] = code
      CODE_OF[r[2]:byte(i)] = code
      PLAIN[code], SHIFTED[code] = r[1]:byte(i), r[2]:byte(i)
    end
  end

  CODE_OF[("\\"):byte(1)], CODE_OF[("|"):byte(1)], CODE_OF[32] = 43, 43, 57
  PLAIN[43], SHIFTED[43] = ("\\"):byte(1), ("|"):byte(1)
  PLAIN[57], SHIFTED[57] = 32, 32
end

-- A key that is not a character: its code, and its character or its
-- sequence (`n`, the number before the final, and `final`; `ss3` for F1-F4).
local SPECIAL = {
  [0xff08] = { code = 14, char = 8 },   [0xff09] = { code = 15, char = 9 },
  [0xff0d] = { code = 28, char = 10 },  [0xff8d] = { code = 28, char = 10 },
  [0xff1b] = { code = 1, char = 27 },
  [0xff50] = { code = 102, n = 0, final = "H" }, [0xff57] = { code = 107, n = 0, final = "F" },
  [0xff51] = { code = 105, n = 0, final = "D" }, [0xff52] = { code = 103, n = 0, final = "A" },
  [0xff53] = { code = 106, n = 0, final = "C" }, [0xff54] = { code = 108, n = 0, final = "B" },
  [0xff55] = { code = 104, n = 5, final = "~" }, [0xff56] = { code = 109, n = 6, final = "~" },
  [0xff63] = { code = 110, n = 2, final = "~" }, [0xffff] = { code = 111, n = 3, final = "~" },
  [0xffbe] = { code = 59, n = 0, final = "P", ss3 = true },
  [0xffbf] = { code = 60, n = 0, final = "Q", ss3 = true },
  [0xffc0] = { code = 61, n = 0, final = "R", ss3 = true },
  [0xffc1] = { code = 62, n = 0, final = "S", ss3 = true },
  [0xffc2] = { code = 63, n = 15, final = "~" }, [0xffc3] = { code = 64, n = 17, final = "~" },
  [0xffc4] = { code = 65, n = 18, final = "~" }, [0xffc5] = { code = 66, n = 19, final = "~" },
  [0xffc6] = { code = 67, n = 20, final = "~" }, [0xffc7] = { code = 68, n = 21, final = "~" },
  [0xffc8] = { code = 87, n = 23, final = "~" }, [0xffc9] = { code = 88, n = 24, final = "~" },
}

-- The modifiers, by keysym: their codes, and which one each is.
local MODIFIER = {
  [0xffe1] = { 42, "shift" }, [0xffe2] = { 54, "shift" },
  [0xffe3] = { 29, "ctrl" },  [0xffe4] = { 97, "ctrl" },
  [0xffe9] = { 56, "alt" },   [0xffea] = { 100, "alt" },
  [0xffeb] = { 125, "super" }, [0xffec] = { 126, "super" },
  [0xffe7] = { 125, "super" }, [0xffe8] = { 126, "super" },   -- Meta: a Mac's Command
  [0xffe5] = { 58, "caps" },
  [0xfe03] = { 100, "altgr" },
}

-- A character's keysym and back: itself up to 0xFF, X's Unicode range past
-- it, and the euro's own older number.
local EURO = 0x20ac

local function keysym_of(cp)
  if cp >= 0x20 and cp <= 0x7e or cp >= 0xa0 and cp <= 0xff then return cp end
  if cp >= 0x100 and cp <= 0x10ffff then return 0x01000000 | cp end
end

local function codepoint_of(keysym)
  if keysym_of(keysym) == keysym or keysym == EURO then return keysym end

  local cp = keysym & 0xffffff

  if keysym >> 24 == 1 and cp >= 0xa0 and cp <= 0x10ffff
     and not (cp >= 0xd800 and cp <= 0xdfff) then
    return cp
  end
end

--
-- A layout as `key_of_keysym` takes it, from what each key types
-- (`keyboard.keys(name)`): each character's key, the level needing the
-- fewest modifiers first, and what each key types alone.
--
function rfb.layout(keys)
  local layout = { code = {}, base = {} }

  for level = 1, 4 do
    for _, key in pairs(keys.keys) do
      local text = key[level]

      if text and text ~= "" and not (key.dead and key.dead[level]) then
        local cp = utf8.codepoint(text)
        local was = layout.code[cp]

        -- Two keys may type one character at the same level: the lower code.
        if not was or was.level == level and key.code < was.code then
          layout.code[cp] = { code = key.code, level = level }
        end

        if level == 1 then layout.base[key.code] = cp end
      end
    end
  end

  return layout
end

-- The modifiers held, as a key event numbers them (`keymap.h`).
local function mods_of(held)
  return (held.shift and 1 or 0) | (held.ctrl and 2 or 0) | (held.alt and 4 or 0)
         | (held.super and 8 or 0) | (held.altgr and 16 or 0) | (held.caps and 32 or 0)
end

rfb.mods_of = mods_of

-- The other way: a code to the keysym a viewer sends for it. A special
-- key's first keysym wins (Return over the keypad's Enter), and Super is
-- sent as Super, which a Mac's server takes as Command.
local KEYSYM_OF = {}

do
  local function keep(keysym, code)
    if not KEYSYM_OF[code] or keysym < KEYSYM_OF[code] then KEYSYM_OF[code] = keysym end
  end

  for keysym, s in pairs(SPECIAL) do keep(keysym, s.code) end

  for _, pair in ipairs{ { 0xffe1, 42 }, { 0xffe2, 54 }, { 0xffe3, 29 }, { 0xffe4, 97 },
                         { 0xffe9, 56 }, { 0xffea, 100 }, { 0xffeb, 125 }, { 0xffec, 126 },
                         { 0xffe5, 58 } } do
    KEYSYM_OF[pair[2]] = pair[1]
  end

  KEYSYM_OF[96] = 0xff8d                                  -- the keypad's Enter
end

-- `ESC [ n ; m final`, as `sequence_of` in `hal/keys.c` writes it.
local function sequence(n, m, final, ss3)
  if ss3 and m == 1 then return "\27O" .. final end
  if n == 0 and m > 1 then n = 1 end

  return "\27[" .. (n > 0 and tostring(n) or "") .. (m > 1 and (";" .. m) or "") .. final
end

--
-- **A viewer's key, as a keyboard's** (`vncd`'s): the key's code for the
-- event, and the characters the kernel's own table and xterm's sequences
-- make of it, so the desktop cannot tell them apart. For a printable key
-- the keysym is its character already, the viewer having applied Shift;
-- otherwise the kernel's sequences - xterm's, with a modifier number of 1
-- plus 1 for Shift, 2 for Alt and 4 for Control - and Control with a letter
-- its control character. `held` is the viewer's own modifiers, kept by the
-- caller between keys, since a viewer sends them as keys.
--
-- `layout` is this machine's (`rfb.layout`), US without one. A character no
-- key of it types is still typed, with a code of 0. The third result is what
-- the key event carries for a printable key: `text`, `base` and `mods`.
--
function rfb.key_of_keysym(held, keysym, down, layout)
  local mod = MODIFIER[keysym]

  if mod then
    local was = held[mod[2]]

    if mod[2] == "caps" then
      if down then held.caps = not held.caps end
    else
      held[mod[2]] = down
    end

    -- Super tapped alone, released with nothing pressed while it was held,
    -- is its own sequence: the kernel's, which opens the menu.
    if mod[2] == "super" then
      if down then held.super_used = false
      elseif was and not held.super_used then return mod[1], "\27[1;9~" end
    end

    return mod[1], ""
  end

  if held.super then held.super_used = true end

  local m = 1 + (held.shift and 1 or 0) + (held.alt and 2 or 0) + (held.ctrl and 4 or 0)
            + (held.super and 8 or 0)
  local special = SPECIAL[keysym]

  if special then
    if not down then return special.code, "" end

    if special.final then return special.code, sequence(special.n, m, special.final, special.ss3) end
    if keysym == 0xff09 and held.shift and not held.ctrl and not held.super then
      return special.code, "\27[Z"
    end

    -- Tab, Enter and the rest held with Super: Super+Tab is the switcher's.
    if held.super then
      return special.code, ("\27[27;%d;%d~"):format(held.alt and 11 or 9, special.char)
    end

    return special.code, string.char(special.char)
  end

  local c = codepoint_of(keysym)

  if not c then return nil end

  local code, base

  if layout then
    code = layout.code[c] and layout.code[c].code or 0
    base = layout.base[code]
  else
    code = CODE_OF[c] or 0
    base = PLAIN[code]
  end

  local ev = { text = "", base = base or c, mods = mods_of(held) }

  if not down then return code, "", ev end

  if held.caps and c >= 0x61 and c <= 0x7a and not held.shift then c = c - 32 end

  -- A character with Super, as the kernel makes it (`hal_key_super`): xterm's
  -- `ESC [ 27 ; m ; c ~`, Alt in `m` and Shift already in `c`.
  if held.super then
    return code, ("\27[27;%d;%d~"):format(held.alt and 11 or 9, c), ev
  end

  if held.ctrl then
    local lower = (c >= 0x41 and c <= 0x5a) and c + 32 or c

    if lower >= 0x61 and lower <= 0x7a then return code, string.char(lower - 0x60), ev end

    return code, sequence(c, m, "u"), ev
  end

  ev.text = utf8.char(c)

  return code, ev.text, ev
end

--
-- **The modifiers a character's key needs** on this machine's `layout` and
-- the viewer does not hold, or holds and must not: a list of { code, down }
-- to send before the key and undo after it. Empty for a key held with
-- Control, Alt or Super, and for a letter under Caps Lock. What reads keys
-- rather than characters, Linux in its window, needs them.
--
function rfb.modifiers_for(held, keysym, layout)
  local c = codepoint_of(keysym)
  local key = layout and c and layout.code[c]

  if not key or held.ctrl or held.alt or held.super then return {} end
  if held.caps and utf8.char(c):match("%a") then return {} end

  local out = {}
  local shift, altgr = key.level % 2 == 0, key.level > 2

  if shift ~= (held.shift or false) then out[#out + 1] = { 42, shift } end
  if altgr ~= (held.altgr or false) then out[#out + 1] = { 100, altgr } end

  return out
end

--
-- **A key, as a viewer sends it** (Remote Screen's): the keysym for a
-- keyboard's code, with Shift - and Caps Lock, for a letter - applied, as
-- an X client applies them; nil for a key RFB has no keysym this knows.
-- `held` is `{ shift =, caps = }`, the caller's.
--
function rfb.keysym_of_key(code, held)
  held = held or {}

  local plain = PLAIN[code]

  if plain then
    local shifted = held.shift

    if held.caps and plain >= 0x61 and plain <= 0x7a then shifted = not shifted end

    return shifted and SHIFTED[code] or plain
  end

  return KEYSYM_OF[code]
end

--
-- **A `rawkey` event as the keysyms to send for it**, in order; the last is
-- the one held until the key comes up. The layout has already made the
-- characters, so a letter is sent as what it typed: an accent waiting for
-- its letter sends nothing, and an accent the letter does not take sends
-- both. With Control or Super held nothing was typed, and the key is sent as
-- what it types alone.
--
function rfb.keysyms_of_event(ev, held)
  if ev.dead then return {} end

  local mods = ev.mods or 0

  if ev.code == 100 and mods & 16 ~= 0 then return { 0xfe03 } end

  if not KEYSYM_OF[ev.code] then
    local out = {}

    if ev.text and utf8.len(ev.text) then
      for _, cp in utf8.codes(ev.text) do out[#out + 1] = keysym_of(cp) end
    end

    if #out > 0 then return out end

    local base = ev.base or 0

    if base >= 0x61 and base <= 0x7a and (held.shift or false) ~= (held.caps or false) then
      base = base - 32
    end

    if keysym_of(base) then return { keysym_of(base) } end
  end

  return { rfb.keysym_of_key(ev.code, held) }
end

-- Whether a key's code is a modifier, and which: "shift", "ctrl", ...
function rfb.modifier_of_key(code)
  local keysym = KEYSYM_OF[code]
  local mod = keysym and MODIFIER[keysym]

  return mod and mod[2] or nil
end

--------------------------------------------------------------------------
-- The messages, as bytes.
--------------------------------------------------------------------------

-- Client to server.
function rfb.client_init(shared) return string.char(shared and 1 or 0) end

function rfb.set_pixel_format(f) return "\0\0\0\0" .. rfb.format_bytes(f) end

function rfb.set_encodings(list)
  local parts = { string.pack(">BxI2", 2, #list) }

  for _, e in ipairs(list) do parts[#parts + 1] = string.pack(">i4", e) end

  return table.concat(parts)
end

function rfb.update_request(incremental, x, y, w, h)
  return string.pack(">BBI2I2I2I2", 3, incremental and 1 or 0, x, y, w, h)
end

function rfb.key_event(down, keysym)
  return string.pack(">BBxxI4", 4, down and 1 or 0, keysym)
end

function rfb.pointer_event(mask, x, y)
  return string.pack(">BBI2I2", 5, mask & 0xff, math.max(0, x), math.max(0, y))
end

function rfb.client_cut(text)
  return string.pack(">Bxxx s4", 6, rfb.to_latin1(text))
end

-- Server to client.
function rfb.server_cut(text)
  return string.pack(">Bxxx s4", 3, rfb.to_latin1(text))
end

function rfb.server_init(w, h, f, name)
  return string.pack(">I2I2", w, h) .. rfb.format_bytes(f) .. string.pack(">s4", name)
end

function rfb.update_header(n) return string.pack(">BxI2", 0, n) end

function rfb.rect_header(x, y, w, h, encoding)
  return string.pack(">I2I2I2I2i4", x, y, w, h, encoding)
end

--------------------------------------------------------------------------
-- **The client's handshake**, a step at a time (Remote Screen's).
--
--   local hs = rfb.client(password)
--   local reply, done = hs:take(bytes)   -- what arrived; what to send back
--
-- `take` is handed the bytes that have arrived and not yet been taken, and
-- answers how many it used, what to send - a string, perhaps empty - and,
-- once the handshake is over, `hs.server` (`{ w, h, format, name }`); or
-- nil and why, where `hs.problem` names the kind - "password" for one that
-- was refused or is needed, "apple" for a server that offers only Apple's
-- own sign-in, "refused" for a server that said no, "protocol" for bytes
-- that are not RFB. Nothing here waits, reads the network or keeps a
-- connection: the window does those, and hands bytes in.
--------------------------------------------------------------------------

local client = {}
client.__index = client

function rfb.client(password)
  return setmetatable({ stage = "version", password = password }, client)
end

local function failed(hs, kind, why)
  hs.problem, hs.why = kind, why
  return nil, why
end

-- A reason string, length first: its length and the words, or nil while
-- they have not all arrived.
local function reason(bytes)
  if #bytes < 4 then return nil end

  local n = string.unpack(">I4", bytes)

  if n > 4096 then return 4, "a reason longer than any server would say" end
  if #bytes < 4 + n then return nil end

  return 4 + n, bytes:sub(5, 4 + n)
end

function client:take(bytes)
  if self.stage == "version" then
    if #bytes < 12 then return 0, "" end

    local major, minor = rfb.version(bytes:sub(1, 12))

    if not major or major ~= 3 then
      return failed(self, "protocol", "it does not speak VNC")
    end

    -- 3.3, 3.7 or 3.8: the highest both speak. Apple's 3.889 is 3.8.
    self.minor = minor >= 8 and 8 or (minor == 7 and 7 or 3)
    self.stage = "security"
    return 12, ("RFB 003.%03d\n"):format(self.minor)
  end

  if self.stage == "security" then
    local offered = {}
    local used

    if self.minor == 3 then
      -- The server chose: a type, or 0 and why not.
      if #bytes < 4 then return 0, "" end

      local t = string.unpack(">I4", bytes)

      if t == 0 then
        local n, why = reason(bytes:sub(5))

        if not n then return 0, "" end

        return failed(self, "refused", why)
      end

      offered[t], used = true, 4
    else
      if #bytes < 1 then return 0, "" end

      local count = bytes:byte(1)

      if count == 0 then
        local n, why = reason(bytes:sub(2))

        if not n then return 0, "" end

        return failed(self, "refused", why)
      end

      if #bytes < 1 + count then return 0, "" end

      for i = 1, count do offered[bytes:byte(1 + i)] = true end

      used = 1 + count
    end

    local choice

    if offered[rfb.NONE] then
      choice = rfb.NONE
    elseif offered[rfb.VNC_AUTH] then
      if not self.password or self.password == "" then
        return failed(self, "password", "it asks for a password")
      end

      choice = rfb.VNC_AUTH
    elseif offered[rfb.APPLE] then
      return failed(self, "apple", "it offers only Apple's own sign-in")
    else
      return failed(self, "refused", "it offers no sign-in that Kosmos supports")
    end

    self.security = choice

    local reply = self.minor == 3 and "" or string.char(choice)

    if choice == rfb.VNC_AUTH then
      self.stage = "challenge"
    elseif self.minor == 8 then
      self.stage = "result"
    else
      -- 3.3 and 3.7 say no result for no security.
      self.stage = "init"
      return used, reply .. rfb.client_init(true)
    end

    return used, reply
  end

  if self.stage == "challenge" then
    if #bytes < 16 then return 0, "" end

    self.stage = "result"
    return 16, rfb.answer(self.password, bytes:sub(1, 16))
  end

  if self.stage == "result" then
    if #bytes < 4 then return 0, "" end

    local result = string.unpack(">I4", bytes)

    if result ~= 0 then
      local why = self.security == rfb.VNC_AUTH and "it did not take that password"
                  or "it refused the connection"

      -- 3.8 says why; earlier versions close.
      if self.minor == 8 then
        local n, said = reason(bytes:sub(5))

        if not n then return 0, "" end
        if said and said ~= "" then self.said = said end
      end

      return failed(self, self.security == rfb.VNC_AUTH and "password" or "refused", why)
    end

    self.stage = "init"
    return 4, rfb.client_init(true)
  end

  if self.stage == "init" then
    if #bytes < 24 then return 0, "" end

    local w, h = string.unpack(">I2I2", bytes)
    local format = rfb.read_format(bytes, 5)
    local n = string.unpack(">I4", bytes, 21)

    if n > 4096 then return failed(self, "protocol", "a name longer than any server would give") end
    if #bytes < 24 + n then return 0, "" end

    self.server = { w = w, h = h, format = format, name = bytes:sub(25, 24 + n) }
    self.stage = "done"
    return 24 + n, ""
  end

  return 0, ""
end

return rfb
