-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: name Sums
--
-- Lesson 16 of the IDE's tutorial, finished: Calculator opened and its
-- buttons pressed by name, and what it shows read back.

local auto = use("/Kosmos/Libraries/automate.lua")

local calculator, why = auto.open("Calculator")

if not calculator then
  print("sums: " .. tostring(why))
  return
end

-- One sum, a button at a time: what Calculator then shows, or nil and why.
local function work_out(keys)
  for _, key in ipairs(keys) do
    local ok, no = calculator:press(key)

    if not ok then return nil, no end
  end

  return calculator:read("Result")
end

for _, n in ipairs({ 6, 7, 8 }) do
  local answer, no = work_out({ "C", tostring(n), "×", "7", "=" })

  if not answer then
    print("sums: " .. tostring(no))
    return
  end

  print(("sums: %d times 7 is %s"):format(n, answer))
end
