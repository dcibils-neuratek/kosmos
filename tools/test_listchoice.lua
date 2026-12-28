-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Several rows chosen in a list (`ui.list_choice`), held on the Mac: Shift
-- with the arrows while other rows arrive and leave.
--
--   build/host/lua tools/test_listchoice.lua

local f = assert(io.open("user/lib/ui.lua"))
local source = f:read("a")

f:close()

local body = assert(source:match("\n(function ui%.list_choice.-\nend\n)"), "ui.lua has no list_choice")
local ui = assert(load("local ui = { SHIFT = 1, CTRL = 4 }\n" .. body .. "return ui"))()
local checks, failed = 0, 0

local function same(what, got, want)
  checks = checks + 1
  if got == want then return end

  failed = failed + 1
  print(("  FAIL: %s: %s, not %s"):format(what, tostring(got), tostring(want)))
end

local function chosen(c, items) return table.concat(c:list(items), " ") end

local few, more = { "b", "c", "d" }, { "a", "b", "c", "d" }
local c = ui.list_choice()

c:only(few, 1)
c:move(few, 1, ui.SHIFT)
same("Shift-Down reaches two", chosen(c, few), "b c")

c:only(few, 1)
c:move(more, 1, ui.SHIFT)
same("and with a row put in above", chosen(c, more), "b c")
c:move(few, 1, ui.SHIFT)
same("and with it gone again", chosen(c, few), "b c d")

c:only(few, 3)
c:move({ "a", "b" }, -1)
same("the row it was on gone: the one before where it was", chosen(c, { "a", "b" }), "b")

if failed > 0 then os.exit(1) end
print(("PASS: %d checks on several rows chosen in a list"):format(checks))
