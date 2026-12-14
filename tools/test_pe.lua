-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Windows executable reader, `user/lib/pe.lua` (`docs/windows.md`
-- 2.4): distlib's launchers read for their processor, whether they open a
-- window, and their version resource; something else and a cut header
-- refused; and which processors' programs Wine runs here.

local pe = dofile("user/lib/pe.lua")
local checks, failed = 0, {}

local function check(ok, what)
  checks = checks + 1
  if not ok then failed[#failed + 1] = what end
end

local function bytes(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

local function parse(s)
  return pe.parse(function(at, n) return s:sub(at + 1, at + n) end)
end

local expect = {
  { "w32.exe", "x86", 32, true },
  { "t64.exe", "x86-64", 64, false },
  { "w64-arm.exe", "ARM64", 64, true },
}

for _, e in ipairs(expect) do
  local s = bytes("tools/fixtures/pe/" .. e[1])
  local p = parse(s) or {}

  check(p.arch == e[2], e[1] .. ": arch " .. tostring(p.arch))
  check(p.bits == e[3], e[1] .. ": bits " .. tostring(p.bits))
  check(p.gui == e[4], e[1] .. ": opens a window " .. tostring(p.gui))
  check(p.dll == false and p.dotnet == false, e[1] .. ": a library or .NET")
  check(p.name == "Simple Launcher Executable", e[1] .. ": name " .. tostring(p.name))
  check(p.company == "Simple Launcher User", e[1] .. ": company " .. tostring(p.company))
  check(p.version == "1.1.0.14", e[1] .. ": version " .. tostring(p.version))
  check(parse(s:sub(1, 300)) == nil or parse(s:sub(1, 300)).name == nil,
        e[1] .. ": a cut file named itself")
end

check(parse("not a program") == nil, "text read as a program")
check(parse("MZ" .. ("\0"):rep(100)) == nil, "an MZ with no PE header read as a program")
check(pe.runs_on("x86", "x86-64") and pe.runs_on("x86-64", "x86-64"),
      "x86 programs on x86-64, as /Devices/cpu names it")
check(not pe.runs_on("ARM64", "x86-64"), "ARM programs on x86-64")
check(not pe.runs_on("x86-64", "aarch64"), "x86 programs on ARM, which needs a translator")

if #failed > 0 then
  print(("FAIL: %d of %d checks on the Windows executable reader:"):format(#failed, checks))
  for _, f in ipairs(failed) do print("  " .. f) end
  os.exit(1)
end

print(("PASS: %d checks on the Windows executable reader"):format(checks))
