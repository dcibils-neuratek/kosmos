-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The programs Windows lists, `wine.programs` in `user/lib/wine.lua`
-- (`docs/windows.md` W4): the agent's manifest read into names, folders as
-- Windows names them and icons, sorted by name; an old line without a
-- folder kept, a broken line skipped, and nothing at all said as nil.

local manifest
local icons = { ["/Sandboxes/Windows/programs/7-zip-7-zip-file-manager.png"] = true }

fs = {
  read = function(path) return path == "/Sandboxes/Windows/programs.txt" and manifest or nil end,
  getattr = function(path) return icons[path] and { size = 1 } or nil end,
}

function use(path)
  if path:match("files%.lua$") then return { parent = function() return "/Sandboxes" end } end
  if path:match("sandboxes%.lua$") then return { disk_path = function() return "/Sandboxes/windows.img" end } end
  if path:match("guestcontrol%.lua$") then return { new = function() return {} end } end
  return {}
end

local wine = dofile("user/lib/wine.lua")
local checks, failed = 0, {}

local function check(ok, what)
  checks = checks + 1
  if not ok then failed[#failed + 1] = what end
end

check(wine.programs() == nil, "no manifest is nil")

manifest = ""
check(#wine.programs() == 0, "an empty manifest is no programs")

manifest = table.concat({
  "notepad-plus-plus\tNotepad++\t/root/.wine/drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/Notepad++.lnk\t/root/.wine/dosdevices/c:/Program Files/Notepad++",
  "7-zip-7-zip-file-manager\t7-Zip File Manager\t/root/.wine/drive_c/ProgramData/x.lnk\t/root/.wine/drive_c/Program Files/7-Zip",
  "irfanview\t\t/root/.wine/drive_c/x.lnk\t/root/.wine/dosdevices/d:",
  "old\tOld One\t/root/.wine/drive_c/y.lnk",
  "broken",
  "",
}, "\n")

local list = wine.programs()

check(#list == 4, "four programs, the broken line skipped")
check(list[1].name == "7-Zip File Manager" and list[2].name == "irfanview", "sorted by name, a nameless one by its id")
check(list[1].folder == "C:\\Program Files\\7-Zip", "a folder under drive_c, as Windows names it")
check(list[3].folder == "C:\\Program Files\\Notepad++", "a folder by dosdevices, as Windows names it")
check(list[2].folder == "D:\\", "a drive's root")
check(list[4].name == "Old One" and list[4].folder == "", "a line without a folder kept")
check(list[1].icon == "/Sandboxes/Windows/programs/7-zip-7-zip-file-manager.png" and list[3].icon == nil,
      "an icon where Windows took one out, none where it did not")
check(wine.LAUNCHERS == "/Home/Deskbar/Windows", "launchers in /Home/Deskbar/Windows")

if #failed > 0 then
  print(("FAIL: %d of %d checks on the programs Windows lists:"):format(#failed, checks))
  for _, what in ipairs(failed) do print("  " .. what) end
  os.exit(1)
end

print(("PASS: %d checks on the programs Windows lists (the agent's manifest read into names, folders as Windows names them, icons and order; an old line kept, a broken one skipped)"):format(checks))
