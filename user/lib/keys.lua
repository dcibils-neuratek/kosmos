-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Keys, from the bytes a window is sent.
--
-- The console turns a key that is not a character into the escape sequence
-- a terminal would have sent (the Keymap Kit's `keymap_bytes`), with Shift
-- and Control inside it where they were held - xterm's shapes, `ESC [ 1 ; 2
-- A` for Shift+Up - and a character into its UTF-8. The window manager
-- forwards the bytes; this turns them back into one number per key, which
-- is what a widget's `key` is handed.
--
-- **One number, and what it is made of.** A character is its code point, 0
-- to 0x10FFFF - ñ is 241 and € is 8364 (`docs/keys.md` K3; it was a byte, 0
-- to 255, while the kernel's one US table made the characters). A key that
-- is not one is a small negative number: the arrows -1 to -4, which is what
-- they have always been, and Home, End, the page keys, Insert, Delete and
-- the function keys after them. A key held with Shift, Alt or Control is
-- that number less 2^21 for each step of the modifiers - so it is always
-- negative, and no widget that types what it is given can take Ctrl+/ for a
-- slash. `keys.parts` takes one apart and `keys.with` puts one together;
-- nothing else should do the arithmetic. `keys.printable` says whether a
-- number is a character a field types, and `keys.text` is its UTF-8.
--
-- **Every sequence is read whole**, parameters and all, and one this does
-- not know is dropped rather than typed. The reader this replaced took a
-- sequence to be three bytes, so `ESC [ 5 ~` - Page Up - lost its `5` and
-- typed its `~` into whatever had the keyboard (`roadmap.md` 6n, step 0).
--
-- Pure: no `sys`, no `gfx`, so `tools/test_keys.lua` runs it on the Mac.

local keys = {}

keys.UP, keys.DOWN, keys.RIGHT, keys.LEFT = -1, -2, -3, -4
keys.HOME, keys.END = -5, -6
keys.PAGEUP, keys.PAGEDOWN = -7, -8
keys.INSERT, keys.DELETE = -9, -10

-- F1 is -11 and F12 is -22: `keys.F[5]` is F5.
keys.F = {}
for n = 1, 12 do keys.F[n] = -10 - n end

-- xterm's modifier bits, the number in a sequence less one - and Super's,
-- which is 9 in `ESC [ 1 ; 9 C`, Super+Right, and so 8 here.
keys.SHIFT, keys.ALT, keys.CTRL, keys.SUPER = 1, 2, 4, 8

keys.TAB, keys.ENTER, keys.ESCAPE, keys.SPACE = 9, 13, 27, 32

-- Past every code point, so a character with no modifier is itself and one
-- with any is negative.
local STEP = 0x200000
local LAST = 0x10FFFF

keys.LAST = LAST

-- A key and its modifiers as one number. Modifiers of 0 leave it as it is.
function keys.with(key, mods)
  return key - STEP * (mods or 0)
end

-- A number back into its key and its modifiers.
function keys.parts(c)
  local mods = (LAST - c) // STEP

  return c + STEP * mods, mods
end

-- A character a field types: not a control, not a key, not a surrogate.
function keys.printable(c)
  return math.type(c) == "integer"
         and ((c >= 32 and c < 127) or (c >= 160 and c <= LAST))
         and not (c >= 0xD800 and c <= 0xDFFF)
end

-- A character as the UTF-8 a field holds.
function keys.text(c)
  return utf8.char(c)
end

--
-- The keys a sequence names by its final byte, with or without a first
-- parameter of 1: `ESC [ A` and `ESC [ 1 ; 2 A` are both Up.
--
local BY_FINAL = {
  [65] = keys.UP, [66] = keys.DOWN, [67] = keys.RIGHT, [68] = keys.LEFT,
  [72] = keys.HOME, [70] = keys.END,
  [80] = keys.F[1], [81] = keys.F[2], [82] = keys.F[3], [83] = keys.F[4],
}

-- The keys `ESC [ n ~` names by its number. 16 and 22 are gaps xterm kept
-- from the VT220; 1 and 4, 7 and 8 are other terminals' Home and End.
local BY_NUMBER = {
  [1] = keys.HOME, [2] = keys.INSERT, [3] = keys.DELETE, [4] = keys.END,
  [5] = keys.PAGEUP, [6] = keys.PAGEDOWN, [7] = keys.HOME, [8] = keys.END,
  [11] = keys.F[1], [12] = keys.F[2], [13] = keys.F[3], [14] = keys.F[4],
  [15] = keys.F[5], [17] = keys.F[6], [18] = keys.F[7], [19] = keys.F[8],
  [20] = keys.F[9], [21] = keys.F[10], [23] = keys.F[11], [24] = keys.F[12],
}

-- The numbers in a sequence's parameters, `"15;2"` as 15 and 2.
local function numbers(params)
  local out = {}

  for field in (params .. ";"):gmatch("([^;]*);") do
    out[#out + 1] = tonumber(field) or 0
  end

  return out
end

--
-- What a whole `ESC [ ... final` sequence means, or nil for one that means
-- nothing here - which is dropped, never typed.
--
local function csi(params, final)
  local p = numbers(params)
  local mods = math.max(0, (p[2] or 1) - 1)

  if mods > 15 then return nil end

  if final == 126 then                                        -- ~
    --
    -- **Super tapped alone**, `ESC [ 1 ; 9 ~`: the window manager's always
    -- - the menu - and reaching a window it means nothing.
    --
    if params == "1;9" then return nil end

    --
    -- **A character with Super** (`hal/keys.c`, `hal_key_super`): xterm's
    -- `ESC [ 27 ; m ; c ~`, the character in decimal. The window manager
    -- keeps the combinations it has a binding for and hands on the rest, and
    -- a window may answer one: the browser's Super T is a new tab
    -- (`roadmap.md` 6zz d2). Shift is already in the character - Super
    -- Shift ] is `}` - so `m` says Super, and Alt.
    --
    if p[1] == 27 then
      local c = p[3]

      if not c or c < 0 or c > LAST then return nil end

      return keys.with(c, mods)
    end

    local key = BY_NUMBER[p[1] or 0]

    return key and keys.with(key, mods)
  end

  if final == 117 then                                        -- u
    local c = p[1] or 0

    if c == 10 then c = keys.ENTER end
    if c < 0 or c > LAST then return nil end

    return keys.with(c, mods)
  end

  if final == 90 then                                         -- Z
    return keys.with(keys.TAB, keys.SHIFT | mods)
  end

  local key = BY_FINAL[final]

  if key and (p[1] == nil or p[1] == 0 or p[1] == 1) then
    return keys.with(key, mods)
  end

  return nil
end

--
-- A decoder: give it one byte, get back nought, one or two keys.
--
-- Two, and that is the part worth being careful about. 27 is ambiguous
-- until the byte after it: if that byte starts no sequence then the 27 was a
-- real Escape *and* the byte is a key of its own, and both have to come out.
-- Returning one and remembering the other for next time sounds equivalent
-- and is not - the next call arrives with its own byte, and the remembered
-- one has to displace it. That was the first attempt, and it ate two bytes
-- out of every three: three presses of Down moved a Doom menu once.
--
-- Stateful, because several bytes make one key, so each reader needs its
-- own decoder.
--
-- **Given nil, the batch has ended** (`roadmap.md` 6zz l3): an Escape still
-- held started nothing, and is the key itself. The window manager posts a
-- key's bytes one after another into the window's queue, which the window
-- takes whole, so a sequence's bytes come in the batch its Escape came in -
-- and without this a lone Escape waited for the next key to be pressed: the
-- browser's Escape stopped nothing, and the address field's gave the page
-- its keys back only once another key came.
--
function keys.decoder()
  local state = nil          -- nil, "escape", "csi", "ss3" or "utf8"
  local params = ""
  local point, more = 0, 0   -- a UTF-8 character so far, and bytes to come

  --
  -- **A character's UTF-8 is one key** (`docs/keys.md` K3): a lead byte
  -- says how many follow, and the code point comes out with the last. A
  -- byte that fits no sequence - a continuation with no lead, 0xC0, 0xC1
  -- or past 0xF4 - is taken as itself, as every byte past 127 was before.
  --
  local function begin(c)
    if c == 27 then
      state = "escape"
      return nil
    end

    if c >= 0xC2 and c <= 0xF4 then
      state = "utf8"
      more = c >= 0xF0 and 3 or (c >= 0xE0 and 2 or 1)
      point = c & (0x3F >> more)
      return nil
    end

    return c
  end

  return function(c)
    if c == nil then
      if state == "escape" then
        state = nil
        return 27
      end

      -- A character cut short at the batch's end was never one.
      if state == "utf8" then state = nil end

      return nil
    end

    if state == "utf8" then
      if c >= 0x80 and c <= 0xBF then
        point = (point << 6) | (c & 0x3F)
        more = more - 1

        if more > 0 then return nil end

        state = nil

        if point > LAST or (point >= 0xD800 and point <= 0xDFFF) then
          return nil
        end

        return point
      end

      -- Cut short by a byte that is not its: the character is dropped and
      -- the byte is a key of its own.
      state = nil
      return begin(c)
    end

    if state == "escape" then
      if c == 91 then                                         -- [
        state, params = "csi", ""
        return nil
      end

      if c == 79 then                                         -- O
        state = "ss3"
        return nil
      end

      -- An Escape that started nothing: it was the key itself, and this
      -- byte is the next one - which may be another Escape.
      state = nil

      if c == 27 then
        state = "escape"
        return 27
      end

      return 27, begin(c)
    end

    if state == "ss3" then
      state = nil

      local key = BY_FINAL[c]

      return key
    end

    if state == "csi" then
      if c >= 0x30 and c <= 0x3f then                         -- a parameter
        params = params .. string.char(c)

        -- Past any real sequence's length: nothing here means anything,
        -- and it is not allowed to swallow the keyboard.
        if #params > 16 then state = nil end

        return nil
      end

      if c >= 0x20 and c <= 0x2f then return nil end          -- intermediate

      state = nil

      if c >= 0x40 and c <= 0x7e then
        return csi(params, c)
      end

      -- A control byte where a sequence should end: the sequence was cut
      -- short, and the byte is a key of its own.
      return begin(c)
    end

    return begin(c)
  end
end

--
-- How many of the bytes at the end of `codes` begin a key that is not whole
-- yet: an Escape with nothing after it, a sequence or a UTF-8 character cut
-- short. Whoever hands keys over in pieces keeps those for the next piece.
--
function keys.unfinished(codes)
  local n = #codes

  for back = 1, math.min(n, 16) do
    local c = codes[n - back + 1]

    if c == 27 then
      local after = codes[n - back + 2]

      if back == 1 then return 1 end
      if after == 79 then return back == 2 and 2 or 0 end
      if after ~= 91 then return 0 end

      for i = n - back + 3, n do
        if codes[i] < 0x20 or codes[i] > 0x3f then return 0 end
      end

      return back
    elseif c >= 0xC2 and c <= 0xF4 then
      return back < (c >= 0xF0 and 4 or c >= 0xE0 and 3 or 2) and back or 0
    end
  end

  return 0
end

--
-- **A chord as words** (`docs/shortcuts.md`): how a key combination is
-- written wherever a person reads one - Shortcuts, its setting, a menu.
--
--   "Super+Shift+3"    one chord: the keys held together, `+` between them
--   "Ctrl+W,Q"         a sequence: one chord, then the next, `,` between
--
-- `keys.caps` takes one apart into what is drawn - a list of steps, each the
-- keycaps pressed together, each cap spelled the one way it is shown - so
-- "control+w,q" and "Ctrl+W,Q" draw the same. `keys.spelling` is the same
-- spelling for a word somebody typed into a search: "control", "cmd" and
-- "win" are what this calls Ctrl and Super.
--
local SPELLED = {
  super = "Super", cmd = "Super", command = "Super", win = "Super",
  windows = "Super", meta = "Super",
  ctrl = "Ctrl", control = "Ctrl",
  alt = "Alt", option = "Alt",
  shift = "Shift",
  esc = "Esc", escape = "Esc",
  enter = "Enter", ["return"] = "Enter",
  tab = "Tab", space = "Space",
  left = "Left", right = "Right", up = "Up", down = "Down",
  arrows = "Arrows", drag = "Drag",
  home = "Home", ["end"] = "End", delete = "Delete", backspace = "Backspace",
  prtsc = "PrtSc", printscreen = "PrtSc", print = "PrtSc",
}

-- One cap, as it is shown; nil for an empty one.
local function cap(word)
  word = word:match("^%s*(.-)%s*$")

  if word == "" then return nil end

  local known = SPELLED[word:lower()]

  if known then return known end

  -- A function key, F1 to F12.
  local f = word:match("^[fF](%d%d?)$")

  if f and tonumber(f) >= 1 and tonumber(f) <= 12 then return "F" .. f end

  -- A letter is shown as it is printed on the key, in capitals.
  if #word == 1 then return word:upper() end

  -- Anything else is one character as it is printed (`/`, `º`), or a word
  -- this does not know - refused rather than drawn as a key nobody has.
  if utf8.len(word) == 1 then return word end

  return nil
end

-- The steps a chord is made of, each a list of caps; nil and why when it
-- is not one.
function keys.caps(chord)
  if type(chord) ~= "string" or chord == "" then return nil, "no keys" end

  local steps = {}

  -- `,` and `+` are keys too, written as the word: "Ctrl+Plus" is not
  -- needed yet, so neither is the word.
  for step in (chord .. ","):gmatch("([^,]*),") do
    local caps = {}

    for word in (step .. "+"):gmatch("([^+]*)%+") do
      local c = cap(word)

      if not c then return nil, ("%q is not a key"):format(word) end

      caps[#caps + 1] = c
    end

    steps[#steps + 1] = caps
  end

  return steps
end

-- The number a chord written as "ctrl+n", "shift+down", "enter" or "é" is,
-- as a widget's `key` is handed it; nil and why when it is none.
local NAMED = {
  up = keys.UP, down = keys.DOWN, left = keys.LEFT, right = keys.RIGHT,
  home = keys.HOME, ["end"] = keys.END, pageup = keys.PAGEUP, pagedown = keys.PAGEDOWN,
  insert = keys.INSERT, delete = keys.DELETE, backspace = 8,
  tab = keys.TAB, enter = keys.ENTER, escape = keys.ESCAPE, space = keys.SPACE,
}
local HELD = { shift = keys.SHIFT, alt = keys.ALT, ctrl = keys.CTRL, control = keys.CTRL,
               super = keys.SUPER }

function keys.named(chord)
  local mods, word = 0, tostring(chord or "")

  while true do
    local held, rest = word:match("^(%a+)%+(.+)$")

    if not (held and HELD[held:lower()]) then break end
    mods, word = mods | HELD[held:lower()], rest
  end

  local f = tonumber(word:match("^[fF](%d+)$"))
  local key = NAMED[word:lower()] or (f and keys.F[f])

  if not key and utf8.len(word) == 1 then key = utf8.codepoint(word) end
  if not key then return nil, ("%q is not a key"):format(tostring(chord)) end

  -- Control and a letter is the character it has always been: Ctrl+A is 1.
  if mods == keys.CTRL and key < 128 and key > 0 and string.char(key):match("%a") then
    return key & 31
  end

  return mods == 0 and key or keys.with(key, mods)
end

-- The bytes a key is sent to a window as: what the decoder reads back as `c`.
function keys.bytes(c)
  local key, mods = keys.parts(c)

  if key >= 0 then
    if mods == 0 then return utf8.char(key) end
    return ("\27[%d;%du"):format(key, mods + 1)
  end

  for final, k in pairs(BY_FINAL) do
    if k == key then return ("\27[1;%d%c"):format(mods + 1, final) end
  end

  for number, k in pairs(BY_NUMBER) do
    if k == key then return ("\27[%d;%d~"):format(number, mods + 1) end
  end

  return ""
end

-- A word as this spells a key, lower case, for matching; the word itself
-- when it is not a key's.
function keys.spelling(word)
  local known = SPELLED[tostring(word):lower()]

  return known and known:lower() or tostring(word):lower()
end

return keys
