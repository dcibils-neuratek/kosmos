-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- keyboard: which layout the keyboard types.
--
--   keyboard           the layout chosen, and the ones there are
--   keyboard latam     choose it: kept, and typed from the next key
--   keyboard apply     the chosen one given to the console again (init, at boot)
--
-- `docs/keys.md` K3. The console turns keys into characters with the Keymap
-- Kit, and `keyboard.lua` is the one place a layout is chosen and handed to
-- it. Preferences' Keyboard page (K4) will choose with the same call.

local keyboard = use("/Kosmos/Libraries/keyboard.lua")

local want = args:match("^%s*(%S*)")

if want == "" then
  local chosen = keyboard.chosen()

  print("layout: " .. chosen)

  for _, name in ipairs(keyboard.layouts()) do
    print((name == chosen and "  * " or "    ") .. name)
  end

  return
end

if want == "apply" then
  local full, why = keyboard.apply()

  if not full then error("keyboard: " .. tostring(why), 0) end

  print("keyboard: " .. full)
  return
end

local full, why = keyboard.choose(want)

if not full then error("keyboard: " .. tostring(why), 0) end

print("keyboard: " .. full)
