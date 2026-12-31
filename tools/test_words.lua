-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The library that translates what Kosmos says (`user/lib/words.lua`):
-- reading a language's file, values by name, counts, and what is missing.
--
--   build/host/lua tools/test_words.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1
  if not cond then failed = failed + 1 print("  FAIL: " .. what) end
end

local files, settings = {}, {}

fs = { read = function(path) return files[path] end }
use = function() return { read = function() return settings end } end

local LIB = arg[1] or "user/lib/words.lua"
local words = dofile(LIB)

local map, rule = words.parse([[
# a button
en  Join
es  Unirse

en  Couldn't read {file}: {why}
es  {why}: no se pudo leer {file}

en  {n} network | {n} networks
es  {n} red | {n} redes

en  Not yet
es
]], "es")

ok("a file parses", map ~= nil)
ok("three sentences, the empty one left out", map and map["Join"] == "Unirse" and map["Not yet"] == nil)

local tr = words.make("es", { map }, rule)

ok("a label", tr("Join") == "Unirse")
ok("a missing one in English", tr("Leave") == "Leave" and tr("Not yet") == "Not yet")
ok("values change places", tr("Couldn't read {file}: {why}", { file = "a%1", why = "no" })
                           == "no: no se pudo leer a%1")
ok("a value holding braces stays as it is",
   tr("Couldn't read {file}: {why}", { file = "{why}", why = "no" }) == "no: no se pudo leer {why}")
ok("a name with no value stays", tr("Couldn't read {file}: {why}", { why = "no" }) == "no: no se pudo leer {file}")
ok("one", tr.count(1, "{n} network", "{n} networks") == "1 red")
ok("many", tr.count(3, "{n} network", "{n} networks") == "3 redes")
ok("a count nobody translated", tr.count(1, "{n} file", "{n} files") == "1 file"
                                and tr.count(0, "{n} file", "{n} files") == "0 files")
ok("nothing and numbers go through", tr(nil) == nil and tr("") == "" and tr(4) == 4)

local r = words.FORMS.russian

ok("Russian's three forms", r(1) == 1 and r(21) == 1 and r(11) == 3 and r(3) == 2 and r(13) == 3 and r(25) == 3)
ok("Polish's", words.FORMS.polish(21) == 3 and words.FORMS.polish(22) == 2 and words.FORMS.polish(1) == 1)

local three = words.make("ru", { { ["{n} file | {n} files"] = "{n} a | {n} b | {n} c" } }, "russian")

ok("a third form", three.count(5, "{n} file", "{n} files") == "5 c")

for _, bad in ipairs({ "es  Unirse\n", "en  A\nfr  B\n", "en  A\nen  B\n", "counts  klingon\n", "nonsense\n" }) do
  ok("a file that is wrong says its line: " .. bad:gsub("\n", " "), words.parse(bad, "es") == nil)
end

local xx = words.make("xx", { { Join = "Unirse", ["A {n}"] = "Un {n}" } })

ok("the pretend language marks and lengthens", xx("Join") == "[Jóín~]"
   and xx("A {n}", { n = 2 }) == "[A 2~]")
ok("and leaves what has no translation as it is", xx("Leave") == "Leave")
ok("a name a person gave stays", tr.own("Join") == "Join" and tr("Join") == "Join")

-- From the files, by the person's setting.
files["/Kosmos/Documentation/languages/es/system.txt"] = "en  Cancel\nes  Cancelar\n\nen  Join\nes  Juntar\n"
files["/Kosmos/Documentation/languages/es/network.txt"] = "en  Join\nes  Unirse\n"

ok("English until a person chooses", words.of("network")("Join") == "Join")

settings = { language = "es" }
words = dofile(LIB)

local t = words.of("network")

ok("the application's own first, then the system's", t("Join") == "Unirse" and t("Cancel") == "Cancelar")
ok("an application with no file has the system's", words.of("other")("Join") == "Juntar")

settings = { language = "../../Home" }
words = dofile(LIB)
ok("a setting that is not a language is English", words.language() == "en")

if failed > 0 then print(("FAIL: %d of %d checks on words"):format(failed, checks)) os.exit(1) end
print(("PASS: %d checks on words (a file read, values by name, counts, the missing in English, "
       .. "the pretend language)"):format(checks))
