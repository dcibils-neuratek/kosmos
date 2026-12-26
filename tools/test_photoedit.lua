-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- photoedit.lua on this Mac (`docs/photos.md` V5, V6): one list of changes
-- over the frame and the recipe, a drag that is one step, and what counts as
-- changed when an edited copy is opened again.

function use(path) return dofile("user/lib/" .. path:match("[^/]+$")) end

local photoedit = dofile("user/lib/photoedit.lua")
local develop = dofile("user/lib/develop.lua")
local checks, failed, told = 0, 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then failed = failed + 1 print("FAIL: " .. what) end
end

local e = photoedit.new{ w = 600, h = 400, on_change = function() told = told + 1 end }
local frame, recipe = e.frame, e.recipe
local function set(name, v) e:change(name, function(it) develop.set(it.recipe, name, v) end) end

check(not e:changed() and not e:edited() and not e:undo() and not e:redo(), "a new edit has something in it")
for i = 1, 20 do set("exposure", i / 20) end
check(#e.undos == 1 and e.recipe.exposure == 1 and told == 20, "one drag is " .. #e.undos .. " steps")
e:seal()
set("exposure", 2)
check(#e.undos == 2, "a second drag joined the first")
e:turn("left")
set("contrast", 0.5)
check(#e.undos == 4 and e:changed() and e:edited(), "a turn and a slider")

e:undo() e:undo()
check(e.recipe.contrast == 0 and e.frame.orientation == 1 and e.recipe.exposure == 2, "two steps back")
e:undo()
check(e.recipe.exposure == 1, "back over the second drag")
e:redo() e:redo() e:redo()
check(e.recipe.contrast == 0.5 and e.frame.orientation ~= 1, "and forward again")
check(e.frame == frame and e.recipe == recipe, "the tables were changed for others")
e:undo()
set("tint", 0.1)
check(#e.redos == 0 and not e:redo(), "a change left what was taken back")
e:reset()
check(not e:edited() and not e:changed(), "reset leaves something")
e:undo()
check(e.recipe.tint == 0.1, "reset cannot be taken back")
for i = 1, 300 do set(i % 2 == 0 and "tint" or "contrast", i / 400) end
check(#e.undos == 100, #e.undos .. " steps are kept")

-- An edited copy again.
local cut = e.frame:cut()
local again = photoedit.new{ w = 600, h = 400, frame = cut, recipe = develop.read("exposure=0.35 look=Warm") }
check(not again:changed() and again:edited() and again.recipe.look == "Warm", "a copy begins changed, or bare")
again:reset()
check(again:changed() and not again:edited(), "a copy's reset is no change")

print(("photoedit.lua: %d checks, %d failed"):format(checks, failed))
os.exit(failed == 0 and 0 or 1)
