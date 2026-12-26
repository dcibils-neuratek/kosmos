-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The outline (`user/lib/outline.lua`): a body's headings, the section each
-- one holds, and every section moved to every place.
--
--   build/host/lua tools/test_outline.lua

local loaded = {}

function use(path)
  local name = path:match("^/Kosmos/Libraries/(.+)$")
  assert(name, "no such library here: " .. path)

  if not loaded[name] then loaded[name] = dofile("user/lib/" .. name) end

  return loaded[name]
end

local outline = use("/Kosmos/Libraries/outline.lua")
local passed, failed = 0, 0

local function check(ok, what)
  if ok then passed = passed + 1 else failed = failed + 1 print("FAIL: " .. what) end
end

local function p(style, text) return { style = style, runs = { { text = text } } } end

local body = {
  p("Title", "Report"), p("Body", "before"),
  p("Heading 1", "One"), p("Body", "a"),
  p("Heading 2", "One  one "), { style = "Body", table = { rows = {} } },
  p("Heading 2", "One two"), p("Body", "c"),
  p("Heading 1", ""), p("Body", "d"),
  p("Heading 1", "Two"), p("Body", "e"),
  p("Heading 3", "Deep"), p("Body", "f"),
}

local list = outline.of(body)
local names = {}
for i, h in ipairs(list) do names[i] = h.level .. h.text end
check(table.concat(names, "|") == "1One|2One one|2One two|1Two|3Deep", "the headings: " .. table.concat(names, "|"))
check(outline.at(list, 2) == nil and outline.at(list, 3) == 1 and outline.at(list, 6) == 2
      and outline.at(list, 14) == 5, "the heading a paragraph is under")
check(#outline.of({}) == 0, "an empty body")

local first, last, next_ = outline.section(list, 1, #body)
check(first == 3 and last == 10 and next_ == 4, "a section holds what is under it")
first, last = outline.section(list, 5, #body)
check(first == 13 and last == 14, "the last section ends with the document")

-- Every section to every place, against moving it by hand.
for i = 1, #list do
  local a, b, after = outline.section(list, i, #body)

  for before = 1, #list + 1 do
    local moved, place = outline.move(body, list, i, before)
    local what = ("section %d before %d"):format(i, before)

    if before >= i and before <= after then
      check(moved == nil, what .. " stays")
    else
      local want = {}
      local to = list[before] and list[before].para or #body + 1

      local function section()
        for n = a, b do want[#want + 1] = n end
      end

      for n = 1, #body do
        if n == to then section() end
        if n < a or n > b then want[#want + 1] = n end
      end

      if to > #body then section() end

      local same = #moved == #body

      for n, old in ipairs(want) do
        same = same and moved[n] == body[old] and place(old) == n
      end

      check(same, what)
    end
  end
end

print(("%s: outline, %d checks, %d failed"):format(failed == 0 and "PASS" or "FAIL", passed + failed, failed))
os.exit(failed == 0)
