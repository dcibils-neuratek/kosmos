-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A document's own styles on the host (`docs/write.md` R2): one updated,
-- added, renamed and deleted, and what the paragraphs wearing it become.

local dir = ... or "user/lib/"
local loaded = {}

function use(path)
  local name = path:match("^/Kosmos/Libraries/(.+)$")
  if not loaded[name] then
    loaded[name] = dofile((name == "stylebook.lua" and dir or "user/lib/") .. name)
  end
  return loaded[name]
end

tabletext = dofile("user/init/tabletext.lua")

local richtext = use("/Kosmos/Libraries/richtext.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")
local stylebook = use("/Kosmos/Libraries/stylebook.lua")
local checks, fails = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then fails = fails + 1 print("  FAIL: " .. what) end
end

local function by(styles)
  local out = {}
  for _, s in ipairs(styles) do out[s.name] = s end
  return out
end

local made = writedoc.new()
made.body = {
  { style = "Heading 1", runs = { { text = "Head" } } },
  { style = "Body", runs = { { text = "one " }, { text = "two", weight = "Bold", size_pt = 14 } } },
  { style = "Body", align = "right", runs = { { text = "three", colour = "#ff0000", comment = 1 } } },
  { style = "Body", table = { columns = 2, header = false, rows = {
    { { style = "Body", runs = { { text = "a", weight = "Bold" } } },
      { style = "Caption", runs = { { text = "b" } } } } } } },
}
made.comments = { { id = 1, text = "why" } }
local doc = assert(writedoc.check(made))
local styles, body = doc.styles, doc.body

-- Updated from "two": bold and 14 points.
do
  local look, layout = richtext.look_at(body, { para = 2, at = 7 }, by(styles))
  local fields = {}
  for k, v in pairs(look) do fields[k] = v end
  for k, v in pairs(layout) do fields[k] = v end

  local s2, b2 = stylebook.update(styles, body, "Body", fields)
  local names = by(s2)

  check(names.Body.weight == "Bold" and names.Body.size_pt == 14 and by(styles).Body.weight ~= "Bold",
        "the style takes the look, and the old one is as it was")
  check(#s2 == #styles and names.Body.next == by(styles).Body.next, "the same styles, the same next")
  check(#b2[2].runs == 1 and b2[2].runs[1].weight == nil and b2[2].runs[1].text == "one two",
        "what was the text's own is the style's")
  check(b2[3].align == "right" and b2[3].runs[1].colour == "#ff0000" and b2[3].runs[1].comment == 1,
        "another paragraph keeps what is its own")
  check(b2[4].table.rows[1][1].runs[1].weight == nil, "a cell in the style follows")
  check(b2[1] == body[1] and b2[4].table.rows[1][2].style == "Caption"
        and b2[4].table.rows[1][2].runs[1].text == "b",
        "a paragraph in another style is the same table")
  check(body[2].runs[2].weight == "Bold", "the old body is not touched")

  doc.styles, doc.body = s2, b2
  check(writedoc.check(doc) ~= nil, "a document its file can hold")
  doc.styles, doc.body = styles, body
end

-- Added after Body, a copy.
local added
do
  local s2, b2 = stylebook.add(styles, body, " Aside ", "Body", { italic = true })
  added = s2
  local a = by(s2).Aside
  check(#s2 == #styles + 1 and a and a.italic and a.next == "Aside", "a style added, its name trimmed")
  check(a.face == by(styles).Body.face and a.after_pt == by(styles).Body.after_pt, "whole from the one it was made from")
  check(b2 == body, "the text not touched")
  for i, s in ipairs(s2) do if s.name == "Aside" then check(s2[i - 1].name == "Body", "after its parent") end end
  local none, why = stylebook.add(styles, body, "body", "Body", {})
  check(none == nil and why:find("Body"), "a name taken, in any case, refused")
  check(stylebook.add(styles, body, "  ", "Body", {}) == nil, "no name refused")
  check(stylebook.add(styles, body, ("x"):rep(61), "Body", {}) == nil, "a name too long refused")
end

-- Renamed.
do
  local s2, b2 = stylebook.rename(styles, body, "Body", "Text")
  local names = by(s2)
  check(names.Text and not names.Body and names["Heading 1"].next == "Text", "renamed, and where another names it next")
  check(b2[2].style == "Text" and b2[4].style == "Text" and b2[4].table.rows[1][1].style == "Text"
        and b2[4].table.rows[1][2].style == "Caption", "and on every paragraph and cell wearing it")
  check(b2[2].runs[2].weight == "Bold" and #b2[2].runs == 2, "their looks as they were")
  check(stylebook.rename(styles, body, "Body", "Caption") == nil, "a name another has refused")
  check(stylebook.rename(styles, body, "Body", "BODY"), "its own name in other letters taken")
end

-- Deleted.
do
  local worn = richtext.restyle(body, { para = 2, at = 1 }, { para = 2, at = 1 }, "Aside", by(added))
  check(worn[2].style == "Aside", "a paragraph put in the new style")
  local s2, b2 = stylebook.delete(added, worn, "Aside", "Body")
  check(#s2 == #styles and b2[2].style == "Body", "deleted, its paragraphs in Body")
  check(stylebook.delete(added, worn, "Body", "Body") == nil, "the one they fall back to stays")
end

-- Character styles.
do
  local raw = writedoc.new()
  raw.body = {
    { style = "Body", runs = { { text = "an " }, { text = "odd", char_style = "Emphasis", italic = true },
                               { text = " word", char_style = "Nobody" } } },
    { style = "Quote", runs = { { text = "said", char_style = "Emphasis", italic = false, colour = "#ff0000" } } },
    { style = "Body", runs = { { text = "none" } } },
  }
  local d = assert(writedoc.check(raw))
  local names, b = writedoc.by_name(d), d.body

  check(b[1].runs[2].char_style == "Emphasis" and b[1].runs[2].italic == nil, "what the style says already is not the run's own")
  check(b[1].runs[3].char_style == nil, "a character style the document does not have is none")
  check(b[2].runs[1].italic == false, "a run's own field stands over its character style")
  check(richtext.look(b[1].runs[2], names.Body, names).italic == true
        and richtext.look(b[2].runs[1], names.Quote, names).italic == false, "and is how the words look")

  -- Typed at its end, the words are emphasised; at a link's they are not.
  local typed = richtext.type(b, { para = 1, at = 7 }, "er")
  check(typed[1].runs[2].text == "odder" and typed[1].runs[2].char_style == "Emphasis", "typing goes on in the style")
  typed = richtext.type(b, { para = 1, at = 7 }, "er", { char_style = false })
  check(typed[1].runs[2].text == "odd" and typed[1].runs[3].text == "er word", "and out of it when none is chosen")

  local c2, b2 = stylebook.char_update(d.styles, d.char_styles, b, "Emphasis", { colour = "#ff0000" })
  local n2 = writedoc.by_name({ styles = d.styles, char_styles = c2 })
  check(c2[1].italic == true and c2[1].colour == "#ff0000" and d.char_styles[1].colour == nil, "updated, and the old one as it was")
  check(b2[2].runs[1].colour == nil and b2[2].runs[1].italic == false
        and richtext.look(b2[1].runs[2], n2.Body, n2).colour == "#ff0000", "every word that wears it follows")
  check(b2[3] == b[3], "a paragraph without it is the same table")

  local styles2, b3 = stylebook.update(d.styles, b, "Quote", { italic = false }, d.char_styles)
  check(b3[2].runs[1].italic == false and b3[2].runs[1].char_style == "Emphasis"
        and #styles2 == #d.styles, "a paragraph's style updated under a character style")

  check(stylebook.char_add(d.styles, d.char_styles, b, "strong", {}) == nil, "a name taken is refused")
  local c4 = stylebook.char_add(d.styles, d.char_styles, b, "Body", { underline = true, align = "left" })
  check(c4 and c4[#c4].name == "Body" and c4[#c4].align == nil, "a paragraph style's name is free, and a layout is not a character's")

  local c5, b5 = stylebook.char_rename(d.styles, d.char_styles, b, "Emphasis", "Stress")
  check(c5[1].name == "Stress" and b5[1].runs[2].char_style == "Stress", "renamed where it is worn")

  local c6, b6 = stylebook.char_delete(d.styles, d.char_styles, b, "Emphasis")
  check(#c6 == #d.char_styles - 1 and #b6[1].runs == 1 and b6[2].runs[1].colour == "#ff0000", "deleted, the words keep only their own")

  local again = assert(writedoc.check(tabletext.decode(tabletext.encode(d))))
  check(tabletext.encode(again) == tabletext.encode(d), "a document with them is saved and opened equal")
end

print(("stylebook: %d checks, %d failed"):format(checks, fails))
os.exit(fails == 0)
