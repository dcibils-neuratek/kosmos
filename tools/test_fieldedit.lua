-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- One line of text being edited, on the host (`user/lib/fieldedit.lua`):
-- the editing `ui.field` and `pk.textfield` share - the caret, the
-- selection, a word on a double click and the line on a third, Shift with
-- the arrows, cut, copy and paste against a clipboard held here, and a
-- secret field refusing to copy. Measured at eight pixels a character, so
-- where a click lands can be said exactly.
--
--   build/host/lua tools/test_fieldedit.lua

local loaded = {}

-- The clipboard, kept here: what `wmproto` would hand the window manager.
local clip = { held = nil }

loaded["wmproto.lua"] = {
  copy = function(text) clip.held = text return true end,
  paste = function() return clip.held end,
}

function use(path)
  local name = path:match("^/Kosmos/Libraries/(.+)$")
  assert(name, "no such library here: " .. path)

  if not loaded[name] then loaded[name] = dofile("user/lib/" .. name) end

  return loaded[name]
end

local keys = use("/Kosmos/Libraries/keys.lua")
local fieldedit = use("/Kosmos/Libraries/fieldedit.lua")

local checks, fails = 0, 0

local function check(ok, what)
  if ok then
    checks = checks + 1
  else
    fails = fails + 1
    print("  " .. what)
  end
end

local function same(got, want, what)
  check(got == want, ("%s: %s, wanted %s"):format(what, tostring(got), tostring(want)))
end

local function measure(text) return 8 * (utf8.len(text) or #text) end

local function field(text, o)
  o = o or {}
  o.text, o.measure = text, measure
  o.again = function() return 100 end
  return fieldedit.attach(o)
end

-- A key held with modifiers, as the decoder makes it.
local key_with = keys.with

local SHIFT, CTRL = keys.SHIFT, keys.CTRL

--------------------------------------------------------------------------
-- Typing, the caret, and deleting.
--------------------------------------------------------------------------

do
  local f = field("")

  for _, ch in utf8.codes("diego@example.com") do f:key(ch) end
  same(f.text, "diego@example.com", "typed")
  same(f.caret, #f.text + 1, "the caret after what was typed")

  f:key(8)
  same(f.text, "diego@example.co", "Backspace takes the last character")

  f:key(keys.HOME)
  same(f.caret, 1, "Home")
  f:key(keys.DELETE)
  same(f.text, "iego@example.co", "Delete takes the one after the caret")
  f:key(("d"):byte())
  same(f.text, "diego@example.co", "a character typed at the caret")
  same(f.caret, 2, "and the caret after it")

  f:key(keys.END)
  f:key(0xF1)                                   -- ñ, two bytes
  same(f.text, "diego@example.co\u{F1}", "a character past ASCII")
  same(f.caret, #f.text + 1, "the caret past both of its bytes")
  f:key(127)
  same(f.text, "diego@example.co", "Backspace takes the whole character")

  local changes = 0
  local g = field("ab", { on_change = function() changes = changes + 1 end })

  g:key(("c"):byte())
  g:key(keys.LEFT)
  same(changes, 1, "on_change on an edit and not on a move")
  check(g:key(27), "Escape empties a field with words in it")
  same(g.text, "", "and it is empty")
  check(not g:key(27), "Escape is not an empty field's, so a sheet can close")

  local h = field("Mar", { on_sheet = true })

  check(not h:key(27) and h.text == "Mar", "Escape on a sheet is the sheet's, and the words stay")
end

--------------------------------------------------------------------------
-- The selection: Shift and the arrows, Control for a word.
--------------------------------------------------------------------------

do
  local f = field("hello world")

  f:key(keys.HOME)
  f:key(key_with(keys.RIGHT, SHIFT))
  f:key(key_with(keys.RIGHT, SHIFT))
  same(f:selected(), "he", "Shift-Right twice chooses two characters")

  f:key(keys.END)
  same(f:selected(), nil, "a move without Shift drops the selection")

  f:key(key_with(keys.LEFT, SHIFT | CTRL))
  same(f:selected(), "world", "Control-Shift-Left chooses the word before")

  f:key(("X"):byte())
  same(f.text, "hello X", "typing replaces what is chosen")

  f:key(key_with(keys.HOME, SHIFT))
  f:key(8)
  same(f.text, "", "Backspace takes what is chosen and nothing more")
end

--------------------------------------------------------------------------
-- The pointer: a click places the caret, a drag chooses, a double click a
-- word and a third the line.
--------------------------------------------------------------------------

do
  local f = field("diego example")

  same(f:place_at(0), 1, "a click at the start")
  same(f:place_at(8 * 3 + 2), 4, "a click inside a character goes to the nearer side")
  same(f:place_at(8 * 3 + 6), 5, "and past its middle, after it")
  same(f:place_at(1000), #f.text + 1, "a click past the end goes after the last character")

  f:press_at(f:place_at(8 * 2), false, 1000)
  same(f.caret, 3, "a press puts the caret there")
  same(f:selected(), nil, "and chooses nothing")

  f:drag_to(f:place_at(8 * 5))
  same(f:selected(), "ego", "a drag chooses from the press")

  f:press_at(f:place_at(8 * 8), false, 5000)
  f:press_at(f:place_at(8 * 8), false, 5050)
  same(f:selected(), "example", "a double click chooses the word")
  f:drag_to(f:place_at(0))
  same(f:selected(), "example", "a drag after it leaves the word chosen")

  f:press_at(f:place_at(8 * 8), false, 5090)
  same(f:selected(), "diego example", "a third click chooses the line")

  f:press_at(f:place_at(8 * 8), false, 9000)
  same(f:selected(), nil, "a press long after starts again")

  f:press_at(f:place_at(8 * 1), false, 20000)
  f:press_at(f:place_at(8 * 8), false, 20010)
  same(f:selected(), nil, "a second press somewhere else is not a double click")

  f:press_at(f:place_at(8 * 2), false, 30000)
  f:press_at(f:place_at(8 * 5), true, 30010)
  same(f:selected(), "ego", "Shift and a press stretch the selection")
end

--------------------------------------------------------------------------
-- Copy, cut and paste against the clipboard held here.
--------------------------------------------------------------------------

do
  local a = field("diego@example.com")
  local b = field("")

  clip.held = nil
  check(a:edit("selectall"), "select-all")
  same(a:selected(), "diego@example.com", "select-all chooses it all")
  check(a:edit("copy"), "copy")
  same(clip.held, "diego@example.com", "copy puts the chosen words in the clipboard")
  same(a.text, "diego@example.com", "and leaves them where they were")

  check(b:edit("paste"), "paste")
  same(b.text, "diego@example.com", "paste puts them in another field")
  same(b.caret, #b.text + 1, "with the caret after them")

  b:key(keys.HOME)
  b:key(key_with(keys.RIGHT, SHIFT | CTRL))
  check(b:edit("cut"), "cut")
  same(clip.held, "diego", "cut copies the chosen word")
  same(b.text, "@example.com", "and takes it out")

  clip.held = "one\ntwo\n"
  b:key(keys.END)
  b:edit("paste")
  same(b.text, "@example.comone two", "a paste of several lines is one line")

  local c = field("whole")
  clip.held = nil
  c:edit("copy")
  same(clip.held, "whole", "copy with nothing chosen copies the whole field")

  local empty = field("")
  check(not empty:edit("copy"), "an empty field has nothing to copy")
  check(not empty:can_edit("selectall"), "nor to select")
end

--------------------------------------------------------------------------
-- A secret field: bullets, no copy, no cut, and paste allowed.
--------------------------------------------------------------------------

do
  local p = field("hunter2", { secret = true })

  same(p:masked(p.text), ("\u{2022}"):rep(7), "a secret field draws a bullet a character")
  same(p:geometry(1000).caret_x, 8 * 7, "the caret after the bullets")

  clip.held = "kept"
  p:edit("selectall")
  check(not p:can_edit("copy"), "a secret field cannot be copied")
  check(not p:edit("copy"), "copy refuses")
  check(not p:edit("cut"), "cut refuses")
  same(clip.held, "kept", "and the clipboard still holds what it did")
  same(p.text, "hunter2", "and the password is still there")

  clip.held = "s3cret"
  p:key(keys.END)
  check(p:edit("paste"), "a secret field takes a paste")
  same(p.text, "hunter2s3cret", "the password pasted in")
end

--------------------------------------------------------------------------
-- A window setting the words under the caret, and what is drawn.
--------------------------------------------------------------------------

do
  local f = field("a long address that runs on")

  f.text = ""                                   -- set under the caret
  same(f:geometry(100).caret_x, 0, "a caret past new words comes inside them")

  f:set_text("example.com", true)
  same(f:selected(), "example.com", "set_text with all chooses it")

  f:set_text("0123456789abcdef")
  local g = f:geometry(8 * 10)
  same(g.from, 7, "the words scroll to keep the caret in the room")
  same(g.caret_x, 8 * 10, "and the caret at the room's end")

  f:key(keys.HOME)
  g = f:geometry(8 * 10)
  same(g.from, 1, "Home scrolls back to the start")
end

print(("fieldedit: %d checks, %d failed"):format(checks, fails))

if fails > 0 then os.exit(1) end
