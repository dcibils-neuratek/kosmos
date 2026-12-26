-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Spelling as it is typed, on the host (`docs/office.md` O3): `spelling.marks`
-- - a word ended and checked, spans carried across what was typed, Add to
-- Dictionary - and `pageset.spans_on`, over a word list standing in for the kit.
tabletext = dofile("user/init/tabletext.lua")
local saved = {}
local fakeprefs = {
  read = function(n) return saved[n] or {} end,
  write = function(n, t) saved[n] = t return true end,
}
local DICT = { the=true, quick=true, brown=true, fox=true, jumps=true, ["don't"]=true, well=true, known=true }
local fakespell = {
  open = function(lang)
    local d = {}
    function d:check(w) return DICT[w:lower()] or w:find("%d") ~= nil end
    function d:words(text)
      local out = {}
      for at, w in text:gmatch("()([%w_\128-\255']+)") do
        if not self:check(w) then out[#out+1] = { at = at, len = #w } end
      end
      return out
    end
    function d:suggest(w) return { "brown" } end
    function d:language() return lang end
    return d
  end,
  languages = function() return { "en-US", "es" } end,
}
local loaded = {}
function use(path)
  if path == "/Kosmos/Kits/spell" then return fakespell end
  if path == "/Kosmos/Libraries/prefs.lua" then return fakeprefs end
  local name = assert(path:match("^/Kosmos/Libraries/(.+)$"), path)
  if not loaded[name] then loaded[name] = dofile("user/lib/" .. name) end
  return loaded[name]
end
local spelling = use("/Kosmos/Libraries/spelling.lua")
local fails, checks = 0, 0
local function check(ok, what) if ok then checks = checks + 1 else fails = fails + 1 print("FAIL " .. what) end end
local function show(spans, text) local t = {} for _, s in ipairs(spans) do t[#t+1] = text:sub(s.at, s.at+s.len-1) end return table.concat(t, ",") end

check(spelling.tag("en-us") == "en-US" and spelling.tag("es") == "es", "tag")
local s = spelling.open("en-US")
local m = spelling.marks()
local k1 = {}
local t = "the quick brwn"
check(show(m:check(s, k1, t), t) == "brwn", "check whole")
-- type a space after "brwn": ends it
local k2 = {}
local t2 = t .. " "
local spans, checked, open = m:typed(s, k1, k2, t2, #t + 1, 1)
check(spans and show(spans, t2) == "brwn", "space ends brwn: " .. tostring(spans and show(spans,t2)))
check(checked and #checked == 1 and checked[1].word == "brwn" and checked[1].wrong, "checked brwn wrong")
check(open == false, "nothing open after a space")
-- type "f" : no check, open
local k3 = {}
local t3 = t2 .. "f"
spans, checked, open = m:typed(s, k2, k3, t3, #t2 + 1, 1)
check(show(spans, t3) == "brwn" and #checked == 0 and open, "letter checks nothing, open")
-- insert "o" inside brwn -> "brown": span touching dropped
local k4 = {}
local t4 = "the quick brown f"
spans, checked, open = m:typed(s, k3, k4, t4, 13, 1)
check(spans and #spans == 0 and open, "typing in a word drops its mark: " .. tostring(spans and show(spans,t4)))
-- spans after insertion shift
local k5, k6 = {}, {}
local t5 = "xx the yy"
m:check(s, k5, t5)
local t6 = "xxz the yy"
spans = m:typed(s, k5, k6, t6, 3, 1)
check(show(spans, t6) == "yy", "later span shifted: " .. show(spans, t6))
check(spans[1].at == 9, "shift amount")
-- not typing: mismatch
check(m:typed(s, k5, {}, "completely different", 3, 1) == nil, "mismatch is nil")
-- apostrophe doesn't end; stop ends with whole token
local a1, a2, a3 = {}, {}, {}
m:check(s, a1, "don")
local sp, ch = m:typed(s, a1, a2, "don'", 4, 1)
check(#ch == 0, "apostrophe ends nothing")
sp, ch = m:typed(s, a2, a3, "don't.", 5, 2)
check(#sp == 0 and #ch == 1 and ch[1].word == "don't" and not ch[1].wrong, "don't. right")
-- add / forget
local f1 = {}
m:check(s, f1, "Kosmoz is brwn")
s:accept("Kosmoz")
m:forget(s)
check(show(m:get(f1).spans, "Kosmoz is brwn") == "is,brwn", "forget Kosmoz: " .. show(m:get(f1).spans, "Kosmoz is brwn"))
check(spelling.keep("Kosmoz") and saved.spelling.words[1] == "Kosmoz", "keep writes")
check(spelling.keep("Kosmoz") and #saved.spelling.words == 1, "keep once")
local s2 = spelling.open("en-US")
check(s2:check("Kosmoz") and s2:check("KOSMOZ"), "new speller reads kept word")

-- pageset.spans_on
local writedoc = use("/Kosmos/Libraries/writedoc.lua")
local pageset = use("/Kosmos/Libraries/pageset.lua")
local measure = {
  width = function(look, text) return utf8.len(text) * 0.5 * look.size_pt end,
  line = function(look) return 0.8 * look.size_pt, 0.2 * look.size_pt, 0 end,
}
local d = assert(writedoc.check{ format = "kosmos-write", version = 1,
  body = { { style = "Body", runs = { { text = "the quick brwn fox" } } } } })
local set = pageset.set(d, measure, pageset.cache())
local rects = pageset.spans_on(set, measure, 1, function(para) if para == 1 then return { { at = 11, len = 4 } } end end)
check(#rects == 1, "one rect")
local line = set.pages[1].lines[1]
local size = set.looks[line.pieces[1].look].size_pt
check(math.abs(rects[1].x_pt - (line.x_pt + 10 * 0.5 * size)) < 1e-6, "x of brwn")
check(math.abs(rects[1].w_pt - 4 * 0.5 * size) < 1e-6, "w of brwn")
check(rects[1].baseline_pt == line.baseline_pt and rects[1].para == 1, "baseline")
check(#pageset.spans_on(set, measure, 2, function() return {} end) == 0, "no page 2")
-- a long paragraph that wraps: a span on the second line
local long = ("word "):rep(60) .. "brwn"
d = assert(writedoc.check{ format = "kosmos-write", version = 1,
  body = { { style = "Body", runs = { { text = long } } } } })
set = pageset.set(d, measure, pageset.cache())
rects = pageset.spans_on(set, measure, 1, function() return { { at = #long - 3, len = 4 } } end)
check(#rects == 1 and rects[1].y_pt > set.pages[1].lines[1].baseline_pt, "wrapped span on a later line")

-- Text that says no language: checked in the one that marks fewest words.
local ES = { el=true, zorro=true, salta=true, no=true }
local open_one = fakespell.open
fakespell.open = function(lang)
  local d = open_one(lang)
  if lang == "es" then function d:check(w) return ES[w:lower()] or false end end
  function d:suggest() return { lang } end
  return d
end
local e = spelling.either()
local found, lang = e:words("the quick fox")
check(#found == 0 and lang == "en-US", "English read as " .. lang)
found, lang = e:words("el zorro slta")
check(show(found, "el zorro slta") == "slta" and lang == "es", "Spanish read as " .. lang)
check(e:suggest("slta", 3, lang)[1] == "es", "suggestions from another language")
found, lang = e:words("xyzzy")
check(#found == 1 and lang == "es", "a tie did not keep the last language")
e:accept("Xyzzy")
check(#e:words("xyzzy") == 0 and #e.all[1]:words("xyzzy") == 0, "an accepted word is wrong in one language")

-- The right button's rows for a word.
local put, told, asked = nil, {}, nil
local items, words = spelling.menu(e, { word = "wrod", language = "en-US" }, {
  asker = { ask_with = function(_, _, verb, w) asked = verb .. " " .. w end },
  correct = function(w) put = w end, accepted = function(act) told[#told + 1] = act end })
items[1].on_choose()
check(put == "en-US" and words[1] == "en-US", "the word offered was not put in")
check(items[#items - 1].text == "Ignore" and items[#items].text == "Add to Dictionary", "the last two rows")
items[#items].on_choose()
check(told[1] == "accept" and asked == "keep wrod" and #e:words("wrod") == 0, "Add to Dictionary")
print(("%d checks, %d failed"):format(checks, fails))
os.exit(fails == 0 and 0 or 1)
