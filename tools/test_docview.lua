-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Text Editor's page, the part of it that is arithmetic (`roadmap.md` 6zs):
-- where a line breaks into rows, and the steps a caret takes being whole
-- characters. Measured here by a stand-in face - one unit a character - so
-- every answer below can be worked out by hand.
--
--   build/host/lua tools/test_docview.lua

-- `docview.lua` asks for its neighbours by their places in the running
-- system; here they are the files beside it.
local function use(path)
  local name = path:match("([^/]+)$")

  -- The clipboard is the window manager's; nothing here copies.
  if name == "wmproto.lua" then return {} end
  if name == "pagedraw.lua" then return {} end      -- nothing here draws

  return assert(loadfile("user/lib/" .. name))()
end

local chunk = assert(loadfile(arg and arg[1] or "user/lib/docview.lua", "t",
                              setmetatable({ use = use }, { __index = _G })))
local docview = chunk()

local passed, failed = 0, 0

local function check(condition, what)
  if condition then
    passed = passed + 1
  else
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

-- One unit a character, whatever its bytes.
local function chars(s) return utf8.len(s) or #s end

-- How wide bytes `a` to `b` of `s` are, in that face.
local function over(s)
  return function(a, b) return chars(s:sub(a, b)) end
end

local function rows(s, width, from)
  local out = {}

  for _, r in ipairs(docview.wrap(s, width, over(s), from)) do
    out[#out + 1] = s:sub(r[1], r[2])
  end

  return table.concat(out, "|")
end

local function wraps(s, width, want, what)
  local got = rows(s, width)

  check(got == want, ("%s: %q, not %q"):format(what, got, want))
end

wraps("", 10, "", "an empty line is one empty row")
wraps("hello world", 20, "hello world", "a line that fits is one row")
wraps("hello world", 8, "hello |world", "a break after the space, which stays on its row")
wraps("aa bb cc", 4, "aa |bb |cc", "each word on a row of its own when two do not fit")
wraps("aa bb cc", 5, "aa bb |cc", "and two to a row when they just do")
wraps("abcdefghij", 4, "abcd|efgh|ij", "a word wider than a row, cut where it stops fitting")
wraps("a bcdefgh", 4, "a |bcde|fgh", "a long word after a short one starts a row, then is cut")
wraps("éééé", 2, "éé|éé", "a cut at a character, never inside one")
wraps("x\xc3", 1, "x|\xc3", "a stray byte at the end is still a place")
wraps("one  two", 4, "one  |two", "every space after a word stays with it")
check(docview.wrap("anything", nil, over("anything"))[1][2] == 8,
      "no width - lines that do not wrap - is the whole line")

-- A styled line's hanging mark is not wrapped with its words.
check(rows("## a heading that wraps", 8, 4) == "a |heading |that |wraps",
      "from the words after the mark: " .. rows("## a heading that wraps", 8, 4))
check(rows("# ", 8, 3) == "", "a mark and nothing after it is one empty row")
check(docview.wrap("# ", 8, over("# "), 3)[1][1] == 3,
      "and that row starts after the mark")

-- The pieces cover the line, in order, with nothing missing or twice.
local text = "the quick brown fox jumps over the lazy dog and keeps going"

for width = 1, 30 do
  local list = docview.wrap(text, width, over(text))
  local joined, at = {}, 1

  for _, r in ipairs(list) do
    if r[1] ~= at then joined = nil break end

    joined[#joined + 1] = text:sub(r[1], r[2])
    at = r[2] + 1
  end

  check(joined and table.concat(joined) == text and at == #text + 1,
        ("the rows at width %d are the line, each byte once"):format(width))
end

-- Steps between characters.
local s = "aé b"

check(docview.next_char(s, 1) == 2, "after a is é")
check(docview.next_char(s, 2) == 4, "after é, two bytes, is the space")
check(docview.prev_char(s, 4) == 2, "before the space is é, at its first byte")
check(docview.prev_char(s, 2) == 1, "before é is a")
check(docview.prev_char(s, 1) == 1, "and nothing is before the first")
check(docview.next_char(s, #s) == #s + 1, "after the last is the end")

--------------------------------------------------------------------------
-- The page itself, keys and clicks, over a stand-in kit: every byte ten
-- pixels wide and every face ten high, so a click at a byte can be aimed.
--------------------------------------------------------------------------

local md = assert(loadfile("user/lib/mdstyle.lua"))()
local keys = assert(loadfile("user/lib/keys.lua"))()

local clock = 0

gfx = { height = function() return 10 end,
        measure = function(text) return #text * 10 end }
sys = { ticks = function() return clock end }

local kit = {
  theme = {}, SCROLL_W = 10, WHEEL_ROWS = 3,
  view = function(spec) return { x = spec.x or 0, y = spec.y or 0, w = spec.w, h = spec.h } end,
  scrollbar_mouse = function() return nil end,
  double_click_ticks = function() return 100 end,
}

local function page(text, markdown)
  return docview.new(kit, { x = 0, y = 0, w = 900, h = 600, text = text, wrap = false,
                            faces = function(kind) return kind end,
                            style = markdown and md.line or nil,
                            continue = markdown and md.continue or nil })
end

local function caret(p) return p.buf.cy, p.buf.cx end

local TAB, SHIFT_TAB = 9, keys.with(9, keys.SHIFT)

-- a1: Tab nests a list item and Shift-Tab brings it back, the caret going
-- with its words.
local p = page("- milk\n", true)

check(p.takes_tab, "the page takes Tab, so Tab stays in the document")
p.buf:place(1, 4, false)
check(p:key(TAB) and p:content() == "  - milk\n", "Tab on an item indents it two spaces: "
      .. ("%q"):format(p:content()))
check(select(2, caret(p)) == 6, "and the caret moves with the words")
p:key(SHIFT_TAB)
check(p:content() == "- milk\n", "Shift-Tab takes the level off: " .. ("%q"):format(p:content()))

p = page("- [ ] swing\n> heard\n1. one\n", true)
p.buf:place(1, 3, false)
p:key(TAB)
p.buf:place(2, 3, false)
p:key(TAB)
p.buf:place(3, 3, false)
p:key(TAB)
check(p:content() == "  - [ ] swing\n  > heard\n  1. one\n",
      "a checklist item, a quotation and a number nest too: " .. ("%q"):format(p:content()))

p = page("words\n", true)
p.buf:place(1, 2, false)
p:key(TAB)
check(p:content() == "w ords\n", "elsewhere Tab spaces to the next stop: " .. ("%q"):format(p:content()))

p = page("```\n- x\n```\n", true)
p.buf:place(2, 1, false)
p:key(TAB)
check(p:content() == "```\n  - x\n```\n" and select(2, caret(p)) == 3,
      "a list inside a code block is spaced over as code, the caret after the spaces")

p = page("- a\n- b\n", true)
p.buf:select(1, 1, 2, 4)
p:key(TAB)
check(p:content() == "  - a\n  - b\n", "a selection of items nests them all")
p.buf:undo()
check(p:content() == "- a\n- b\n", "as one step to undo")

p = page("plain\n")
p:key(TAB)
check(p:content() == "  plain\n", "a page with no style spaces too")
check(not p:key(keys.with(9, keys.CTRL)) and p:content() == "  plain\n",
      "Control-Tab is not the page's, so the window moves the focus")

-- a4: Control-Shift-Z redoes, and Control-Y still does.
p = page("")
p:key(string.byte("a"))
p:key(26)
check(p:content() == "\n", "Control-Z undoes")
check(p:key(keys.with(122, keys.CTRL | keys.SHIFT)) and p:content() == "a\n",
      "Control-Shift-Z redoes: " .. ("%q"):format(p:content()))
p:key(26)
p:key(25)
check(p:content() == "a\n", "and Control-Y still redoes")

-- a5: a link's caret waits in the parentheses.
p = page("see this\n", true)
p.buf:select(1, 5, 1, 9)
p:link()
check(p:content() == "see [this]()\n" and select(2, caret(p)) == 12 and not p.buf:selection(),
      "Link puts the caret inside the parentheses: " .. ("%q %d"):format(p:content(), select(2, caret(p))))
p:insert("a.md")
check(p:content() == "see [this](a.md)\n", "ready for the address")
p = page("x\n", true)
p.buf:place(1, 2, false)
p:link()
check(p:content() == "x[]()\n" and select(2, caret(p)) == 3,
      "with nothing selected the caret goes between the brackets")

-- b4: Return in a list mark, and inside a code block.
p = page("- milk\n", true)
p.buf:place(1, 1, false)
p:key(13)
check(p:content() == "\n- milk\n", "Return before the mark makes a plain line above: "
      .. ("%q"):format(p:content()))
check(p.buf.cy == 2 and p.buf.cx == 1, "and the caret stays with the item")
p = page("- milk\n", true)
p.buf:place(1, 2, false)
p:key(13)
check(p:content() == "\n- milk\n", "and inside the mark, never `- - milk`")
p = page("- milk\n", true)
p.buf:place(1, 7, false)
p:key(13)
check(p:content() == "- milk\n- \n", "Return after an item still starts the next")
p = page("```\n- x\n```\n", true)
p.buf:place(2, 4, false)
p:key(13)
check(p:content() == "```\n- x\n\n```\n", "inside a code block Return starts no item: "
      .. ("%q"):format(p:content()))

-- b5: two clicks a word, three the line, aimed at byte `x` of line one.
p = page("one two three\n")

local function click(x, dt)
  clock = clock + (dt or 10)
  p:mouse("press", 26 + (x - 1) * 10 + 2, 22 + 5)
  p:mouse("release", 26 + (x - 1) * 10 + 2, 22 + 5)
end

click(6)
check(not p.buf:selection() and select(2, caret(p)) == 6, "one click places the caret")
click(6)
check(p.buf:selected() == "two", "two select the word: " .. tostring(p.buf:selected()))
p:mouse("move", 26 + 12 * 10, 27)
check(p.buf:selected() == "two", "and a drag after them leaves the word")
click(6)
check(p.buf:selected() == "one two three", "three select the line: " .. tostring(p.buf:selected()))
click(6)
check(not p.buf:selection(), "and a fourth places the caret again")
click(6, 500)
click(6, 500)
check(not p.buf:selection(), "two clicks far apart in time are two single clicks")
click(2)
click(10)
check(not p.buf:selection(), "and two in different places too")

-- c2: formatting taken off again, the words kept selected.
p = page("a word here\n", true)
p.buf:select(1, 3, 1, 7)
p:surround("**", "**")
check(p:content() == "a **word** here\n" and p.buf:selected() == "word",
      "bold goes on and the word stays selected")
p:surround("**", "**")
check(p:content() == "a word here\n" and p.buf:selected() == "word",
      "and asked again comes off, the word still selected: " .. ("%q"):format(p:content()))
p.buf:select(1, 3, 1, 7)
p:surround("**", "**")
p.buf:select(1, 3, 1, 11)
p:surround("**", "**")
check(p:content() == "a word here\n" and p.buf:selected() == "word",
      "off too when the marks are inside the selection")
p.buf:undo()
check(p:content() == "a **word** here\n", "taking them off is one step to undo")
p.buf:select(1, 5, 1, 9)
p:surround("*", "*")
check(p:content() == "a ***word*** here\n",
      "italic on bold words adds italic, since two stars are not one: " .. ("%q"):format(p:content()))
p:surround("*", "*")
check(p:content() == "a **word** here\n", "and takes it off again, leaving the bold")
p.buf:select(1, 5, 1, 9)
p:surround("`", "`")
p:surround("`", "`")
check(p:content() == "a **word** here\n" and p.buf:selected() == "word", "code toggles the same way")

-- b10: Windows' line endings, through the page.
p = page("one\r\ntwo\r\n")
check(#p.buf.lines == 2 and p.buf.lines[1] == "one", "\\r\\n is a line break on the page")
check(p:content() == "one\r\ntwo\r\n", "and the file is written back with them")

-- c4: the deeper headings are drawn in the body's bold unless the
-- application says its `faces` has them. The stand-in's "h4" is twice as
-- tall as anything else, so the row says which face it got.
gfx.height = function(face) return (face == "h4") and 20 or 10 end
p = page("#### four\n", true)
check(select(3, p:caret_at()) == 15, "a fourth-level heading in the bold, by default")
p = docview.new(kit, { x = 0, y = 0, w = 900, h = 600, text = "#### four\n", wrap = false,
                       faces = function(kind) return kind end, headings = 6,
                       style = md.line, continue = md.continue })
check(select(3, p:caret_at()) == 31, "and in its own face when `faces` has one")
gfx.height = function() return 10 end

-- Control and a click on a link opens it, on the release over the same link.
-- `ui.click` itself, out of the kit's file.
do
  local f = assert(io.open("user/lib/ui.lua"))
  local source = f:read("a")
  f:close()
  local body = assert(source:match("\n(function ui%.click%(.-\nend)\n"), "ui.click is not in ui.lua")
  assert(load(body, "ui.click", "t", { ui = kit }))()
end

do
  local opened = {}
  local q = docview.new(kit, { x = 0, y = 0, w = 900, h = 600, text = "a [bc](d.md) wrng `wrng`\n```\nwrng\n```\n",
                               wrap = false, faces = function(kind) return kind end, style = md.line,
                               link_at = md.link_at, on_link = function(to) opened[#opened + 1] = to end,
                               speller = { words = function(_, line)
                                 local out, at = {}, 1
                                 while true do
                                   local a = line:find("wrng", at, true)
                                   if not a then return out, "en-US" end
                                   out[#out + 1], at = { at = a, len = 4 }, a + 4
                                 end
                               end } })

  local function at(x) return 26 + (x - 1) * 10 + 2, 27 end
  local function send(action, x, mods) local px, py = at(x) q:mouse(action, px, py, mods) end

  send("press", 4) send("release", 4)
  check(#opened == 0, "a click alone opened a link")
  send("press", 4, keys.CTRL) send("release", 4)
  check(opened[1] == "d.md", "Control and a click did not open the link")
  send("press", 4, keys.CTRL) send("release", 15)
  check(#opened == 1, "a press let go off the link opened it")

  local px, py = at(15)
  check((q:misspelled(px, py) or {}).word == "wrng", "the misspelled word is not found")
  px, py = at(20)
  check(q:misspelled(px, py) == nil, "code is checked for spelling")
  q.buf:place(3, 1, false)
  local bad = q:misspelled(at(1), 27 + 2 * 20)
  check(bad == nil, "a fenced block is checked for spelling")
end

if failed > 0 then
  print(("FAIL: %d of %d checks on the document's page"):format(failed, passed + failed))
  os.exit(1)
end

print(("PASS: %d checks on the document's page (rows broken after a word's "
       .. "spaces, a word wider than a row cut at a character, every width "
       .. "covering the line exactly, the caret's steps whole characters; Tab "
       .. "nesting a list, redo, a link's caret, Return in a mark and in code, "
       .. "double and triple clicks, formatting taken off, Windows' line endings)")
      :format(passed))
