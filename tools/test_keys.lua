-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The kit's keys, on this machine: every sequence the board makes read back
-- as the key and the modifiers it was made from, nothing typed that was not
-- a character, and a key's number taken apart the way it was put together.
--
--   build/host/lua tools/test_keys.lua
--
-- The sequences are the ones `tests/tests.c`'s "a key with its modifiers is
-- one sequence" holds the board to making, so the two halves of the key
-- path are checked against the same strings.

local keys = assert(loadfile("user/lib/keys.lua"))()

local passed, failed = 0, 0

local function check(condition, what)
  if condition then
    passed = passed + 1
  else
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

-- Every key a run of bytes comes out as, through one decoder.
local function decode(bytes)
  local d = keys.decoder()
  local out = {}

  for i = 1, #bytes do
    local a, b = d(bytes:byte(i))

    if a then out[#out + 1] = a end
    if b then out[#out + 1] = b end
  end

  return out
end

local function show(list)
  local parts = {}

  for _, c in ipairs(list) do parts[#parts + 1] = tostring(c) end

  return "{" .. table.concat(parts, ", ") .. "}"
end

local function same(a, b)
  if #a ~= #b then return false end

  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end

  return true
end

local S, A, C = keys.SHIFT, keys.ALT, keys.CTRL
local F = keys.F

-- What the board sends for each key (`hal/keys.c`), and what it must read as.
local SEQUENCES = {
  { "\27[A",      keys.UP },
  { "\27[1;2A",   keys.with(keys.UP, S) },
  { "\27[1;5D",   keys.with(keys.LEFT, C) },
  { "\27[1;6C",   keys.with(keys.RIGHT, S | C) },
  { "\27[1;3B",   keys.with(keys.DOWN, A) },
  { "\27[H",      keys.HOME },
  { "\27[1;2F",   keys.with(keys.END, S) },
  { "\27[5~",     keys.PAGEUP },
  { "\27[6;2~",   keys.with(keys.PAGEDOWN, S) },
  { "\27[3;5~",   keys.with(keys.DELETE, C) },
  { "\27[2~",     keys.INSERT },
  { "\27OP",      F[1] },
  { "\27[1;2S",   keys.with(F[4], S) },
  { "\27[15~",    F[5] },
  { "\27[15;2~",  keys.with(F[5], S) },
  { "\27[17~",    F[6] },
  { "\27[18~",    F[7] },
  { "\27[21~",    F[10] },
  { "\27[23~",    F[11] },
  { "\27[24;6~",  keys.with(F[12], S | C) },
  { "\27[Z",      keys.with(keys.TAB, S) },
  { "\27[9;5u",   keys.with(keys.TAB, C) },
  { "\27[32;5u",  keys.with(keys.SPACE, C) },
  { "\27[13;5u",  keys.with(keys.ENTER, C) },
  { "\27[13;2u",  keys.with(keys.ENTER, keys.SHIFT) },        -- Shift-Return, hal/keys.c
  { "\27[102;6u", keys.with(102, S | C) },    -- Ctrl+Shift+F, Find in Project
  { "\27[47;5u",  keys.with(47, C) },
  { "\27[96;6u",  keys.with(96, S | C) },
  -- Other terminals' Home and End, and the application-mode arrows.
  { "\27[1~",     keys.HOME },
  { "\27[4~",     keys.END },
  { "\27OA",      keys.UP },
}

for _, t in ipairs(SEQUENCES) do
  local got = decode(t[1])

  check(same(got, { t[2] }),
        ("%q read as %s, not %s"):format(t[1], show(got), show({ t[2] })))
end

-- **Nothing typed that was not typed.** Page Up read as three bytes lost
-- its 5 and typed its ~; Shift+Up typed ;2A. Between two letters, each is
-- exactly the key it is.
check(same(decode("a\27[5~b"), { 97, keys.PAGEUP, 98 }),
      "Page Up between two letters typed something: " .. show(decode("a\27[5~b")))
check(same(decode("a\27[1;2Ab"), { 97, keys.with(keys.UP, S), 98 }),
      "Shift+Up between two letters typed something: "
      .. show(decode("a\27[1;2Ab")))

-- A sequence this does not know is dropped, whole.
check(same(decode("a\27[99;5zb"), { 97, 98 }),
      "an unknown sequence was not dropped whole: " .. show(decode("a\27[99;5zb")))
check(same(decode("a\27[99~b"), { 97, 98 }),
      "an unknown number was not dropped whole: " .. show(decode("a\27[99~b")))

-- Super's, which the window manager hands on when it has no binding: the
-- character held with Super, never the character - a digit too, and with
-- Shift already in it (`roadmap.md` 6zz d2) - in xterm's `ESC [ 27 ; m ; c
-- ~`; and a key with a sequence carrying Super in its modifier number, so
-- Super+C and Super+Right are two keys (13 October, Magnet's). Super tapped
-- alone is the manager's, and reaches nobody.
local SUPER, ALT = keys.SUPER, keys.ALT

check(same(decode("a\27[27;9;116~b"), { 97, keys.with(116, SUPER), 98 }),
      "Super+T did not reach a window as Super+T: " .. show(decode("a\27[27;9;116~b")))
-- Control-Alt-I (`hal_key_chord`): JetSki's Web Inspector, the letter with both.
check(same(decode("\27[27;7;105~"), { keys.with(105, keys.CTRL | keys.ALT) }),
      "Control-Alt-I did not reach a window: " .. show(decode("\27[27;7;105~")))
check(same(decode("a\27[27;9;49~b"), { 97, keys.with(49, SUPER), 98 }),
      "Super+1 did not reach a window, or ate the key after it: "
      .. show(decode("a\27[27;9;49~b")))
check(same(decode("a\27[27;9;125~b"), { 97, keys.with(125, SUPER), 98 }),
      "Super+Shift+] is not Super+}: " .. show(decode("a\27[27;9;125~b")))
check(same(decode("a\27[27;11;49~b"), { 97, keys.with(49, SUPER | ALT), 98 }),
      "Super+Alt+1 is not Super+Alt+1: " .. show(decode("a\27[27;11;49~b")))
check(same(decode("a\27[1;9~b"), { 97, 98 }),
      "Super tapped alone reached a window: " .. show(decode("a\27[1;9~b")))
check(same(decode("\27[1;9C\27[27;9;67~\27[27;9;99~"),
           { keys.with(keys.RIGHT, SUPER), keys.with(67, SUPER), keys.with(99, SUPER) }),
      "Super+Right, Super+Shift+C and Super+C are not three keys: "
      .. show(decode("\27[1;9C\27[27;9;67~\27[27;9;99~")))
check(same(decode("\27[1;11A\27[1;10B"),
           { keys.with(keys.UP, SUPER | ALT), keys.with(keys.DOWN, SUPER | keys.SHIFT) }),
      "Super+Alt+Up and Super+Shift+Down: " .. show(decode("\27[1;11A\27[1;10B")))
-- Past 255 since K3 (`docs/keys.md`): Super+€ is a key; past Unicode is not.
check(same(decode("a\27[27;9;8364~b"), { 97, keys.with(8364, SUPER), 98 }),
      "Super+€ is not one key: " .. show(decode("a\27[27;9;8364~b")))
check(same(decode("a\27[27;9;1114112~b"), { 97, 98 }),
      "a character past Unicode with Super was not dropped: "
      .. show(decode("a\27[27;9;1114112~b")))

-- UTF-8, one key a character (K3): ñ, €, an emoji, then cut short, then
-- bytes that start nothing, taken as themselves.
check(same(decode("\195\177\226\130\172\240\159\152\128"), { 241, 8364, 0x1F600 }),
      "ñ € and an emoji are not three keys: "
      .. show(decode("\195\177\226\130\172\240\159\152\128")))
check(same(decode("\195a"), { 97 }),
      "a character cut short by a: " .. show(decode("\195a")))
check(same(decode("\128\193z"), { 128, 193, 122 }),
      "bytes that start no character are not themselves: " .. show(decode("\128\193z")))
check(same(decode("\27\195\177"), { 27, 241 }),
      "Escape then ñ: " .. show(decode("\27\195\177")))
check(same(decode("\237\160\128x"), { 120 }),
      "a surrogate was not dropped: " .. show(decode("\237\160\128x")))

-- The number: a code point with modifiers comes apart into itself.
do
  local k, m = keys.parts(keys.with(0x10FFFF, keys.CTRL | keys.SHIFT))
  local k2, m2 = keys.parts(keys.with(keys.F[12], 15))
  local k3, m3 = keys.parts(8364)

  check(k == 0x10FFFF and m == (keys.CTRL | keys.SHIFT) and k2 == keys.F[12] and m2 == 15
        and k3 == 8364 and m3 == 0,
        "keys.parts does not undo keys.with past 255")
  check(keys.printable(241) and keys.printable(0x1F600) and keys.printable(97)
        and not keys.printable(127) and not keys.printable(150)
        and not keys.printable(0xD800) and not keys.printable(keys.LEFT)
        and not keys.printable(keys.with(97, keys.CTRL)),
        "keys.printable is wrong about a character")
  check(keys.text(241) == "\195\177", "keys.text(241) is not ñ's UTF-8")
end
local super_t = decode("\27[27;9;116~")[1]

check(super_t and super_t < 0 and select(2, keys.parts(super_t)) == SUPER,
      "Super+T is a number a widget could type, or not Super when taken apart")

-- Escape, alone and doubled, and an Escape that starts nothing: the key
-- itself and the byte after it, both, in order.
check(same(decode("\27x"), { 27, 120 }), "Escape then x: " .. show(decode("\27x")))

-- A batch ended (nil): an Escape still held is the key; a sequence half way
-- is not cut short, and nothing held is nothing.
do
  local d = keys.decoder()

  check(d(27) == nil and d(nil) == 27 and d(nil) == nil,
        "a lone Escape is the key once its batch has ended, and only once")
  check(d(27) == nil and d(91) == nil and d(nil) == nil and d(65) == keys.UP,
        "an Escape that has begun a sequence is not given up at the batch's end")
  check(d(nil) == nil and d(97) == 97, "nothing held, nothing given")
end
check(same(decode("\27\27[A"), { 27, keys.UP }),
      "Escape then Up: " .. show(decode("\27\27[A")))
check(same(decode("\27[\27[B"), { keys.DOWN }),
      "a sequence cut short by another: " .. show(decode("\27[\27[B")))

-- **A modified key is never a character.** Every one is negative, so a
-- widget that types what it is given types none of them.
for _, t in ipairs(SEQUENCES) do
  local c = t[2]
  local key, mods = keys.parts(c)

  if mods > 0 then
    check(c < 0, ("%q is %d, which a widget could type"):format(t[1], c))
  end
end

-- **Taken apart as it was put together**, for every key and every
-- modifier, and an unmodified key is the number it always was.
local round = true

for key = -64, 255 do
  for mods = 0, 15 do
    local k, m = keys.parts(keys.with(key, mods))

    if k ~= key or m ~= mods then round = false end
  end
end

check(round, "keys.parts did not undo keys.with for every key and modifier")
check(keys.with(keys.UP, 0) == -1 and keys.UP == -1 and keys.LEFT == -4,
      "an unmodified arrow is not the number it has always been")

-- **A chord as words** (`docs/shortcuts.md`): taken apart into the caps
-- drawn, spelled one way whatever way it was written, and a word that is
-- not a key refused rather than drawn.
local function caps_of(chord)
  local steps = keys.caps(chord)

  if not steps then return nil end

  local out = {}

  for _, s in ipairs(steps) do out[#out + 1] = table.concat(s, " ") end

  return table.concat(out, " then ")
end

check(caps_of("Super+Shift+3") == "Super Shift 3", "Super+Shift+3 is not three caps")
check(caps_of("Ctrl+W,Q") == "Ctrl W then Q", "Ctrl+W,Q is not a sequence")
check(caps_of("control+w,q") == "Ctrl W then Q", "control+w,q is not spelled as Ctrl+W,Q")
check(caps_of("cmd+t") == "Super T" and caps_of("Win+T") == "Super T",
      "cmd and Win are not Super")
check(caps_of("Super+º") == "Super º" and caps_of("Super+/") == "Super /",
      "a key printed as one character is not itself")
check(caps_of("PrtSc") == "PrtSc" and caps_of("Print") == "PrtSc",
      "Print Screen is not one cap")
check(caps_of("Alt+Shift+Tab") == "Alt Shift Tab" and caps_of("F5") == "F5",
      "Tab or a function key is not spelled as shown")
check(keys.caps("Super+") == nil and keys.caps("") == nil and keys.caps("Super+Frobnicate") == nil
      and keys.caps("F13") == nil,
      "an empty cap, no keys, a word that is not a key or F13 was drawn")
check(keys.spelling("Control") == "ctrl" and keys.spelling("cmd") == "super"
      and keys.spelling("screen") == "screen",
      "a searched word is not spelled as the key it names")

-- What the end of a batch leaves unfinished, against every cut of every
-- sequence and of a character of two, three and four bytes.
do
  local whole = { "\27[C", "\27OP", "\27[5~", "\27[1;2A", "\27[13;5u", "a", "\u{e9}", "\u{20ac}", "\u{1f600}" }

  for _, seq in ipairs(whole) do
    for n = 1, #seq do
      local codes = { ("xyz" .. seq:sub(1, n)):byte(1, -1) }
      check(keys.unfinished(codes) == (n < #seq and n or 0),
            ("%q cut after %d is %d unfinished"):format(seq, n, keys.unfinished(codes)))
    end
  end

  check(keys.unfinished({}) == 0 and keys.unfinished({ 27, 27 }) == 1
        and keys.unfinished({ 27, 97 }) == 0, "Escapes, or nothing, are counted wrong")
end

-- **Keys a script names** (`automate key`): each a number, and the bytes
-- that number is sent as read back as it.
for word, code in pairs({ a = 97, ["ctrl+a"] = 1, enter = 13, escape = 27, ["é"] = 233,
                          up = keys.UP, f5 = keys.F[5], pagedown = keys.PAGEDOWN,
                          ["shift+down"] = keys.with(keys.DOWN, keys.SHIFT),
                          ["ctrl+shift+s"] = keys.with(115, keys.CTRL | keys.SHIFT),
                          ["ctrl+/"] = keys.with(47, keys.CTRL), ["+"] = 43 }) do
  check(keys.named(word) == code, word .. " was not named " .. code)

  local decode, got = keys.decoder(), {}

  for _, b in ipairs({ keys.bytes(code):byte(1, -1) }) do
    for _, c in ipairs({ decode(b) }) do got[#got + 1] = c end
  end
  got[#got + 1] = decode(nil)
  check(#got == 1 and got[1] == code, word .. "'s bytes did not read back as it")
end
check(keys.named("nothing") == nil and keys.named("ctrl+") == nil, "a word that is no key was one")

if failed > 0 then
  print(("FAIL: %d of %d checks on the keys"):format(failed, passed + failed))
  os.exit(1)
end

print(("PASS: %d checks on the keys (%d sequences the board makes, each read "
       .. "back as its key and modifiers; nothing typed that was not; unknown "
       .. "dropped whole; Super's held with Super, its tap the manager's; every "
       .. "key's number taken apart as it was made; chords as words, spelled one way)"):format(passed, #SEQUENCES))
