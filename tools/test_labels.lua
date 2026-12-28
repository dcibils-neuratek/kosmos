-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Labels that open something end in "…", never in three full stops
-- (`docs/uireview.md`, rule 7). The files to read are the arguments:
--
--   build/host/lua tools/test_labels.lua user/bin/apps/network.lua ...
--
-- A label is a string given as `text =`. Printed lines are not looked at.

local fails, labels = 0, 0

for _, path in ipairs(arg) do
  local n = 0

  for line in io.lines(path) do
    n = n + 1

    if not line:match("^%s*%-%-") then
      for text in line:gmatch('%f[%w_]text%s*=%s*"([^"]*)"') do
        labels = labels + 1

        if text:match("%w%.%.%.$") then
          fails = fails + 1
          print(("  FAIL: %s:%d: \"%s\" ends in three full stops"):format(path, n, text))
        end
      end
    end
  end
end

if labels < 500 then
  fails = fails + 1
  print("  FAIL: only " .. labels .. " labels were read")
end

if fails > 0 then print("FAIL: " .. fails .. " on the labels' dots") os.exit(1) end

print(("PASS: %d labels, none ending in three full stops"):format(labels))
