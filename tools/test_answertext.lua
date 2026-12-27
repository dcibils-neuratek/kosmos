-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Holds `answertext.lua`: an answer laid out all at once and a letter at a
-- time comes out the same, and each kind of line is what it should be.

local LIB = "user/lib/"
local gfx = { height = function(f) return f == "mono" and 16 or 20 end,
              measure = function(s) return 8 * (utf8.len(s) or #s) end }
local env = setmetatable({ gfx = gfx }, { __index = _G })

env.use = function(path) return assert(loadfile(LIB .. path:match("([^/]+)$"), "t", env))() end

local answertext = env.use("answertext.lua")
local ui = { theme = {}, type = function() return "page" end, sized = function(role, _, v) return role .. (v and ":" .. v or "") end,
             fitted = function(s) return s end }
local checks, bad = 0, 0

local function ok(what, good)
  checks = checks + 1
  if not good then bad = bad + 1 print("  FAIL  " .. what) end
end

local function shape(a)
  local out = {}

  for _, l in ipairs(a.lines) do
    local s = l.gap and "gap" or l.first and "code " .. l.name or l.rule and "rule" or l.code and "| " or ""

    for _, p in ipairs(l.pieces or {}) do s = s .. "<" .. p.face .. ">" .. p.s end
    out[#out + 1] = s
  end

  return table.concat(out, "\n")
end

local ANSWER = [[
## The winter tides
They are in **table 4, page 9**. High water swings between 0.7 and 3.5 metres, about every 12 hours.

- Highest: 3.5 m
- Lowest: `low`

This follows it:

```lua
local function tide(hours)

  return 2.1
end
```
1. One
2. Two

> Said

---
Done.]]

local whole = answertext.new(ui)
whole:set(ANSWER, 400)

local seen = shape(whole)

ok("a heading", seen:find("^<page>The winter tides\n"))
ok("bold inside a line", seen:find("<text>They are in <text:bold>table 4, page 9<text>. High", 1, true))
ok("an item and its code", seen:find("<text>\u{2022}<text>Lowest: <mono>low", 1, true))
ok("code, its name and its empty line", seen:find("code lua\n| <mono>local function tide(hours)\n| <mono>\n| <mono>  return 2.1\n| <mono>end\n", 1, true))
ok("numbers", seen:find("<text>1. One\n<text>2. Two", 1, true))
ok("a rule", seen:find("\nrule\n", 1, true))
ok("its height", whole.h > 0)

for _, l in ipairs(whole.lines) do
  local last = l.pieces and l.pieces[#l.pieces]

  if last and not l.code then
    ok("a line fits: " .. last.s, last.x + 8 * #last.s:gsub("%s+$", "") <= 400)
  end
end

local grown, same = answertext.new(ui), true

for n = 1, #ANSWER do grown:set(ANSWER:sub(1, n), 400) end
ok("the same a letter at a time", shape(grown) == seen and grown.h == whole.h)

grown:set(ANSWER, 200)
whole = answertext.new(ui)
whole:set(ANSWER, 200)
ok("laid again at another width", shape(grown) == shape(whole))

local phi = answertext.new(ui)
phi:set("Use this:\n  local a = 1\n  return a\nIt works.\n- one\n  more of one", 400)
ok("indented code without a fence", shape(phi):find("code \n| <mono>  local a = 1\n| <mono>  return a\n<text>It works", 1, true)
                                     or shape(phi):find("| <mono>  return a\ngap\n<text>It works", 1, true))
ok("indented words under an item are its own", shape(phi):find("<text>one more of one", 1, true))

if bad > 0 then print(("FAIL: %d of %d checks on answers laid out"):format(bad, checks)) print(seen) print(shape(phi)) os.exit(1) end
print(("PASS: %d checks on answers laid out"):format(checks))
