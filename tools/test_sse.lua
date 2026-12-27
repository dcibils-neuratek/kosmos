-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- `sse.lua` on this machine: one stream, cut in every way it can be.
--
--   build/host/lua tools/test_sse.lua user/lib/sse.lua

local sse = dofile(arg[1])
local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then failed = failed + 1; print("FAIL: " .. what) end
end

local function read(pieces)
  local out = {}
  local s = sse.new(function(data, name) out[#out + 1] = name .. "=" .. data end)

  for _, p in ipairs(pieces) do assert(s:feed(p)) end
  return table.concat(out, "|")
end

local TEXT = "\u{feff}: a comment\r\nevent: delta\r\ndata: {\"text\":\"caf\u{e9}\"}\r\n\r\n"
             .. "data: one\ndata:two\n\nid: 7\nretry: 10\n\r\revent: end\rdata\r\rdata: [DONE]\n\n"
             .. "data: never finished"
local WANT = "delta={\"text\":\"caf\u{e9}\"}|message=one\ntwo|end=|message=[DONE]"

check(read({ TEXT }) == WANT, "whole: " .. read({ TEXT }))

local each = {}
for i = 1, #TEXT do each[i] = TEXT:sub(i, i) end
check(read(each) == WANT, "a byte at a time: " .. read(each))

for cut = 1, #TEXT - 1 do
  check(read({ TEXT:sub(1, cut), "", TEXT:sub(cut + 1) }) == WANT, "cut after byte " .. cut)
end

-- An event with no end is refused rather than held.
local s, ok, why = sse.new(function() end), true, nil
local block = ("x"):rep(1024 * 1024)
for _ = 1, 9 do ok, why = s:feed(block); if not ok then break end end
check(not ok and why:find("8 MB"), "a line of nine megabytes was taken")

print((failed == 0 and "PASS: " or "FAIL: ") .. checks - failed .. " of " .. checks .. " checks on sse.lua")
os.exit(failed == 0 and 0 or 1)
