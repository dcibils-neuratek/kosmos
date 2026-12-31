-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- `user/lib/autoscript.lua` on the host (`docs/automations.md` A6): what a
-- script is handed and what it is not, its trigger found without running it,
-- each verb recorded, a failure's line, a loop stopped, and cards written as
-- a script that does the same things in the same order.

local did, fail_on = {}, nil

local App = {}
App.__index = App

for _, verb in ipairs{ "press", "menu", "type", "choose", "set", "read", "key", "click", "close" } do
  App[verb] = function(self, ...)
    local words = { self.name, verb }
    for _, v in ipairs{ ... } do words[#words + 1] = tostring(v) end
    did[#did + 1] = table.concat(words, " ")
    if fail_on == verb then return nil, "no such control" end
    return verb == "read" and "42" or true
  end
end

local function app(name) return setmetatable({ name = name }, App) end

local function verb(name, answer)
  return function(...)
    local words = { name }
    for _, v in ipairs{ ... } do words[#words + 1] = type(v) == "table" and (v.has or v.to or "{}") or tostring(v) end
    did[#did + 1] = table.concat(words, " ")
    return answer
  end
end

local auto = { PATIENCE = 5, app = app, wait_for = app, open = function(n) did[#did + 1] = "open " .. n return app(n) end,
               notify = verb("notify", 1), copy = verb("copy", "/Home/out"), move = verb("move", "/Home/out"),
               mail = verb("mail", "m1"), wait = verb("wait", true), run = verb("run", true),
               check = function(url, o)
                 did[#did + 1] = "check " .. url
                 if o and o.has == "missing" then return nil, "it does not have missing", true end
                 return { title = "Builds", url = url }
               end }

fs = { read = function() return nil end, list = function() return {} end }
sys = { ticks = function() return 0 end,
        -- `sys.budget` as the runtime has it.
        budget = function(co, n)
          local function spent()
            debug.sethook(co, spent, "", 1)
            error("it ran too long, so Kosmos stopped it")
          end
          debug.sethook(co, spent, "", n)
        end }
use = function(path) return path:find("automate.lua") and auto or {} end

local automations = dofile("user/lib/automations.lua")
automations.post = verb("post", true)
use = function(path) return path:find("automate.lua") and auto or automations end

local S = dofile("user/lib/autoscript.lua")
S.LOAD_BUDGET, S.RUN_BUDGET = 100000, 100000
local checks, fails = 0, {}

local function check(ok, why)
  checks = checks + 1
  if not ok then fails[#fails + 1] = why end
end

local function run(text, found)
  local steps = {}
  did = {}

  local s, why, line = S.load(text)
  if not s then return nil, why, line, steps end

  local ok
  ok, why, line = s:run(found, function(r) steps[#steps + 1] = r end)
  return ok, why, line, steps
end

local function body(text, when)
  return "return automation { when = " .. (when or "auto.by_hand()") .. ", run = function(found)\n" .. text .. "\nend }"
end

-- The trigger is found and nothing done.
did = {}
local s = S.load(body('auto.notify("x")', 'auto.at("8:00", { "mon" })'))
check(s and s.when.kind == "at" and s.when.time == "8:00" and s.when.days[1] == "mon", "the trigger was not found")
check(#did == 0, "reading a script did something")

local _, why, line = S.load('auto.notify("early")\nreturn automation { when = auto.by_hand(), run = function() end }')
check(why == "auto's verbs are for inside run" and line == 1, "a verb outside run was not refused: " .. tostring(why))
_, why, line = S.load("return automation {\n  when = auto.by_hand(),\n  run = function( end }")
check(line == 3, "a mistake in the Lua was not said with its line: " .. tostring(why))
_, why = S.load("return 4")
check(why and why:find("return automation"), "a script that returns no automation was taken")
_, why = S.load(body("", 'auto.at("25:00")'))
check(why and why:find("hours:minutes"), "a trigger at 25:00 was taken: " .. tostring(why))
_, why = S.load("while true do end")
check(why and why:find("too long"), "a loop while finding the trigger was not stopped")

-- What it is handed, and what it is not.
for _, name in ipairs{ "fs", "sys", "use", "load", "require", "debug", "io", "os", "getmetatable", "setmetatable",
                       "coroutine", "_G", "dofile", "rawset", "collectgarbage" } do
  local ok, no = run(body(("assert(%s == nil, 'it has %s')"):format(name, name)))
  check(ok, tostring(no))
end
run(body("string.format = nil table.concat = nil"))
check(string.format and table.concat, "a script changed the library of the program that ran it")

-- Each verb recorded, and what it answers.
local ok, no, at, steps = run(body([[
local c = auto.open("Calculator")
c:press("7")
auto.notify("It is " .. c:read("Result"), found.file)]]), { file = "/Home/a" })
check(ok, "a plain script failed: " .. tostring(no))
check(did[2] == "Calculator press 7" and did[4] == "notify It is 42 /Home/a", "its verbs were not done: " .. table.concat(did, "; "))
check(#steps == 4 and steps[2].ok and steps[2].said == "Press 7 in Calculator",
      "its steps were not recorded as cards are: " .. tostring(steps[2] and steps[2].said))

-- A failure stops it, with the script's own line; pcall catches it.
fail_on = "press"
ok, no, at, steps = run(body('local c = auto.app("Mail")\nc:press("Send")\nauto.notify("sent")'))
check(ok == nil and no == "no such control" and at == 3, ("a failure was not said with its line: %s, %s"):format(no, at))
check(#steps == 2 and steps[2].ok == false, "the step that failed was not recorded as failed")
ok = run(body('local c = auto.app("Mail")\nif not pcall(c.press, c, "Send") then auto.notify("no") end'))
check(ok and did[#did] == "notify no", "pcall did not catch a verb's failure")
fail_on = nil

for _, call in ipairs{ 'auto.copy()', 'auto.check("u")', 'auto.app("Mail"):read("x")' } do
  local keep = { auto.copy, auto.check, App.read }
  local function no_() return nil, "refused" end
  auto.copy, auto.check, App.read = no_, no_, no_
  _, no, at = run(body("\n" .. call))
  auto.copy, auto.check, App.read = keep[1], keep[2], keep[3]
  check(no == "refused" and at == 3, ("%s failed at line %s: %s"):format(call, tostring(at), tostring(no)))
end

-- A page without the words answers nil, and is no failure.
ok, no, at, steps = run(body('local page, why = auto.check("u", { has = "missing" })\nauto.notify(tostring(page) .. why)'))
check(ok and steps[1].ok and did[2] == "notify nilit does not have missing", "an unmet check was not answered: " .. tostring(no))

-- A loop is stopped, and pcall does not carry it on.
_, no = run(body("while true do end"))
check(no and no:find("too long"), "a loop was not stopped: " .. tostring(no))
_, no = run(body("while true do pcall(function() while true do end end) end"))
check(no and no:find("too long"), "a loop inside pcall was not stopped: " .. tostring(no))

-- Cards as a script: loads, keeps the trigger, does the same in order.
local function same(a, found, want)
  local text = S.write(a)
  local good, w, l = S.load(text)

  check(good, ("%s as a script does not load, line %s: %s\n%s"):format(a.name, tostring(l), tostring(w), text))
  if not good then return end

  local ran, n = run(text, found)

  check(ran, a.name .. " as a script failed: " .. tostring(n) .. "\n" .. text)
  check(table.concat(did, "; ") == want, ("%s did %s\nwanted %s\n%s"):format(a.name, table.concat(did, "; "), want, text))
  return good
end

same({ name = "Answer", when = { kind = "hand" }, steps = {
  { verb = "open", app = "Calculator" }, { verb = "press", app = "Calculator", control = "×" },
  { verb = "read", app = "Calculator", control = "Result", as = "answer" },
  { verb = "notify", title = "The answer is {answer}", body = 'say "hi"\\\nnow' } } }, nil,
  'open Calculator; Calculator press ×; Calculator read Result; notify The answer is 42 say "hi"\\\nnow')

local g = same({ name = "Many", when = { kind = "at", time = "8:00", days = { "mon", "fri" } }, steps = {
  { verb = "type", app = "Text Editor", control = "Name", text = "{file}" },
  { verb = "menu", app = "Text Editor", menu = "File", item = "Save" },
  { verb = "set", app = "end", control = "Wi-Fi", value = true },
  { verb = "choose", app = "Text Editor", control = "Tab", item = "Two" },
  { verb = "open", app = "Text Editor", file = "{file}" },
  { verb = "check", url = "http://a/b", has = "stable" },
  { verb = "notify", title = "{page title}" },
  { verb = "copy", from = "{file}", to = "/Home/x" }, { verb = "notify", title = "{file}" },
  { verb = "mail", to = "a@b", text = "t" }, { verb = "run", program = "ls", args = "/Home" },
  { verb = "post", network = "N", channel = "#k", text = "{sender} said {text}" },
  { verb = "wait", seconds = "2" }, { verb = "wait_for", app = "Mail", seconds = "3" },
  { verb = "stop_unless", text = "{text}", has = "yes" }, { verb = "notify", title = "not reached" } } },
  { file = "/Home/f", sender = "ana", text = "no" },
  "Text Editor type Name /Home/f; Text Editor menu File Save; end set Wi-Fi true; Text Editor choose Tab Two; "
  .. "open Text Editor; check http://a/b; notify Builds; copy /Home/f /Home/x; notify /Home/out; mail a@b; "
  .. "run ls /Home; post N #k ana said no; wait 2")
check(g and g.when.kind == "at" and g.when.days[2] == "fri", "the trigger was not kept")

for _, w in ipairs{ { kind = "every", minutes = 15 }, { kind = "start" }, { kind = "folder", path = "/Home/In" },
                    { kind = "drive" }, { kind = "drive", name = "STICK" }, { kind = "mail", from = "ana" },
                    { kind = "mail" }, { kind = "mention", channel = "#k", network = "N" } } do
  local t = S.load(S.write{ name = "W", when = w, steps = {} })
  local all = t ~= nil

  for k, v in pairs(w) do all = all and t.when[k] == v end
  check(all, w.kind .. " was not the same trigger as a script")
end

check(S.load(S.NEW), "the sample a new script starts with does not load")

if #fails > 0 then
  print(("FAIL: %d of %d checks on an automation's script:"):format(#fails, checks))
  for _, f in ipairs(fails) do print("  " .. f) end
  os.exit(1)
end

print(("ok - %d checks on automations written as Lua"):format(checks))
