-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's sentence about the machine (`sysmon/verdict.lua`): each
-- sentence at its limit and just under it, and which one wins.
--
--   build/host/lua tools/test_verdict.lua

local verdict = assert(loadfile("user/lib/sysmon/verdict.lua"))()
local checks, failed = 0, 0

local function same(what, got, want)
  checks = checks + 1
  if got == want then return end

  failed = failed + 1
  print(("  FAIL: %s: %s, not %s"):format(what, tostring(got), tostring(want)))
end

local GB = 1024
local FINE = { used_mb = 4 * GB, total_mb = 32 * GB, hard_s = 0, up_s = 8040,
               busiest = { id = 9, name = "Cafesa3D" }, biggest = { id = 7, name = "llm", bytes = 25.8 * 2 ^ 30 } }

-- The sentence for a quiet machine with `changes` made to it.
local function of(changes)
  local f = {}

  for k, v in pairs(FINE) do f[k] = v end
  for k, v in pairs(changes) do f[k] = v end

  return verdict.of(f)
end

local fine = of{}

same("a quiet machine", fine.title, "Everything is fine")
same("how long it has been up", fine.words, "Up 2 h 14 min")
same("nothing in trouble", fine.part, nil)
same("no program to show", fine.program, nil)
same("up for minutes", of{ up_s = 125 }.words, "Up 2 min")

same("hard for nine seconds", of{ hard_s = 9 }.title, "Everything is fine")

local hard = of{ hard_s = 10 }

same("hard for ten", hard.title, "Working hard, and fine")
same("and who by", hard.words, "Cafesa3D is using most of the processor")
same("which is no trouble", hard.part, nil)
same("Nebula's own work", of{ hard_s = 10, busiest = { id = 0, name = "nebula" } }.words,
     "Nebula is using most of the processor")

same("a slow drive", of{ slow = "Internal drive", hard_s = 60 }.title, "The disk is slow to answer")
same("and which", of{ slow = "Internal drive" }.words, "Internal drive")

same("a battery at ten", of{ battery = 10 }.title, "Everything is fine")
same("a battery at nine", of{ battery = 9, slow = "x" }.title, "The battery is nearly empty")
same("a battery at nine, charging", of{ battery = 9, charging = true }.title, "Everything is fine")

same("memory at its limit", of{ used_mb = 90, total_mb = 100 }.title, "Everything is fine")

local full = of{ used_mb = 29 * GB, total_mb = 31.8 * GB, battery = 2, hard_s = 60 }

same("memory over it", full.title, "Memory is nearly full")
same("and who by", full.words, "llm is using 25.8 GB of 31.8 GB")
same("the page in trouble", full.part, "memory")
same("the program to show", full.program.id, 7)

local hot = of{ hot = true, used_mb = 99, total_mb = 100, battery = 2, slow = "x", hard_s = 60 }

same("held for heat, before everything", hot.title, "The processor is too hot and has slowed down")
same("the heat page in trouble", hot.part, "heat")

-- A machine that measures nothing yet.
same("no readings at all", verdict.of({}).title, "Everything is fine")

if failed > 0 then os.exit(1) end
print(("PASS: %d checks on System Monitor's sentence"):format(checks))
