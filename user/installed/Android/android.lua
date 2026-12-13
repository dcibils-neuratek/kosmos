-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon sandboxes
-- kosmos: name Android on Kosmos
-- kosmos: section System
-- kosmos: about LineageOS 20 by Waydroid, in a Linux sandbox
-- kosmos: depends alpine
-- **Android on Kosmos** (`docs/androidapp.md`, AA1): the Linux window
-- started with Android's settings, its images the ones in this
-- application's folder.
--
--   android                 Android, 1280 by 800
--   android --tell ...      options of the Linux window's, which come first

local android = use("/Kosmos/Libraries/android.lua")
local files = use("/Kosmos/Libraries/files.lua")

local FOLDER = "/Home/Apps/Android"
local PACKAGES = "alpine-base eudev seatd cage wlr-randr dbus font-dejavu waydroid"

local settings = table.concat({
  "1280x800",
  "--memory 3072",
  "--pointer touch",
  "--disk " .. android.DISK,
  "--disk-mb 2048",
  "--android " .. FOLDER,
  "--control " .. android.CONTROL,
  '--app "dbus-run-session waydroid show-full-ui"',
  '--packages "' .. PACKAGES .. '"',
}, " ")

-- The folder Kosmos asks Android through, made before it is shared.
files.make_folder(android.CONTROL)

-- The Linux window takes the first of each option, so those given here win.
local given = tostring(args or "")

local ok, why = fs.send("/Running/wm", { type = "launch", program = "linux", wait = false,
                                         args = (given ~= "" and given .. " " or "") .. settings })
print(ok and "android: opened the Linux window" or ("android: " .. tostring(why)))
