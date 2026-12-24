-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What comes next in the play queue, on this machine (`user/lib/playqueue.lua`).
--
--   build/host/lua tools/test_playqueue.lua
--
-- The order alone: songs put in, taken out, moved and shuffled while one is
-- heard and the next is already decoded. No sound and no decoder - what is
-- heard is `x86-player`'s and `x86-upnext`'s. The kits are stand-ins that
-- only have to be there.

local audio = { format = function() return { period = 1024 } end }

fs = { read = function() return nil end }
sys = { ticks = os.time }

function use(path)
  if path:find("audio.lua") then return audio end
  return { open = function() end }
end

local playqueue = assert(loadfile(arg[1] or "user/lib/playqueue.lua"))()
local passed, failed = 0, 0

local function check(ok, what)
  if ok then passed = passed + 1 else failed = failed + 1 print("  FAIL: " .. what) end
end

local function song(name) return { path = name } end

-- A queue of a, b, c, d and e with the song at `pos` heard and the one at
-- `decoded` the last whose samples the kit has been handed.
local function queue(pos, decoded)
  local q = assert(playqueue.open{})

  for i, n in ipairs({ "a", "b", "c", "d", "e" }) do q.list[i], q.order[i] = song(n), i end

  q.pos, q.decode_pos = pos, decoded
  q.ids = { { pos = pos, index = pos }, { pos = decoded, index = decoded } }
  return q
end

local function names(q)
  local out = {}

  for i, k in ipairs(q.order) do out[i] = q.list[k].path .. (q.added[k] and "*" or "") end

  return table.concat(out, " ")
end

local function is(q, want, what)
  check(names(q) == want, ("%s: %s, not %s"):format(what, names(q), want))
  check(q.ids[1].pos == q.pos and q.ids[2].pos == q.decode_pos, what .. ": the ids know their places")
end

local q = queue(2, 2)

check(q:insert({ song("x"), song("y") }, true) == 3, "next is place 3")
is(q, "a b x* y* c d e", "two played next")
q:insert({ song("z") }, false)
is(q, "a b x* y* z* c d e", "one played later, after those added")
q:insert({ song("w") }, true)
is(q, "a b w* x* y* z* c d e", "and one next, before them")

check(#q:coming() == 7 and q:coming()[1].song.path == "w" and q:coming()[1].added, "w comes first")
check(#q:coming(3) == 3, "three of them, when three are asked for")

check(q:move(7, 3), "c dragged to the front")
is(q, "a b c* w* x* y* z* d e", "c is among the added")
check(q:move(3, 10), "and to the end")
is(q, "a b w* x* y* z* d e c", "where it is not")
check(not q:move(4, 4) and not q:move(4, 5), "to where it is, nothing moves")
check(not q:move(2, 5) and not q:remove(2) and not q:remove(1), "the song heard stays, and what was heard")
check(q:remove(4), "x taken out")
is(q, "a b w* y* z* d e c", "without x")
check(q:clear() == 6, "six cleared")
is(q, "a b", "only what was heard")
check(q.pos == 2 and #q:coming() == 0, "b still playing")

q = queue(2, 3)
check(q:insert({ song("x") }, true) == 4, "with c decoded already, next is after it")
is(q, "a b c x* d e", "c stays the next")
check(q:coming()[1].fixed and not q:coming()[2].fixed, "c is said to be fixed")
check(not q:remove(3) and not q:move(3, 6), "and cannot be changed")
check(q:move(6, 1), "a move above it")
is(q, "a b c e* x* d", "stops below it")

for _ = 1, 20 do
  q = queue(2, 3)
  q:insert({ song("x"), song("y") }, false)
  q:shuffle(true)
  check(q.order[q.pos] == 2, "b is heard still, shuffled")
  check(q:coming()[1].song.path == "c" and q:coming()[2].song.path == "x"
        and q:coming()[3].song.path == "y", "the decoded song, then the added: " .. names(q))
  check(#q.order == 7, "and none is lost")
  q:shuffle(false)
  is(q, "a b c x* y* d e", "put back in order")
end

q = queue(5, 5)
q.decoded_last, q.ended_sent = true, true
q:insert({ song("x") }, true)
check(q.more and q:after(q.pos) == 6, "after the end was told, there is more")
q = queue(5, 5)
q.decoded_last = true
q:insert({ song("x") }, true)
check(not q.decoded_last, "before it was told, decoding goes on")

local list = { song("a") }

q = playqueue.open{}
check(q:insert(list, true) == nil, "nothing played yet takes nothing")

print(("playqueue: %d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
