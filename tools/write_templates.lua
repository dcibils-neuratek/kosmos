-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Kosmos Write's templates (`docs/office.md` O4), as documents: Blank,
-- Letter, Report, Essay and CV, each made with `writedoc` and checked as a
-- file is, and written as the text a `.write` file's `document` entry
-- holds. Run on this Mac by `tools/write_templates.py`, which puts each in
-- its zip:
--
--   build/host/lua tools/write_templates.lua <folder>
--
-- **The documents are this file**, and nothing generated is in the tree:
-- the build makes them, as it makes Cafesa3D's sample scenes. A template is
-- changed here and nowhere else.

tabletext = dofile("user/init/tabletext.lua")

local loaded = {}

function use(path)
  local name = path:match("^/Kosmos/Libraries/(.+)$")
  assert(name, "no such library here: " .. path)

  if not loaded[name] then loaded[name] = dofile("user/lib/" .. name) end

  return loaded[name]
end

local writedoc = use("/Kosmos/Libraries/writedoc.lua")

local out = assert(arg[1], "usage: write_templates.lua <folder>")

local ACCENT = "#2a55c9"         -- the drawing's accent
local MUTED = "#5b6677"

-- A paragraph: a style, its own fields, and its runs - each a string or a
-- run's table.
local function p(style, runs, fields)
  local para = { style = style, runs = {} }

  for k, v in pairs(fields or {}) do para[k] = v end

  for _, r in ipairs(type(runs) == "table" and runs or { runs }) do
    para.runs[#para.runs + 1] = type(r) == "string" and { text = r } or r
  end

  return para
end

local function doc(fields, body)
  local d = writedoc.new()

  for k, v in pairs(fields) do d[k] = v end

  d.body = body
  return d
end

local TEMPLATES = {}

TEMPLATES.Blank = writedoc.new()

TEMPLATES.Letter = doc({
  header = { on = false, from_top_mm = 9, text = "" },
  footer = { on = false, from_bottom_mm = 6, page_numbers = false },
}, {
  p("Body", { { text = "Your Name", weight = "SemiBold" },
              "\n12 Harbour Street\nMontevideo 11000\nyou@example.com" },
    { align = "right", after_pt = 30 }),
  p("Body", "3 December 2026", { after_pt = 18 }),
  p("Body", "Recipient Name\nTheir Organisation\n45 Street Name\nCity, Postcode",
    { after_pt = 24 }),
  p("Body", { { text = "About: what this letter is about", weight = "SemiBold" } },
    { after_pt = 14 }),
  p("Body", "Dear Recipient Name,", { after_pt = 12 }),
  p("Body", "Say in the first paragraph why you are writing. One or two sentences "
            .. "are enough for a reader to know what the letter wants of them.",
    { align = "justify" }),
  p("Body", "Give the details in the paragraphs that follow: what happened, what "
            .. "you have done about it, and what you would like to happen next. "
            .. "Keep each paragraph to one idea, and the letter to one page.",
    { align = "justify" }),
  p("Body", "Close by saying what you will do, or what you hope to hear, and "
            .. "thank the reader for their time.",
    { align = "justify", after_pt = 18 }),
  p("Body", "Yours sincerely,", { after_pt = 42 }),
  p("Body", { { text = "Your Name", weight = "SemiBold" } }),
})

TEMPLATES.Report = doc({
  header = { on = true, from_top_mm = 9, text = "Report Title" },
  footer = { on = true, from_bottom_mm = 6, page_numbers = true },
  hyphenation = true,
}, {
  p("Title", "Report Title", { before_pt = 200, after_pt = 8 }),
  p("Subtitle", "A subtitle that says what the report covers", { after_pt = 30 }),
  p("Body", { { text = "Prepared by Your Name", colour = MUTED },
              { text = "\nDecember 2026", colour = MUTED } }),
  p("Heading 1", "Summary", { page_break_before = true }),
  p("Body", "Write the report's findings here in a few sentences, for the reader "
            .. "who reads nothing else. Say what was asked, what was found, and "
            .. "what you recommend.", { align = "justify" }),
  p("Heading 1", "Background"),
  p("Body", "Explain why the work was done and what was known before it. Name "
            .. "the people and the sources it drew on, and anything it "
            .. "deliberately left out.", { align = "justify" }),
  p("Heading 2", "What was found"),
  p("Body", "The first finding, in a sentence.", { list = "bullet", after_pt = 2 }),
  p("Body", "The second finding, with the number that shows it.",
    { list = "bullet", after_pt = 2 }),
  p("Body", "The third finding.", { list = "bullet" }),
  p("Quote", "A quotation or a figure that deserves to stand on its own."),
  p("Heading 1", "Recommendations"),
  p("Body", "The first thing to do, and who does it.", { list = "number", after_pt = 2 }),
  p("Body", "The second thing to do.", { list = "number", after_pt = 2 }),
  p("Body", "What to measure afterwards, to know it worked.", { list = "number" }),
})

TEMPLATES.Essay = doc({
  header = { on = true, from_top_mm = 9, text = "Your Name" },
  footer = { on = true, from_bottom_mm = 6, page_numbers = true },
  hyphenation = true,
}, {
  p("Title", "The Title of the Essay", { align = "center", after_pt = 6 }),
  p("Subtitle", "Your Name \u{b7} Course \u{b7} December 2026",
    { align = "center", after_pt = 28 }),
  p("Body", "Open with the question the essay answers, and why it matters. End "
            .. "the first paragraph with your answer to it, in one sentence: "
            .. "everything after this paragraph is there to support it.",
    { align = "justify", spacing_lines = 1.5, indent_first_mm = 8, after_pt = 0 }),
  p("Body", "Give each paragraph one point. Begin it with the point, follow with "
            .. "the evidence - a source, an example, a figure - and finish by "
            .. "saying how it bears on the answer.",
    { align = "justify", spacing_lines = 1.5, indent_first_mm = 8, after_pt = 0 }),
  p("Body", "Take on the strongest argument against your answer, and say why it "
            .. "does not change it, or how it does.",
    { align = "justify", spacing_lines = 1.5, indent_first_mm = 8 }),
  p("Heading 2", "Conclusion"),
  p("Body", "Say again what the essay has shown, in new words, and what follows "
            .. "from it.",
    { align = "justify", spacing_lines = 1.5, indent_first_mm = 8 }),
  p("Heading 2", "References"),
  p("Body", "Author, A. (2024). The title of the book. Publisher.",
    { indent_left_mm = 8, indent_first_mm = -8, after_pt = 4 }),
  p("Body", "Author, B. (2025). The title of the article. The Journal, 12(3), 45-67.",
    { indent_left_mm = 8, indent_first_mm = -8 }),
})

TEMPLATES.CV = doc({
  margins_mm = { top = 20, bottom = 20, left = 22, right = 22 },
  header = { on = false, from_top_mm = 9, text = "" },
  footer = { on = false, from_bottom_mm = 6, page_numbers = false },
}, {
  p("Title", "Your Name", { after_pt = 2 }),
  p("Body", { { text = "The work you do", colour = ACCENT, weight = "Medium" } },
    { after_pt = 2 }),
  p("Body", { { text = "Montevideo \u{b7} you@example.com \u{b7} +598 99 000 000",
                colour = MUTED } }, { after_pt = 6 }),
  p("Heading 1", "Profile"),
  p("Body", "Two or three sentences on who you are, what you are good at, and the "
            .. "work you are looking for.", { align = "justify" }),
  p("Heading 1", "Experience"),
  p("Heading 2", "Job Title, Organisation", { before_pt = 4, after_pt = 0 }),
  p("Caption", "2023 - now \u{b7} City", { after_pt = 4 }),
  p("Body", "What you were responsible for, in a line.", { list = "bullet", after_pt = 2 }),
  p("Body", "Something you achieved, with the number that shows it.",
    { list = "bullet" }),
  p("Heading 2", "Job Title, Organisation", { before_pt = 8, after_pt = 0 }),
  p("Caption", "2019 - 2023 \u{b7} City", { after_pt = 4 }),
  p("Body", "What you were responsible for.", { list = "bullet", after_pt = 2 }),
  p("Body", "Something you are proud of.", { list = "bullet" }),
  p("Heading 1", "Education"),
  p("Heading 2", "Degree, Institution", { before_pt = 4, after_pt = 0 }),
  p("Caption", "2015 - 2019"),
  p("Heading 1", "Skills"),
  p("Body", "Languages: Spanish, English", { list = "bullet", after_pt = 2 }),
  p("Body", "Tools you know well", { list = "bullet", after_pt = 2 }),
  p("Body", "Anything else worth knowing", { list = "bullet" }),
})

local order = { "Blank", "Letter", "Report", "Essay", "CV" }

for _, name in ipairs(order) do
  local clean, why = writedoc.check(TEMPLATES[name])

  assert(clean, name .. ": " .. tostring(why))

  -- Checked twice is checked once: what is written is what is read.
  local text = tabletext.encode(clean)
  local again = assert(writedoc.check(assert(tabletext.decode(text))))

  assert(tabletext.encode(again) == text, name .. " does not read back as itself")

  local f = assert(io.open(out .. "/" .. name .. ".document", "wb"))
  f:write(text)
  f:close()

  print(("%s: %d paragraphs, %d bytes"):format(name, #clean.body, #text))
end
