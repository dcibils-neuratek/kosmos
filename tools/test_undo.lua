-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **Undo and history on the host** (`user/lib/undo.lua`, `docs/photoedit.md`
-- P0): a document of named values changed by steps, undone and redone in
-- every order, and held after each move to what it was at that point.
--
--     build/host/lua tools/test_undo.lua [no-coalesce]
--
-- `no-coalesce` is the control: the slider's drag is pushed without its
-- coalesce key, so it is a hundred steps rather than one, and the checks
-- that one undo puts the slider back must fail.
local undo = dofile("user/lib/undo.lua")
local control = arg[1]

local fails, checks = 0, 0
local function check(ok, what)
  if ok then checks = checks + 1 else fails = fails + 1 print("  " .. what) end
end

-- The document: values by name. A step sets one, remembering the old.
local doc, applied, dropped = {}, {}, {}
local function apply(step, way)
  if way == "undo" then doc[step.key] = step.undo else doc[step.key] = step.redo end
  applied[#applied + 1] = way .. " " .. step.name
end
local function set(h, key, value, extra)
  local step = { name = "Set " .. key, key = key, undo = doc[key], redo = value, bytes = 10 }
  for k, v in pairs(extra or {}) do step[k] = v end
  doc[key] = value
  h:push(step)
end
local function same(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k, v in pairs(b) do if a[k] ~= v then return false end end
  return true
end
local function copy(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end

-- 1: random steps, undone and redone in random order, each position held to
-- the document as it was there.
do
  doc = {}
  local h = undo.new{ apply = apply }
  local states, bad = { [0] = copy(doc) }, 0
  local seed = 7
  local function rnd(n) seed = (seed * 1103515245 + 12345) % 2147483648 return seed % n end
  for i = 1, 40 do
    set(h, "k" .. rnd(5), i)
    states[h.at] = copy(doc)
  end
  for _ = 1, 400 do
    local n = rnd(41)
    h:go(n)
    if not same(doc, states[n]) then bad = bad + 1 end
  end
  check(bad == 0, ("random moves: %d positions are not the document they were"):format(bad))
  check(#h:list() == 40 and h.at <= 40, "the list lost steps")
end

-- 2: a push after undo forgets what was undone, and says so.
do
  doc, dropped = {}, {}
  local h = undo.new{ apply = apply, drop = function(s, why) dropped[#dropped + 1] = why .. " " .. s.name end }
  set(h, "a", 1) set(h, "b", 2) set(h, "c", 3)
  check(h:undo() == "Set c" and h:undo() == "Set b", "undo did not name what it undid")
  set(h, "d", 4)
  check(not h:can_redo() and #h.steps == 2, "redo survived a new step")
  check(#dropped == 2 and dropped[1] == "redo Set c" and dropped[2] == "redo Set b",
        "the steps redo lost were not dropped, newest first")
  check(h:redo() == nil, "redo with nothing to redo did something")
  check(doc.a == 1 and doc.b == nil and doc.c == nil and doc.d == 4, "the document is wrong after a push past undo")
end

-- 3: a slider dragged is one step; sealing ends it; another key ends it.
do
  doc = { opacity = 100 }
  local h = undo.new{ apply = apply }
  for v = 99, 0, -1 do set(h, "opacity", v, { coalesce = control ~= "no-coalesce" and "opacity 3" or nil }) end
  h:seal()
  check(#h.steps == 1, ("a drag made %d steps, not one"):format(#h.steps))
  h:undo()
  check(doc.opacity == 100, "one undo did not put the slider back")
  h:redo()
  check(doc.opacity == 0, "one redo did not take the slider to the end")
  set(h, "opacity", 50, { coalesce = "opacity 3" })
  check(#h.steps == 2, "a push after seal coalesced")
  set(h, "blend", "multiply", { coalesce = "blend 3" })
  set(h, "opacity", 40, { coalesce = "opacity 3" })
  check(#h.steps == 4, "a push with another key between did not end coalescing")
end

-- 4: groups, nested, are one step; their children run in reverse on undo.
do
  doc, applied = {}, {}
  local h = undo.new{ apply = apply }
  set(h, "x", 1)
  h:begin("Merge down")
  set(h, "a", 1)
  h:begin("Inner")
  set(h, "b", 2) set(h, "c", 3)
  h:finish()
  set(h, "d", 4)
  h:finish()
  h:begin("Nothing") h:finish()
  check(#h.steps == 2 and h:undo_name() == "Merge down", "a group is not one step, or an empty one was kept")
  check(h.steps[2].bytes == 40, "a group's size is not its children's")
  applied = {}
  h:undo()
  check(table.concat(applied, ",") == "undo Set d,undo Set c,undo Set b,undo Set a",
        "a group's children were not undone newest first")
  check(doc.x == 1 and doc.a == nil and doc.d == nil, "a group's undo left values")
  applied = {}
  h:redo()
  check(table.concat(applied, ",") == "redo Set a,redo Set b,redo Set c,redo Set d",
        "a group's children were not redone in order")
  check(not pcall(function() h:finish() end), "finish without begin was allowed")
end

-- 5: the budget drops the oldest, counts them, keeps the newest.
do
  doc, dropped = {}, {}
  local h = undo.new{ apply = apply, budget = 35, drop = function(s, why) dropped[#dropped + 1] = why end }
  for i = 1, 10 do set(h, "v", i) end
  check(#h.steps == 3 and h.dropped == 7 and h.bytes == 30, ("the budget kept %d steps and dropped %d"):format(#h.steps, h.dropped))
  check(#dropped == 7 and dropped[1] == "old", "dropped steps were not reported as old")
  h:go(0)
  check(doc.v == 7, "undoing all that is left does not reach the oldest kept state")
  h:go(3)
  local big = undo.new{ apply = apply, budget = 5 }
  big:push{ name = "Huge", bytes = 1000, key = "z", redo = 1 }
  check(#big.steps == 1, "the newest step was dropped for being too large")
  h:go(1)
  h:set_budget(10)
  check(#h.steps == 1 and h.at == 1, "a smaller budget did not drop undone steps first")
end

-- 6: saved and edited.
do
  doc = {}
  local h = undo.new{ apply = apply, budget = 25 }
  check(not h:edited(), "a new history is edited")
  set(h, "a", 1)
  h:mark_saved()
  check(not h:edited(), "saved and still edited")
  set(h, "a", 2)
  check(h:edited(), "changed and not edited")
  h:undo()
  check(not h:edited(), "undone to the save and still edited")
  set(h, "b", 1) set(h, "c", 1)
  check(h:edited(), "the saved state was forgotten past its redo")
  h:go(0)
  check(not h:edited(), "the saved state, still reachable after the budget shifted the list, is edited")

  doc = {}
  local fresh = undo.new{ apply = apply, budget = 25 }
  fresh:mark_saved()
  set(fresh, "a", 1) set(fresh, "b", 1) set(fresh, "c", 1)
  fresh:go(0)
  check(fresh:edited(), "a saved state the budget dropped counts as saved")
end

-- 7: what is refused.
check(not pcall(undo.new, {}), "a history without apply was made")
do
  local h = undo.new{ apply = apply }
  check(not pcall(function() h:push{ bytes = 1 } end), "a step without a name was pushed")
  check(not pcall(function() h:push{ name = "x", bytes = -1 } end), "a step of negative size was pushed")
  h:begin("open")
  check(not pcall(function() h:undo() end), "undo inside a group was allowed")
end

print(("undo: %d checks, %d failed%s"):format(checks + fails, fails,
      control and " (the " .. control .. " control: it must fail)" or ""))
os.exit(fails == 0 and 0 or 1)
