-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A message between plain text and styled paragraphs (`user/lib/mailtext.lua`),
-- and a styled body as a message's HTML (`richhtml.message`).
--
--   build/host/lua tools/test_mailtext.lua

local loaded = {}

function use(path)
  local name = assert(path:match("^/Kosmos/Libraries/(.+)$"), path)
  loaded[name] = loaded[name] or dofile("user/lib/" .. name)
  return loaded[name]
end

local mailtext = use("/Kosmos/Libraries/mailtext.lua")
local richtext = use("/Kosmos/Libraries/richtext.lua")
local richhtml = use("/Kosmos/Libraries/richhtml.lua")
local styles, by_name = mailtext.styles("#22252b", "#5b6677")

local checks, failed = 0, 0

local function same(what, got, want)
  checks = checks + 1
  if got ~= want then
    failed = failed + 1
    print(("  FAIL: %s: %q, not %q"):format(what, tostring(got), tostring(want)))
  end
end

local function back(text) return mailtext.text(mailtext.paragraphs(text, by_name, true), by_name) end

-- Text to paragraphs and back is the text.
for _, text in ipairs{
  "Hi\n", "Hi\nthere\n\nLena\n", "\n\nLena\n", "One\n\n\n\nTwo\n",
  "\n\nOn 3 December 2026, Priya Nair wrote:\n> Saturday?\n> \n> > Yes\n",
  "Look\n\n---------- Forwarded message ----------\nFrom: Priya\n\nWords\n",
} do same("there and back", back(text), text) end

local reply = mailtext.paragraphs("\n\nOn 3 December, Priya wrote:\n> Saturday?\n", by_name, true)

same("a quote is one", reply[3].style, "Quote")
same("somebody else's words", mailtext.others(reply), 2)
same("none of them", mailtext.others(mailtext.paragraphs("She wrote:\n\nHello", by_name)), nil)
same("the reading pane has no empty paragraphs", #mailtext.paragraphs("\n\nA\n\n\n\nB\n", by_name), 2)

-- An address is a link without the stop after it.
local link = mailtext.paragraphs("See https://example.org/a, or not", by_name)[1]

same("a link", link.runs[2].link, "https://example.org/a")
same("its words", richtext.plain(link), "See https://example.org/a, or not")

-- Signatures.
local signed, at = mailtext.swap(reply, nil, "Lena\nNorthbank", by_name)

same("a signature above the quote", mailtext.text(signed, by_name),
     "\n\nLena\nNorthbank\n\nOn 3 December, Priya wrote:\n> Saturday?\n")
same("where it went", at, 2)
same("changed", richtext.plain(mailtext.swap(signed, "Lena\nNorthbank", "L", by_name)[2]), "L")
same("taken away", mailtext.text(mailtext.swap(signed, "Lena\nNorthbank", nil, by_name), by_name),
     mailtext.text(reply, by_name))
same("one written over is left", mailtext.swap(reply, "Lena", "L", by_name), nil)
same("alone and taken away leaves a paragraph",
     #mailtext.swap(mailtext.paragraphs("Lena", by_name), "Lena", nil, by_name), 1)

-- A styled one, in for its words and out again.
local rich = richtext.format(mailtext.paragraphs("Lena\nNorthbank", by_name), { para = 1, at = 1 },
                             { para = 1, at = 5 }, { weight = "Bold" }, by_name)
local bold = mailtext.swap(signed, "Lena\nNorthbank", rich, by_name)

same("a styled signature is bold where it was", bold[2].runs[1].weight, "Bold")
same("its text is the same", mailtext.text(bold, by_name), mailtext.text(signed, by_name))
same("found by its body", mailtext.text(mailtext.swap(bold, rich, nil, by_name), by_name),
     mailtext.text(reply, by_name))
same("no body kept is none", mailtext.body({}, by_name), nil)

-- As HTML.
local body = mailtext.paragraphs('Meet at nine <class="x">\n\n> before', by_name)

body = richtext.format(body, { para = 1, at = 9 }, { para = 1, at = 13 }, { weight = "Bold" }, by_name)

local html = richhtml.message(body, { by_name = by_name })

same("bold", html:find('<span style="font-weight:700">nine</span>', 1, true) ~= nil, true)
same("what is typed is not markup", html:find("&lt;class=&quot;x&quot;&gt;", 1, true) ~= nil, true)
same("no classes nothing defines", html:find(' class="', 1, true), nil)
same("a quote", html:find('<blockquote style="[^"]+">before</blockquote>') ~= nil, true)

if failed > 0 then os.exit(1) end
print(("PASS: %d checks on a message as plain text and as styled paragraphs"):format(checks))
