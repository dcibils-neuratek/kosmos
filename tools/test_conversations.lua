-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Holds `conversations.lua`'s file format: written, read back, and version 1.

local env = setmetatable({ use = function() return {} end, fs = {}, sys = {} }, { __index = _G })
local conversations = assert(loadfile("user/lib/conversations.lua", "t", env))()
local checks, bad = 0, 0

local function ok(what, good)
  checks = checks + 1
  if not good then bad = bad + 1 print("  FAIL  " .. what) end
end

local c = conversations.new(100)
c.title, c.model, c.pinned = "Winter tides", "anthropic:claude-opus-5-6", true
c.turns = {
  { you = "turn 1 2 3", xavier = "one\ntwo", tokens = 7, model = "phi-2.Q4_0.gguf" },
  { you = "And?", xavier = "", tokens = 9, write_us = 4000000, model = c.model, usd = 0.031, about = true },
  { you = "Free?", xavier = "yes", usd = 0 },
}

local r = conversations.parse(conversations.format(c))

ok("read back", r ~= nil and #r.turns == 3)
ok("pinned and its title", r.pinned == true and r.title == "Winter tides")
ok("the service's model", r.model == "anthropic:claude-opus-5-6")
ok("an answer of two lines", r.turns[1].xavier == "one\ntwo" and r.turns[1].you == "turn 1 2 3")
ok("no cost", r.turns[1].usd == nil and r.turns[1].model == "phi-2.Q4_0.gguf")
ok("about a cost", r.turns[2].usd == 0.031 and r.turns[2].about == true and r.turns[2].write_us == 4000000)
ok("a cost of nothing, and the conversation's model", r.turns[3].usd == 0 and r.turns[3].about == false
                                                      and r.turns[3].model == c.model)

local old = conversations.parse("kosmos conversation 1\ntitle \nmodel a.gguf\nturn 2 3 4 5 6 7 b.gguf\nhi\nyes\n"
                                .. "turn 2 3 4 5 6 7\nhi\nyes\n")

ok("version 1", old and #old.turns == 2 and old.turns[1].model == "b.gguf" and old.turns[2].model == "a.gguf")
ok("version 1 has no pin or cost", old and not old.pinned and old.turns[1].usd == nil)
ok("cut short", conversations.parse("kosmos conversation 2\nturn 9 9 0 0 0 0 - -\nhi\n") == nil)
ok("another version", conversations.parse("kosmos conversation 3\n") == nil)

local both = conversations.new()

both.title = "Tides"
both.turns = { { you = "When?", xavier = "At six.", model = "openrouter:good" } }
ok("exported as Markdown", conversations.markdown(both, function(m) return m:upper() end)
   == "# Tides\n\n**You**\n\nWhen?\n\n**OPENROUTER:GOOD**\n\nAt six.\n")
ok("found by a word in an answer", conversations.holds(both, "six") and not conversations.holds(both, "noon"))

if bad > 0 then print(("FAIL: %d of %d checks on conversations' files"):format(bad, checks)) os.exit(1) end
print(("PASS: %d checks on conversations' files"):format(checks))
