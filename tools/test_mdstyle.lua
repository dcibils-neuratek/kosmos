-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Markdown as Text Editor reads it while it is written (`roadmap.md` 6zs):
-- what each line is, which of its bytes are its mark, and the bold, the
-- code and the links inside it. On this machine, since it is pure.
--
--   build/host/lua tools/test_mdstyle.lua

local md = assert(loadfile(arg and arg[1] or "user/lib/mdstyle.lua"))()

local passed, failed = 0, 0

local function check(condition, what)
  if condition then
    passed = passed + 1
  else
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

-- A line's spans, written out: "plain|*mark*|bold:words".
local function shape(s, in_code)
  local info = md.line(s, in_code)
  local out = {}

  for _, sp in ipairs(info.spans) do
    local text = s:sub(sp[1], sp[2])

    out[#out + 1] = sp[3] and (sp[3] .. ":" .. text) or text
  end

  return info, table.concat(out, "|")
end

local function is(s, kind, hang, want, what)
  local info, got = shape(s)

  check(info.kind == kind and info.hang == hang and got == want,
        ("%s: %s %d %q, not %s %d %q"):format(what, info.kind, info.hang, got,
                                               kind, hang, want))
end

-- What a line is.
is("# Grooves", "h1", 2, "Grooves", "a heading, its mark the hash and the space")
is("## Sound", "h2", 3, "Sound", "a second heading")
is("#### Deep", "h4", 5, "Deep", "a fourth heading is a fourth")
is("##### Deeper", "h5", 6, "Deeper", "a fifth")
is("###### Deepest", "h6", 7, "Deepest", "a sixth")
is("####### seven", "para", 0, "####### seven", "seven hashes are not a heading")
is("#hashtag", "para", 0, "#hashtag", "a hash with no space is not a heading")
is("- one", "item", 2, "one", "a bullet")
is("  * two", "item", 4, "two", "a bullet further in")
is("12. twelfth", "number", 4, "twelfth", "a numbered item")
is("- [ ] swing", "check", 6, "swing", "a checklist item")
is("> heard", "quote", 2, "heard", "a quotation")
is("---", "rule", 3, "", "a rule, all of it the mark")
is("   ", "blank", 0, "", "a blank line")
is("plain words", "para", 0, "plain words", "a paragraph")

local info = md.line("- [x] done", false)

check(info.checked and info.box == 4, "a ticked box, and where its x is")
check(not md.line("- [ ] open", false).checked, "an open box is not ticked")
check(md.line("    - deeper", false).level == 2, "a level from the indent")

-- Inside a line.
is("a **bold** b", "para", 0, "a |mark:**|bold:bold|mark:**| b", "bold between its marks")
is("an *it* here", "para", 0, "an |mark:*|italic:it|mark:*| here", "italic")
is("***both***", "para", 0, "mark:***|bolditalic:both|mark:***",
   "bold and italic at once")
is("run `x * y` now", "para", 0, "run |mark:`|code:x * y|mark:`| now",
   "a star inside code is code")
is("see [the server](audio.md).", "para", 0,
   "see |mark:[|link:the server|mark:](|url:audio.md|mark:)|.", "a link")
is("2 * 3 * 4", "para", 0, "2 * 3 * 4",
   "a star with a space after it is arithmetic, as CommonMark has it")
is("a * b", "para", 0, "a * b", "a star with nothing to close it is a star")
is("## A **big** one", "h2", 3, "A |mark:**|bold:big|mark:**| one", "bold in a heading")
is("it gained **`index`** for", "para", 0, "it gained |mark:**`|code:index|mark:`**| for",
   "bold round a code span is bold code, not a star and an italic")
is("**a `x**y` b**", "para", 0, "mark:**|bold:a |mark:`|code:x**y|mark:`|bold: b|mark:**",
   "a pair of stars inside code closes nothing")

-- Underscores: italic at a word's edge, never inside a name.
is("an _it_ here", "para", 0, "an |mark:_|italic:it|mark:_| here", "italic between underscores")
is("a __big__ one", "para", 0, "a |mark:__|bold:big|mark:__| one", "bold between two")
is("snake_case_name", "para", 0, "snake_case_name", "underscores inside a word are the word's")
is("_x_y", "para", 0, "_x_y", "an underscore with a letter after it closes nothing")
is("___both___", "para", 0, "mark:___|bolditalic:both|mark:___", "three underscores, both")
is("_ a_", "para", 0, "_ a_", "an underscore with a space after it opens nothing")

-- Escapes: a backslash makes a mark only itself.
is([[\*not\*]], "para", 0, [[mark:\|*not|mark:\|*]], "escaped stars are stars")
is([[a \*b* c]], "para", 0, [[a |mark:\|*b* c]], "an escaped star pairs with nothing")
is([[**a\*b**]], "para", 0, [[mark:**|bold:a|mark:\|bold:*b|mark:**]],
   "an escape inside bold is bold")
is([[`a\*b`]], "para", 0, [[mark:`|code:a\*b|mark:`]], "inside code a backslash is a backslash")
is([[a\b]], "para", 0, [[a\b]], "a backslash before a letter is a backslash")
is([=[[a\_b](u)]=], "para", 0, [=[mark:[|link:a|mark:\|link:_b|mark:](|url:u|mark:)]=],
   "an escape inside a link's words, linked")

-- Fenced code: the fence is a mark, what is inside is code and nothing else.
local fence, open = md.line("```lua", false)

check(fence.kind == "fence" and open, "a fence opens a block")

local inside, still = md.line("local a = **b**", true)

check(inside.kind == "code" and still and #inside.spans == 1
      and inside.spans[1][3] == "code", "inside a block, stars are code")

local closing, shut = md.line("```", true)

check(closing.kind == "fence" and not shut, "and a fence closes it")

-- What Return starts.
local lead, ends = md.continue("- [x] one")

check(lead == "- [ ] " and not ends, "after a ticked item, an open box")
lead, ends = md.continue("- [ ] ")
check(ends, "an empty item ends the list")
lead = md.continue("9. nine")
check(lead == "10. ", "after nine, ten")
lead = md.continue("  * nested")
check(lead == "  * ", "a bullet keeps its indent")
check(md.continue("words") == nil, "a paragraph starts nothing")

local above

lead, ends, above = md.continue("- milk", 1)
check(lead == nil and not ends and above, "the caret before the mark: a line above, not `- - milk`")
lead, ends, above = md.continue("- milk", 2)
check(above, "and the caret between the bullet and its space")
lead, ends, above = md.continue("- milk", 3)
check(lead == "- " and not above, "the caret at the words continues the list")
lead, ends, above = md.continue("1. one", 7)
check(lead == "2. " and not above, "and the caret at the end")
lead, ends, above = md.continue("- ", 1)
check(ends and not above, "an empty item ends the list, wherever the caret")
lead, ends, above = md.continue("- x", 4, true)
check(lead == nil and not ends and not above, "inside a code block nothing is a list")

-- Every byte after the mark is in exactly one span, in order.
for _, s in ipairs({ "a **b** *c* `d` [e](f) g", "## x", "- [ ] **y** z",
                     "***", "`unclosed", "[not](a link", "_a_ __b__ c_d \\* \\",
                     "###### six", "[x\\]](y) \\_z_" }) do
  local i = md.line(s, false)
  local at = i.hang + 1

  for _, sp in ipairs(i.spans) do
    if sp[1] ~= at then at = -1 break end
    at = sp[2] + 1
  end

  check(at == #s + 1 or (#i.spans == 0 and i.hang >= #s),
        ("the spans of %q are its bytes, each once"):format(s))
end

-- And as Preview reads it (`markdown.page`): the marks left out, a paragraph
-- a line, a table's columns lined up, and every byte in a span.
use = use or function(path)
  if path == "/Kosmos/Libraries/mdstyle.lua" then return md end
  error("test_mdstyle: nothing here answers " .. path)
end

local markdown = assert(loadfile("user/lib/markdown.lua"))()
local text, infos = markdown.page(table.concat({
  "# A **big** title",
  "Words with **bold**, *italic* and `x * y` in code,",
  "and **bold across",
  "two lines**, by [the plan](plans/one.md).",
  "",
  "- an item that goes",
  "  on, with *emphasis*",
  "  - a level in",
  "- [x] done",
  "12) twelfth",
  "> a quotation",
  "> in two lines",
  "",
  "---",
  "| Kind | **Shown** |",
  "|---|---|",
  "| A picture | yes |",
  "```",
  "local a = **b**",
  "",
  "return a",
  "```",
  "it gained **`index`** for",
}, "\n"))

local want = {
  { "h1", "A big title" },
  { "blank", "" },
  { "para", "Words with bold, italic and x * y in code, and bold across two lines, by the plan." },
  { "blank", "" },
  { "item", "an item that goes on, with emphasis" },
  { "item", "a level in" },
  { "check", "done" },
  { "number", "12) twelfth" },
  { "blank", "" },
  { "quote", "a quotation in two lines" },
  { "blank", "" },
  { "rule", "" },
  { "blank", "" },
  { "code", "Kind       Shown" },
  { "code", "A picture  yes" },
  { "blank", "" },
  { "code", "local a = **b**" },
  { "code", "" },
  { "code", "return a" },
  { "blank", "" },
  { "para", "it gained index for" },
}

local lines, style, state = {}, markdown.style(infos), false

for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end

check(#lines == #want and #infos == #want,
      ("the page is %d lines and %d infos, not %d"):format(#lines, #infos, #want))

for i, w in ipairs(want) do
  local info, after = style(lines[i], state)
  local at = (info.hang or 0) + 1

  state = after
  check(info.kind == w[1] and lines[i] == w[2],
        ("the page's line %d is %s %q, not %s %q"):format(i, info.kind, tostring(lines[i]), w[1], w[2]))

  for _, sp in ipairs(info.spans) do
    check(sp[1] == at, ("a gap in the spans of %q"):format(lines[i]))
    at = sp[2] + 1
  end

  check(#info.spans == 0 or at == #lines[i] + 1, ("the spans of %q end short"):format(lines[i]))
end

check(infos[6] and infos[6].level == 1 and infos[7].checked == true and infos[8].hang == 4,
      "an item's level, a ticked box or a number's mark was lost")

do
  local link

  for _, sp in ipairs(infos[3].spans) do
    if sp[3] == "link" then link = sp end
  end

  check(link and lines[3]:sub(link[1], link[2]) == "the plan" and link[4] == "plans/one.md",
        "the page's link does not say where it goes")
end

-- The link a byte is in, for Control and a click.
do
  local s = "see [the plan](plans/one.md) and `[no](x)` or [none]()"
  check(md.link_at(s, 7) == "plans/one.md" and md.link_at(s, 20) == "plans/one.md", "a link's address")
  check(md.link_at(s, 2) == nil and md.link_at(s, 36) == nil and md.link_at(s, 48) == nil,
        "a link outside one, in code, or with no address")
end

if failed > 0 then
  print(("FAIL: %d of %d checks on Markdown as it is written"):format(failed, passed + failed))
  os.exit(1)
end

print(("PASS: %d checks on Markdown as it is written (headings, bullets, numbers, "
       .. "checklists, quotations, rules and fences; bold, italic, code and links "
       .. "inside a line, underscores and escapes; what Return starts, and "
       .. "not from a mark or in code; every byte in one span) and as "
       .. "Preview reads it, through the same reader"):format(passed))
