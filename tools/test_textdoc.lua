-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Text and Markdown read into Write's document, and a document written as
-- HTML, Markdown and text (`user/lib/textdoc.lua`, `user/lib/richhtml.lua`).

local loaded = {}

function use(path)
  local name = path:match("([^/]+)$")
  loaded[name] = loaded[name] or dofile("user/lib/" .. name)
  return loaded[name]
end

local textdoc  = use("/Kosmos/Libraries/textdoc.lua")
local richhtml = use("/Kosmos/Libraries/richhtml.lua")
local richtext = use("/Kosmos/Libraries/richtext.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")

local checks = 0

local function same(got, want, what)
  checks = checks + 1
  if got ~= want then
    error(("%s:\n  got  %q\n  want %q"):format(what, tostring(got), tostring(want)), 2)
  end
end

local function has(text, piece, what)
  checks = checks + 1
  if not text:find(piece, 1, true) then error(("%s: no %q in\n%s"):format(what, piece, text), 2) end
end

-- Plain text.
local doc = assert(textdoc.plain("\239\187\191One\r\n\r\n  Two\n"))

same(#doc.body, 3, "a paragraph for each line")
same(richtext.plain(doc.body[1]), "One", "the mark at the start and the carriage return go")
same(richtext.plain(doc.body[2]), "", "an empty line")
same(richtext.plain(doc.body[3]), "  Two", "spaces stay")
same(richhtml.text(doc.body, { by_name = writedoc.by_name(doc) }), "One\n\n  Two\n", "text and back")
same(richtext.plain(assert(textdoc.plain("caf\233")).body[1]), "caf\u{e9}", "Latin-1")
same(textdoc.plain("a\0b"), nil, "bytes that are not text")
same(#assert(textdoc.plain("")).body, 1, "an empty file has a paragraph")
same(#assert(textdoc.markdown("")).body, 1, "and an empty Markdown file")

-- Markdown.
local SOURCE = [[
# Garden

Some **bold**, some *italic* and `code_x`, with
[a page](https://kosmos.example/a) in it.

## Beds

- one
- two
   - inside
- three

1. first
2. second

> Quoted
> twice

### Small

```
let x = 1
  y
```

---

| Plant | Water |
| --- | --- |
| Basil | **daily** |

A 2 \* 3 \* 4 sum.
]]

doc = assert(textdoc.markdown(SOURCE))

local body, by_name = doc.body, writedoc.by_name(doc)

same(body[1].style, "Heading 1", "a heading")
same(richtext.plain(body[2]), "Some bold, some italic and code_x, with a page in it.", "lines joined, marks out")

local looks = {}
for _, r in ipairs(body[2].runs) do
  if r.char_style or r.link then looks[#looks + 1] = r.text .. "=" .. (r.char_style or r.link) end
end
same(table.concat(looks, " "), "bold=Strong italic=Emphasis code_x=Code a page=https://kosmos.example/a", "looks")

same(body[4].list, "bullet", "a bullet")
same(body[6].indent_left_mm, 6, "one inside another")
same(body[7].indent_left_mm or 0, 0, "and out again")
same(body[9].list, "number", "a numbered item")
same(body[10].style, "Quote", "a quotation")
same(richtext.plain(body[10]), "Quoted twice", "its lines joined")
same(body[11].style, "Heading 3", "a heading the document did not have")
same(by_name["Heading 3"] ~= nil, true, "has its style")
same(richtext.plain(body[12]), "let x = 1\n  y", "a code block in one paragraph")
same(body[14].table.columns, 2, "a table")
same(body[14].table.rows[2][2].runs[1].char_style, "Strong", "bold in a cell")
same(richtext.plain(body[15]), "A 2 * 3 * 4 sum.", "escaped stars")

-- The Markdown written is read as the same document, and written the same.
local written = richhtml.markdown(body, { by_name = by_name })
local again = assert(textdoc.markdown(written))

same(#again.body, #body, "as many paragraphs after a round trip")
for i in ipairs(body) do
  same(richtext.plain(again.body[i] or {}), richtext.plain(body[i]), "paragraph " .. i)
  same(again.body[i].style, body[i].style, "its style, " .. i)
end
same(richhtml.markdown(again.body, { by_name = writedoc.by_name(again) }), written, "and written the same")

-- Words that would be read as marks.
for _, s in ipairs{ "# not a heading", "- not an item", "1. not a number", "> not a quote", "2 * 3 * 4",
                    "a_b and _c_", "[x](y)", "`tick`", "back\\slash", "a * b", "--- dashes", "+ plus" } do
  local one = writedoc.new()
  one.body = { { style = writedoc.BODY, runs = { { text = s } } } }
  local back = assert(textdoc.markdown((richhtml.markdown(one.body, { by_name = writedoc.by_name(one) }))))
  same(richtext.plain(back.body[1]), s, "words kept")
  same(back.body[1].style .. (back.body[1].list or ""), writedoc.BODY, "and still a paragraph: " .. s)
end

-- HTML.
local html = richhtml.html(body, { by_name = by_name })

has(html, '<h1 class="heading-1">Garden</h1>', "a heading")
has(html, "<strong>bold</strong>", "bold")
has(html, "<em>italic</em>", "italic")
has(html, '<a href="https://kosmos.example/a">a page</a>', "a link")
has(html, "<ul>\n<li", "a list")
has(html, "<ol>\n<li", "a numbered list")
has(html, "<th class=\"body\">Plant</th>", "a table's header")
has(html, "<blockquote", "a quotation")

local odd = { { style = writedoc.BODY, align = "center", runs = {
  { text = "<b> & \"q\"", colour = "#ff0000", face = "IBM Plex Mono" }, { text = "under", underline = true } } },
  { picture = { name = "pictures/1.png", width_mm = 80 } }, { shape = { kind = "star", width_mm = 10, height_mm = 10 } } }
local page, left = richhtml.html(odd, { pictures = function() return "a b.png" end })

has(page, "&lt;b&gt; &amp; &quot;q&quot;", "marks escaped")
has(page, "color:#ff0000", "a colour")
has(page, "text-align:center", "a paragraph's place")
has(page, "text-decoration:underline", "an underline")
has(page, '<img src="a b.png" alt="" style="width:80mm">', "a picture")
same(left, 1, "a shape has nowhere to go")
same(select(2, richhtml.html(odd)), 2, "nor a picture nobody has a place for")

local whole = richhtml.page(doc, { title = "A & B" })
has(whole, "<title>A &amp; B</title>", "a page's title")
has(whole, "th[class]{background", "a header row set apart")
has(whole, "let x = 1<br>  y", "a line in code, its spaces kept")
has(whole, "white-space:pre-wrap", "as the page shows them")
has(whole, ".heading-1{", "its styles")
has(whole, "strong{font-weight:", "and its characters'")

-- A table of contents.
table.insert(doc.body, 1, { style = writedoc.BODY, contents = { levels = 2 } })
doc = assert(writedoc.check(doc))
html = richhtml.html(doc.body, { by_name = by_name })
has(html, '<p style="margin:0 0 0 0mm"><a href="#h2">Garden</a></p>', "an entry that goes to its heading")
has(html, '<h1 id="h2" class="heading-1">Garden</h1>', "and the heading it goes to")
has(richhtml.markdown(doc.body, { by_name = by_name }), "- Garden\n   - Beds\n\n# Garden", "a list in Markdown")
has(richhtml.text(doc.body, { by_name = by_name }), "Garden\n  Beds\n\nGarden\n", "lines in text")

-- Footnotes.
local foot = { { style = writedoc.BODY, runs = { { text = "One" }, { text = richtext.NOTE, note = "First & last" },
                                                 { text = " two" }, { text = richtext.NOTE, note = "Second" } } } }
html = richhtml.html(foot, { by_name = by_name })
has(html, 'One<sup id="r1"><a href="#n1">1</a></sup> two', "a footnote's number")
has(html, '<li id="n1">First &amp; last <a href="#r1">', "and its words")
has(richhtml.markdown(foot, { by_name = by_name }), "One[^1] two[^2]\n\n[^1]: First & last\n\n[^2]: Second\n",
    "footnotes in Markdown")
has(richhtml.text(foot, { by_name = by_name }), "One[1] two[2]\n\n[1] First & last\n[2] Second\n", "and in text")

-- Columns, which only a web page keeps.
local parts = { { style = writedoc.BODY, runs = { { text = "One" } } },
                { style = writedoc.BODY, list = "bullet", runs = { { text = "Two" } },
                  section = { columns = { count = 2, gap_mm = 8 } } },
                { style = writedoc.BODY, list = "bullet", runs = { { text = "Three" } }, section = { columns = { count = 1 } } } }
html = richhtml.html(parts, { by_name = by_name })
has(html, '</p>\n<div style="columns:2;column-gap:8mm">\n<ul>\n<li', "columns begin before their list")
has(html, "Two</li>\n</ul>\n</div>\n<ul>\n<li", "and end after it")

print(("PASS: %d checks on text and Markdown read into a document, and a document written as HTML, Markdown and text"):format(checks))
