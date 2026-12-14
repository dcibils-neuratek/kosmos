-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The APK reader, `user/lib/apk.lua` (`docs/androidapp.md` 2.4): Fossify
-- Notes 1.7.0's binary manifest read for its package, version, oldest
-- Android and the resources its label and icon are, and the rule for which
-- processors' code runs here.

local apk = dofile("user/lib/apk.lua")
local checks, failed = 0, {}

local function check(ok, what)
  checks = checks + 1
  if not ok then failed[#failed + 1] = what end
end

local f = assert(io.open("tools/fixtures/apk/notes-AndroidManifest.xml", "rb"))
local bytes = f:read("a")
f:close()

local m = apk.manifest(bytes)

check(m ~= nil, "the manifest did not read")
m = m or {}
check(m.package == "org.fossify.notes", "package: " .. tostring(m.package))
check(m.version == "1.7.0", "version: " .. tostring(m.version))
check(m.min_sdk == 26, "minSdkVersion: " .. tostring(m.min_sdk))
check(type(m.label) == "table" and m.label.ref == 0x7f110053, "the label is not its resource")
check(type(m.icon) == "table" and m.icon.ref >> 24 == 0x7f, "the icon is not a resource")
check(apk.string(nil, "Notes") == "Notes", "a label that is a string is itself")
check(apk.manifest("not xml") == nil, "something else read as a manifest")
check(apk.manifest(bytes:sub(1, 40)) == nil, "a cut manifest named a package")

local abis = apk.abis{ "lib/x86/a.so", "lib/arm64-v8a/a.so", "lib/arm64-v8a/b.so", "classes.dex" }

check(#abis == 2 and abis[1] == "arm64-v8a" and abis[2] == "x86", "abis: " .. table.concat(abis, ","))
check(apk.runs_on({}, "aarch64") and apk.runs_on({}, "x86_64"), "no native code runs anywhere")
check(apk.runs_on({ "arm64-v8a" }, "aarch64"), "ARM 64-bit code on ARM")
check(not apk.runs_on({ "armeabi-v7a" }, "aarch64"), "ARM 32-bit code has no mode to run in")
check(not apk.runs_on({ "arm64-v8a" }, "x86_64"), "ARM code on x86-64 has no translator")
check(apk.runs_on({ "x86", "x86_64" }, "x86_64"), "x86-64 code on x86-64")
check(apk.runs_on({ "x86_64" }, "x86-64"), "x86-64 code on x86-64, as /Devices/cpu names it")
check(not apk.runs_on({ "arm64-v8a" }, "x86-64"), "ARM code on x86-64, as /Devices/cpu names it")

if #failed > 0 then
  print(("FAIL: %d of %d checks on the APK reader:"):format(#failed, checks))
  for _, why in ipairs(failed) do print("  " .. why) end
  os.exit(1)
end

print(("PASS: %d checks on the APK reader (Notes's manifest: package, version, "
       .. "oldest Android, label and icon; which processors' code runs here)"):format(checks))
