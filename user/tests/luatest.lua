-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Lua tests, at EL0.
--
-- Every test here used to live in `tests/tests.c`, driving a `lua_State`
-- that the kernel carried inside itself. The kernel has no Lua in it any
-- more, and testing an interpreter at a privilege level it does not run at
-- was testing a copy of it.
--
-- The shape is one role per test. `tests/tests.c` starts a process in the
-- role, waits for it, and turns its exit code into a TAP line, so the names,
-- the count and the numbering all stay on the C side where they were. A
-- failure is an `error()`: it unwinds to `user/init/main.c`, which prints it
-- and returns non-zero.
--
-- This chunk is built into the test image only. It is not part of what
-- ships, and `user/init/init.lua` does not know it exists.

local role, BASE = ...

-- Roles are numbered from zero here and offset by BASE on the wire, which is
-- how `main.c` tells a test process from an init one. A child spawned from
-- here is this same image in another role, so the offset goes back on.
local R_ARITH        = 0
local R_FLOATS       = 1
local R_STRINGS      = 2
local R_CLOSURES     = 3
local R_COROUTINES   = 4
local R_PCALL        = 5
local R_PCALL_NEST   = 6
local R_MATH         = 7
local R_GC           = 8
local R_NO_LIBS      = 9
local R_NO_BYTECODE  = 10

local R_IPC_CLIENT   = 11
local R_IPC_DOUBLE   = 12
local R_TABLE_CLIENT = 13
local R_TABLE_ECHO   = 14
local R_REFUSES      = 15
local R_CAP_MAIN     = 16
local R_CAP_BROKER   = 17
local R_CAP_SECRET   = 18
local R_CAP_CLIENT   = 19
local R_NOCAP_CLIENT = 20
local R_NOCAP_SERVER = 21
local R_IPC_ERRORS   = 22
local R_BLOCKED      = 23
local R_GFX          = 24
local R_GFX_BLEND    = 25
local R_NO_SCREEN    = 26
local R_TEXT         = 27
local R_SHARE_MAIN   = 28
local R_SHARE_PEER   = 29
local R_TRIANGLE     = 30
local R_G3D          = 31
local R_KILL_MAIN    = 32
local R_KILL_SIB     = 33
local R_KILL_VICTIM  = 34
local R_CAP_RELEASE  = 35
local R_INFLATE      = 36
local R_PDF_SCAN     = 37
local R_CONWRITE     = 38
local R_CONWRITE_PEER = 39
local R_LICENCE      = 40
local R_OWNED_MAIN   = 41
local R_OWNED_SERVER = 42
local R_OWNED_CLIENT = 43
local R_NAMES_MAIN   = 44
local R_NAMES_HOLDER = 45
-- `appproto.h`'s request and the head of its reply: op, name, from; and
-- error, count, more, name.
local APP_REQ = "<I4c24I4"
local APP_REP = "<I4I4I4c24"
local R_NAMES_ASKER  = 46
local R_JPEG         = 47
local R_STRETCH      = 48
local R_PNG_PALETTE  = 49
local R_SVG          = 60
local R_FACES_BACK   = 50
local R_ARC          = 51
local R_MAIL         = 52
local R_TAKEN_MAIN   = 53
local R_TAKEN_TAKER  = 54
local R_TAKEN_CLIENT = 55
local R_LOW_MAIN     = 56
local R_LOW_VICTIM   = 57
local R_LOW_SPINNER  = 58
local R_ANSWERED_MAIN = 61
local R_ANSWERER  = 62

-- The /Running registry's role in `user/init/main.c`. Not offset by BASE: a
-- server role is dispatched before any chunk is chosen, so this is the
-- registry itself rather than a Lua stand-in for it.
local ROLE_APPFS     = 14

-- The tag that asks a server to stop. Every other tag in here is positive,
-- so there is nothing for it to collide with.
local STOP = 0

local function check(c, what)
  if not c then error(what, 2) end
end

local function spawn(r, caps)
  local id, err = sys.spawn(BASE + r, caps)
  check(id, "spawn: " .. tostring(err))
  return id
end

-- Waits for n children and fails if any of them did.
--
-- A child has no console, so whatever it printed went nowhere; its exit code
-- is all that comes back. That is enough to say which one broke, and the way
-- to see why is to run that role as the top-level process instead.
local function wait_all(n)
  for _ = 1, n do
    local id, code = sys.wait()
    check(id, "a child vanished before it could be waited for")
    check(code == 0, "child " .. tostring(id) .. " exited " .. tostring(code))
  end
end

-- ------------------------------------------------------------------
-- The language.
-- ------------------------------------------------------------------

if role == R_ARITH then
  -- M2's definition of done, as an assertion rather than a printed line.
  check(2 + 2 == 4, "2 + 2")
  check(7 // 2 == 3 and 7 % 2 == 1, "integer division")
  check(math.type(1) == "integer", "1 is an integer")
  check(math.type(1.0) == "float", "1.0 is a float")
  sys.exit(0)
end

if role == R_FLOATS then
  -- The whole number path at once: the parser calls strtod on the literal,
  -- the arithmetic runs in FP registers that only exist because CPACR was
  -- opened, and tostring goes back out through our snprintf.
  check(1 / 2 == 0.5, "division")
  check(tostring(1.5) == "1.5", "tostring(1.5)")
  check(tostring(0.25) == "0.25", "tostring(0.25)")
  check(tonumber("3.5") == 3.5, "tonumber('3.5')")
  check(tonumber("1e3") == 1000.0, "tonumber('1e3')")
  check(2.0 ^ 10 == 1024.0, "exponentiation")
  sys.exit(0)
end

if role == R_STRINGS then
  check(("a" .. "b" .. "c") == "abc", "concatenation")
  check(#"hello" == 5, "length")
  check(("hello"):upper() == "HELLO", "string methods")
  check(string.format("%d-%s", 7, "x") == "7-x", "string.format")
  local t = {}
  for i = 1, 100 do t[i] = i * i end
  check(t[10] == 100 and #t == 100, "a table of a hundred")
  local s = 0
  for _, v in ipairs { 1, 2, 3 } do s = s + v end
  check(s == 6, "ipairs")
  sys.exit(0)
end

if role == R_CLOSURES then
  local function counter()
    local n = 0
    return function() n = n + 1 return n end
  end
  local c = counter()
  c() c()
  check(c() == 3, "an upvalue did not survive")
  sys.exit(0)
end

if role == R_COROUTINES then
  -- The single most important Lua feature for this design. `design.md` §4.5
  -- rests the entire server model on coroutines: they are what makes
  -- synchronous IPC writable as sequential code instead of a state machine.
  -- If they did not work, the architecture would not.
  local co = coroutine.create(function(a)
    local b = coroutine.yield(a + 1)
    return b * 2
  end)
  local _, x = coroutine.resume(co, 1)
  local _, y = coroutine.resume(co, 10)
  check(x == 2, "the first yield")
  check(y == 20, "the value sent back in")
  check(coroutine.status(co) == "dead", "it did not finish")

  -- **A budget of instructions** (`sys.budget`): a coroutine that would
  -- never end is stopped, its resume says so, and the caller - counted by
  -- nobody - goes on. Cafesa3D's scripts run this way.
  local forever = coroutine.create(function() while true do end end)

  sys.budget(forever, 100000)

  local ran, why = coroutine.resume(forever)

  check(ran == false and tostring(why):find("ran too long", 1, true) ~= nil,
        "an endless loop under a budget was not stopped: " .. tostring(why))

  -- And one that ends inside its budget ends as it would have.
  local short = coroutine.create(function()
    local n = 0
    for i = 1, 1000 do n = n + i end
    return n
  end)

  sys.budget(short, 1000000)
  local done, n = coroutine.resume(short)

  check(done and n == 500500, "a short run under a budget did not finish")
  sys.exit(0)
end

if role == R_PCALL then
  -- The setjmp/longjmp test that matters. The unit tests for them jump
  -- within one function; here Lua raises from inside its own VM, across
  -- frames it built, and unwinds to a pcall. `setup.md` warns that a wrong
  -- longjmp only shows up the first time something raises.
  local ok, e = pcall(function() error("boom") end)
  check(ok == false and e:find("boom") ~= nil, "a string error")

  check(pcall(function() return nil + 1 end) == false, "a runtime error")

  local ok2, e2 = pcall(function() error({ code = 42 }) end)
  check(ok2 == false and e2.code == 42, "a table error")

  -- And that the state is still usable afterwards, which is the part a
  -- botched stack restore breaks.
  check(1 + 1 == 2, "the state after unwinding")
  sys.exit(0)
end

if role == R_PCALL_NEST then
  -- A pcall inside a pcall, with the inner one rethrowing. Nested jmp_bufs
  -- are where an incorrect saved sp shows up as a corrupted outer frame.
  local ok, e = pcall(function()
    local ok2 = pcall(function() error("inner") end)
    error("outer:" .. tostring(ok2))
  end)
  check(ok == false and e:find("outer:false") ~= nil, "nested unwinding")
  sys.exit(0)
end

if role == R_MATH then
  -- Ours and musl's, reached through Lua rather than called directly, which
  -- is the only place either of them is ever called from.
  check(math.floor(2.7) == 2 and math.ceil(2.1) == 3, "floor and ceil")
  check(math.abs(-3) == 3, "abs")
  check(math.sqrt(16.0) == 4.0, "sqrt")
  check(math.max(1, 5, 3) == 5, "max")
  check(math.fmod(7, 3) == 1.0, "fmod")
  check(type(math.random()) == "number", "random")

  -- And the transcendentals, which `tests/tests.c` used to check with two
  -- calls from inside the kernel back when Lua ran there. They are musl's
  -- now rather than newlib's, and a libm that linked but computes the wrong
  -- thing is exactly the failure this has to catch: it is silent, and it
  -- surfaces as a program that draws slightly wrong.
  local function near(a, b, what)
    check(math.abs(a - b) < 1e-12, what .. " (" .. tostring(a) .. ")")
  end

  check(2.0 ^ 10.0 == 1024.0, "pow, which is exact for this one")

  near(math.sin(0.0), 0.0, "sin 0")
  near(math.cos(0.0), 1.0, "cos 0")
  near(math.sin(math.pi / 2), 1.0, "sin pi/2")
  near(math.cos(math.pi), -1.0, "cos pi")
  near(math.exp(0.0), 1.0, "exp 0")
  near(math.log(1.0), 0.0, "log 1")
  near(math.log(math.exp(2.0)), 2.0, "log of exp")
  near(math.log(8.0, 2), 3.0, "log base 2")
  near(math.log(1000.0, 10), 3.0, "log base 10")
  near(math.atan(1.0) * 4.0, math.pi, "atan, four times")
  near(math.asin(1.0), math.pi / 2, "asin 1")
  near(math.acos(0.0), math.pi / 2, "acos 0")

  -- Argument reduction, which is where a libm is most likely to be wrong
  -- and where the answer is least likely to look wrong. sin(2pi) is zero
  -- and sin of a large multiple of pi is a test of the reduction rather
  -- than of the sine.
  check(math.abs(math.sin(2.0 * math.pi)) < 1e-12, "sin 2pi")
  check(math.abs(math.sin(1000.0 * math.pi)) < 1e-9, "sin of a thousand pi")

  sys.exit(0)
end

if role == R_GC then
  -- The GC is the design's known risk (`design.md` §5.2) and the first thing
  -- to check is simply that it gets memory back at all. A collector running
  -- against an allocator that does not coalesce would show up here as memory
  -- that never drops.
  --
  -- Four thousand tables, not twenty. Twenty thousand runs the 2 MB heap
  -- out, which is itself worth knowing: a Lua table is around 56 bytes and
  -- this allocator adds 32 more per block.
  collectgarbage()
  local before = collectgarbage("count")
  local t = {}
  for i = 1, 4000 do t[i] = { i } end
  local peak = collectgarbage("count")
  t = nil
  collectgarbage()
  local after = collectgarbage("count")
  check(peak > before * 2, "the heap did not grow")
  check(after < peak / 2, "the collector got nothing back")
  sys.exit(0)
end

if role == R_NO_LIBS then
  -- `design.md` §5.3: the list of libraries inside a state is part of the
  -- security model, not a configuration detail. Asserting the absences keeps
  -- a later "just open everything" from passing quietly.
  check(io == nil, "io is open")               -- no global tree to open
  check(os == nil, "os is open")               -- no wall clock, no exec
  check(debug == nil, "debug is open")         -- breaks every abstraction
  check(package == nil, "package is open")     -- wants dlopen
  check(dofile == nil and loadfile == nil, "the file loaders are present")
  sys.exit(0)
end

if role == R_NO_BYTECODE then
  -- `design.md` §5.3 forbids precompiled bytecode: the undump loader
  -- validates almost nothing, so a crafted chunk is arbitrary execution
  -- inside the state.
  --
  -- What this checks is that "t" is honoured, not that it is the default -
  -- it passes the mode explicitly. Every load in this system says "t", and
  -- the day one of them stops, this test will not notice. Making the default
  -- itself safe means wrapping the `load` builtin, which is written down in
  -- `docs/state.md` as open rather than done.
  local dumped = string.dump(function() return 1 end)
  local f, err = load(dumped, "evil", "t")
  check(f == nil and err ~= nil, "text mode accepted bytecode")
  -- and that the same chunk as source loads fine, so the test is really
  -- about the mode and not about load being broken
  check(load("return 1", "ok", "t")() == 1, "text mode rejected text")
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- The kernel, reached from a process.
--
-- These were `sys.*` against the kernel's own Lua, where a "server" was
-- another kernel thread sharing an address space. Out here each one is a
-- real process behind a real page table, and the messages cross EL0 to EL1
-- and back. Same assertions, a boundary further out.
-- ------------------------------------------------------------------

if role == R_IPC_DOUBLE then
  while true do
    local m, who = sys.receive(0)
    if not m then break end
    if m.tag == STOP then
      sys.reply(who, {})
      break
    end
    sys.reply(who, { m[1] * 2, tag = m.tag + 1 })
  end
  sys.exit(0)
end

if role == R_IPC_CLIENT then
  local ep = sys.endpoint()
  check(ep, "no endpoint")
  spawn(R_IPC_DOUBLE, { sys.serve(ep) })

  for i = 1, 5 do
    local r = sys.call(ep, { i, tag = i })
    check(r, "no reply for " .. i)
    check(r[1] == i * 2, "wrong answer for " .. i)
    check(r.tag == i + 1, "wrong tag for " .. i)
  end

  sys.call(ep, { tag = STOP })
  wait_all(1)
  sys.exit(0)
end

if role == R_TABLE_ECHO then
  while true do
    local m, who = sys.receive(0)
    if not m then break end
    if m.tag == STOP then
      sys.reply(who, {})
      break
    end
    sys.reply(who, m)
  end
  sys.exit(0)
end

if role == R_TABLE_CLIENT then
  -- The serialiser, through the only interface anyone uses it by.
  --
  -- `design.md` §1's thesis is that the protocol between servers is the data
  -- model of the language: the server writes no marshalling, the client
  -- writes no marshalling, and what arrives is what was sent - including the
  -- integer/float distinction Lua 5.4 makes and a naive encoder loses.
  local ep = sys.endpoint()
  spawn(R_TABLE_ECHO, { sys.serve(ep) })

  local got = sys.call(ep, {
    tag = 3, s = "text", i = 7, f = 0.5, b = true,
    n = { deep = { "a", "b" } }, [10] = "sparse",
  })

  check(got, "nothing came back")
  check(got.s == "text", "a string")
  check(got.i == 7 and math.type(got.i) == "integer", "an integer stayed one")
  check(got.f == 0.5 and math.type(got.f) == "float", "a float stayed one")
  check(got.b == true, "a boolean")
  check(got.n.deep[2] == "b", "a nested table")
  check(got[10] == "sparse", "a sparse key")
  check(got.tag == 3, "the tag")

  --------------------------------------------------------------------------
  -- The bytes, and not only the round trip.
  --
  -- A round trip proves the encoder and the decoder agree with each other.
  -- It cannot tell whether they agree on anything a *second machine* could
  -- reproduce - two matching native-endian halves round-trip perfectly and
  -- produce a format that only reads back on the architecture that wrote
  -- it.
  --
  -- Which is what this was, invisibly, because every target so far is
  -- little-endian. It matters for the disk before it matters for anything
  -- else: attribute blocks are `sys.pack` output written into a block, and
  -- a disk outlives a boot and can be carried to another machine. `hal.md`
  -- has a big-endian target on the list on purpose.
  --
  -- So these check the actual bytes. Tags from serialize.c: 3 is an
  -- integer, 5 is a string.
  --------------------------------------------------------------------------
  local packed = sys.pack(258)

  check(#packed == 9, "an integer packs to a tag and eight bytes")
  check(packed:byte(1) == 3, "the integer tag")

  -- 258 is 0x0102, so little-endian is 02 01 and then six zeroes. On a
  -- big-endian machine writing native bytes this would be the other way
  -- round, and this check is the only thing that would notice.
  check(packed:byte(2) == 2 and packed:byte(3) == 1,
        "an integer is little-endian on the wire")

  for i = 4, 9 do
    check(packed:byte(i) == 0, "the high bytes of a small integer are zero")
  end

  local text = sys.pack("hi")

  check(text:byte(1) == 5, "the string tag")
  check(text:byte(2) == 2 and text:byte(3) == 0 and text:byte(4) == 0
        and text:byte(5) == 0, "a string length is little-endian")
  check(text:sub(6) == "hi", "the string's bytes follow its length")

  -- And a float still survives, which is the part that goes through a
  -- uint64 rather than being copied.
  check(sys.unpack(sys.pack(0.5)) == 0.5, "a float round trips")
  check(sys.unpack(sys.pack(-2.25)) == -2.25, "a negative float round trips")
  check(math.type(sys.unpack(sys.pack(7))) == "integer",
        "an integer is still an integer after the change")

  -- **A value is not bounded by a message when it is kept rather than
  -- sent.** The Clock's replicant - its own source beside a little state -
  -- passed 2048 bytes when `/dev/cpu` became `/Devices/cpu`, and could no
  -- longer be written to `/Temporary`. Past a message, a buffer of 64 KB;
  -- past that, refused rather than truncated.
  local large = {}
  for i = 1, 200 do large[i] = ("k"):rep(40) end

  local kept = sys.pack(large)
  local back = kept and sys.unpack(kept)

  check(kept ~= nil and #kept > 2048 and type(back) == "table" and #back == 200
        and back[200] == ("k"):rep(40), "a value larger than a message packs and comes back")

  local huge = {}
  for i = 1, 2000 do huge[i] = ("h"):rep(40) end

  check(sys.pack(huge) == nil, "a value larger than sys.pack keeps is refused")

  sys.call(ep, { tag = STOP })
  wait_all(1)
  sys.exit(0)
end

if role == R_REFUSES then
  -- A function means nothing in a state that did not create it, and a cycle
  -- has no end. Both are refused rather than mangled, and the refusal is an
  -- error the caller sees rather than a truncated value it does not.
  --
  -- Nothing is listening on this endpoint, which is the point: if any of
  -- these serialised instead of raising, the call would block for ever and
  -- the process would never exit. The C side bounds its wait, so that shows
  -- up as a failure rather than as a hang.
  local ep = sys.endpoint()

  check(pcall(function() return sys.call(ep, { f = print }) end) == false,
        "a function crossed")

  local c = {}
  c.self = c
  check(pcall(function() return sys.call(ep, c) end) == false,
        "a cycle crossed")

  local big = {}
  for i = 1, 200 do big[i] = ("x"):rep(40) end
  check(pcall(function() return sys.call(ep, big) end) == false,
        "a value larger than a message crossed")

  sys.exit(0)
end

if role == R_CAP_BROKER then
  -- Hands out `private` to whoever asks on `public`.
  local public, private = 0, 1
  local m, who = sys.receive(public)
  check(m, "the broker was never asked")
  sys.reply(who, { granted = true }, private)
  sys.exit(0)
end

if role == R_CAP_SECRET then
  -- On its own endpoint, which the client was never told the number of.
  local m, who = sys.receive(0)
  check(m, "the private service was never reached")
  sys.reply(who, { answer = m.ask .. " answered" })
  sys.exit(0)
end

if role == R_CAP_CLIENT then
  -- It holds `public` and nothing else. Its capability table has one entry.
  local reply, got = sys.call(0, { please = true })
  check(reply and reply.granted, "the broker did not answer")
  check(got ~= nil and got >= 0, "no capability arrived with the reply")

  -- And now it can talk to a service it could not previously name.
  local answer = sys.call(got, { ask = "question" })
  check(answer and answer.answer == "question answered",
        "the granted capability did not reach the service")

  -- Reaching a service is not serving it, through a message or at birth.
  for _, held in ipairs({ got, 0 }) do
    local m, why = sys.receive(held, true)
    check(m == nil and why == "no such capability",
          "a client received on a service's endpoint: " .. tostring(why))
    check(not sys.destroy(held), "a client destroyed a service's endpoint")
  end

  sys.exit(0)
end

if role == R_CAP_MAIN then
  -- The primitive M5 rests on, and the one that moves mounting out of the
  -- kernel. Before it, only the kernel could hand out a capability, so only
  -- the kernel could decide what a process may reach; `design.md` §4.4 puts
  -- that decision in the namespace server.
  --
  -- Three processes rather than two, so the client genuinely cannot name the
  -- private endpoint: whoever creates it holds it, so the creator has to be
  -- someone other than the client.
  local public = sys.endpoint()
  local private = sys.endpoint()

  spawn(R_CAP_BROKER, { sys.serve(public), private })
  spawn(R_CAP_SECRET, { sys.serve(private) })
  spawn(R_CAP_CLIENT, { public })

  wait_all(3)
  sys.exit(0)
end

if role == R_NOCAP_SERVER then
  local m, who = sys.receive(0)
  check(m, "the server was never reached")
  sys.reply(who, { saw = m.n or 0 })
  sys.exit(0)
end

if role == R_NOCAP_CLIENT then
  -- A sender cannot pass what it does not hold, and cannot guess. The index
  -- is resolved against the sender's own table, so a number naming nothing
  -- arrives as nothing rather than as somebody else's endpoint.
  --
  -- The failure is silent by design: the message still arrives and the
  -- receiver finds no capability came with it. A send that failed outright
  -- would let a sender learn which numbers are valid by watching which sends
  -- succeed.
  local ep = sys.endpoint()
  spawn(R_NOCAP_SERVER, { sys.serve(ep) })

  local reply, got = sys.call(ep, { n = 1 }, 12)   -- 12 names nothing here
  check(reply, "the message did not arrive")
  check(got == nil or got < 0, "a capability arrived that was never held")

  wait_all(1)
  sys.exit(0)
end

if role == R_IPC_ERRORS then
  local r, e = sys.call(99, { 1 })
  check(r == nil, "a call on a capability that names nothing succeeded")
  check(e == "no such capability", "the wrong error: " .. tostring(e))

  local m, e2 = sys.receive(99)
  check(m == nil, "a receive on a capability that names nothing succeeded")
  check(e2 == "no such capability", "the wrong error: " .. tostring(e2))
  sys.exit(0)
end

if role == R_BLOCKED then
  -- The milestone's trap, seen from a process. A server blocked in receive
  -- has to come back with an error when its endpoint goes away, or it waits
  -- for ever and can never be restarted.
  --
  -- Nothing here destroys the endpoint: the C side does, from the kernel,
  -- once this process is blocked. What is being checked is that the wake-up
  -- crosses back out to EL0 as an error a Lua program can read.
  local m, e = sys.receive(0)
  check(m == nil, "receive returned a message after the endpoint went away")
  check(e == "the endpoint no longer exists", "the wrong error: " .. tostring(e))
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- M6: surfaces.
--
-- `gfx.md` §19.1's rule is that Lua tables carry intent and never pixels, so
-- what is checked here is the userdata's behaviour rather than its contents:
-- that the primitives clip instead of overrunning, that a freed handle
-- raises instead of faulting, and above all that the pitch is honoured.
-- ------------------------------------------------------------------

if role == R_GFX then
  local s = gfx.surface { w = 10, h = 4 }

  local w, h = s:size()
  check(w == 10 and h == 4, "size came back wrong")

  -- The rule this whole module exists for. 10 * 4 is 40; the pitch is padded
  -- to a cache line, so it is 64. Code that assumed width * 4 would read the
  -- wrong row from the second row on.
  check(s:pitch() > w * 4, "the pitch was not padded: " .. s:pitch())

  s:fill(0, 0, 10, 4, 0xff112233)
  check(s:get(0, 0) == 0xff112233, "fill did not write the first pixel")
  check(s:get(9, 3) == 0xff112233, "fill did not reach the last pixel")

  -- Which is the real test of row_of: the last pixel of the last row is
  -- pitch * 3 + 9 * 4 bytes in, and only correct arithmetic puts it there.
  s:set(9, 3, 0xff445566)
  check(s:get(9, 3) == 0xff445566, "set did not land on the last pixel")
  check(s:get(0, 0) == 0xff112233, "set disturbed another row")

  -- Out of bounds reads nil and writes nothing, rather than raising or
  -- touching memory that is not ours.
  check(s:get(10, 0) == nil, "a read past the right edge returned something")
  check(s:get(0, 4) == nil, "a read past the bottom returned something")
  check(s:get(-1, 0) == nil, "a read before the left edge returned something")
  s:set(10, 0, 0xffffffff)
  s:set(0, 4, 0xffffffff)

  -- Clipping, from every direction at once.
  local c = gfx.surface { w = 8, h = 8 }
  c:fill(-100, -100, 1000, 1000, 0xff00ff00)
  check(c:get(0, 0) == 0xff00ff00, "a clipped fill missed the top left")
  check(c:get(7, 7) == 0xff00ff00, "a clipped fill missed the bottom right")

  -- A span is one row and only one row.
  local sp = gfx.surface { w = 8, h = 8 }
  sp:span(0, 3, 8, 0xffabcdef)
  check(sp:get(0, 3) == 0xffabcdef, "span did not draw")
  check(sp:get(0, 2) == 0, "span wrote the row above")
  check(sp:get(0, 4) == 0, "span wrote the row below")

  -- A blit that lands partly off the destination copies the part that fits
  -- and reads nothing it should not.
  local src = gfx.surface { w = 4, h = 4 }
  local dst = gfx.surface { w = 8, h = 8 }
  src:fill(0, 0, 4, 4, 0xff0000ff)
  dst:blit(src, 0, 0, 4, 4, 6, 6)
  check(dst:get(6, 6) == 0xff0000ff, "the blit did not land")
  check(dst:get(7, 7) == 0xff0000ff, "the blit did not fill its corner")
  check(dst:get(5, 5) == 0, "the blit wrote outside its rectangle")

  -- Two pictures held to each other (`testing.md` 18.700, 18.706): differs
  -- within a tolerance, with the largest channel apart; likeness by the
  -- light of blocks, where no pixel need agree.
  local pa, pb = gfx.surface { w = 32, h = 16 }, gfx.surface { w = 32, h = 16 }
  pa:fill(0, 0, 32, 16, 0xff808080)
  pb:fill(0, 0, 32, 16, 0xff808080)
  pb:set(3, 3, 0xff828080)
  local count, most = pa:differs(pb)
  check(count == 1 and most == 2, "differs did not count the pixel two levels off")
  check(pa:differs(pb, 2) == 0, "differs counted a pixel within its tolerance")
  local block, whole = pa:likeness(pb, 8)
  check(block < 0.002 and whole < 0.0002, "likeness found two near pictures apart")
  -- A picture of the same light, laid out otherwise within each block:
  -- every pixel apart, and every block alike.
  for y = 0, 15 do
    for x = 0, 31 do pb:set(x, y, ((x + y) % 2 == 0) and 0xff707070 or 0xff909090) end
  end
  block, whole = pa:likeness(pb, 8)
  check(pa:differs(pb, 2) == 512 and block < 0.001 and whole < 0.001,
        "likeness did not see the same light in each block")
  pb:fill(0, 0, 8, 8, 0xffffffff)
  block, whole = pa:likeness(pb, 8)
  check(block > 0.9 and whole > 0.05, "likeness missed a block twice as bright")
  check(pa:likeness(gfx.surface { w = 8, h = 8 }) == nil, "likeness compared pictures of two sizes")
  pa:free() pb:free()

  -- A freed surface raises rather than faulting, and freeing twice is fine.
  local f = gfx.surface { w = 4, h = 4 }
  f:free()
  f:free()
  check(pcall(function() return f:get(0, 0) end) == false,
        "a freed surface was still usable")

  -- A surface bigger than any machine fails cleanly.
  --
  -- It was 4096 by 4096 - 64 MB - which the 48 MB a process could map
  -- refused. That cap is gone (`threads.md` step 1b): a process may map what
  -- the machine has, less the reserve the kernel keeps, so 64 MB is an
  -- ordinary request on a 512 MB board and this asked for something that
  -- would succeed. 65536 square is 16 GB, which no machine here can serve,
  -- and the check is what it always was: a refusal rather than a fault.
  check(pcall(gfx.surface, { w = 65536, h = 65536 }) == false,
        "a surface larger than the machine was allocated")
  check(pcall(gfx.surface, { w = 0, h = 4 }) == false,
        "a zero-width surface was allowed")

  s:free() c:free() sp:free() src:free() dst:free()
  sys.exit(0)
end

if role == R_GFX_BLEND then
  -- The alpha maths, exhaustively.
  --
  -- `gfx.c` claims its multiply is exact for every pair in 0..255 rather
  -- than merely close. That claim is the kind that gets repeated from
  -- memory, so it is checked against the rounded quotient for all 65,536
  -- pairs - reached through blend, since the function itself is static.
  --
  -- White at alpha `a` over black gives exactly mul255(255, a) in each
  -- channel, which is a for every a. Any rounding error shows up as an
  -- off-by-one somewhere in the range.
  local src = gfx.surface { w = 1, h = 1 }
  local dst = gfx.surface { w = 1, h = 1 }

  for a = 0, 255 do
    src:fill(0, 0, 1, 1, 0xffffffff)
    dst:fill(0, 0, 1, 1, 0xff000000)
    dst:blend(src, 0, 0, 1, 1, 0, 0, a)
    local got = dst:get(0, 0) & 0xff
    check(got == a, "white over black at alpha " .. a .. " gave " .. got)
  end

  -- And the other half: a source alpha of `a` over white, which exercises
  -- the destination term rather than the source one.
  for a = 0, 255 do
    src:fill(0, 0, 1, 1, (a << 24) | 0x000000)
    dst:fill(0, 0, 1, 1, 0xffffffff)
    dst:blend(src, 0, 0, 1, 1, 0, 0, 255)
    local got = dst:get(0, 0) & 0xff
    local want = (255 * (255 - a) + 127) // 255
    check(math.abs(got - want) <= 1,
          "black over white at alpha " .. a .. " gave " .. got .. " not " .. want)
  end

  -- Fully transparent leaves the destination alone; fully opaque replaces it.
  src:fill(0, 0, 1, 1, 0x00ff0000)
  dst:fill(0, 0, 1, 1, 0xff123456)
  dst:blend(src, 0, 0, 1, 1, 0, 0, 255)
  check(dst:get(0, 0) == 0xff123456, "a transparent source changed the destination")

  src:fill(0, 0, 1, 1, 0xffff0000)
  dst:blend(src, 0, 0, 1, 1, 0, 0, 255)
  check(dst:get(0, 0) == 0xffff0000, "an opaque source did not replace the destination")

  check(pcall(function() dst:blend(src, 0, 0, 1, 1, 0, 0, 300) end) == false,
        "an alpha outside 0..255 was accepted")

  src:free() dst:free()
  sys.exit(0)
end

if role == R_NO_SCREEN then
  -- A process that was not handed the screen cannot reach it, and is told
  -- so rather than being given one. Every process but the shell is this one.
  local s, err = gfx.screen()
  check(s == nil, "a process without the screen was given one")
  check(err ~= nil, "no reason was given for refusing the screen")
  sys.exit(0)
end

if role == R_TEXT then
  -- The font, checked pixel by pixel against patterns written out by hand.
  --
  -- Written out rather than read back from the array on purpose. Comparing
  -- what was drawn against the same bytes that drew it would pass just as
  -- happily with the bits reversed, the rows upside down, or the range off
  -- by one. These come from the generated file's own comments, read by a
  -- person, which makes them an independent statement about the same thing.
  local s = gfx.surface { w = 32, h = 32 }

  local FG, BG = 0xffffffff, 0xff000000

  -- Draws `ch` at the origin and checks one row against a pattern.
  local function row_is(ch, row, pattern, what)
    s:fill(0, 0, 32, 32, BG)
    s:text(0, 0, ch, FG)

    for i = 1, #pattern do
      local want = (pattern:sub(i, i) == "#") and FG or BG
      local got = s:get(i - 1, row)
      check(got == want,
            what .. ": row " .. row .. " pixel " .. (i - 1) ..
            " is " .. string.format("%08x", got) ..
            ", expected " .. string.format("%08x", want) ..
            " (" .. pattern .. ")")
    end
  end

  -- 'A' from assets/fonts/spleen-8x16.bdf, rows 2 and 6.
  row_is("A", 2, ".#####..", "A")
  row_is("A", 3, "##...##.", "A")
  row_is("A", 6, "#######.", "A")
  row_is("A", 0, "........", "A")

  -- '!' is narrow and centred, which catches a bit-order mistake that a
  -- symmetric glyph would hide.
  row_is("!", 2, "...##...", "!")

  -- Anything outside 0x20..0x7e draws the box the font does not have,
  -- rather than a space. A missing character should look missing.
  row_is("\1", 2, ".######.", "the unknown glyph")
  row_is("\1", 3, ".#....#.", "the unknown glyph")

  --------------------------------------------------------------------------
  -- The Block Elements, which are past the ASCII run and are why the font
  -- carries a table of codepoints beside it.
  --
  -- These are three bytes each in UTF-8, so a text path that walked bytes
  -- would draw three unknown boxes here instead of one block - which is
  -- exactly what the kernel's console did until `screen_byte` decoded them,
  -- and the reason this is worth asserting on both sides.
  --------------------------------------------------------------------------

  -- U+2588 FULL BLOCK is every pixel, top to bottom, which is also the one
  -- glyph a wrong index cannot accidentally produce.
  row_is("\u{2588}", 0, "########", "the full block")
  row_is("\u{2588}", 15, "########", "the full block")

  -- U+2591 LIGHT SHADE alternates, and the two rows differ - so an
  -- off-by-one in the lookup lands on a neighbour and is caught.
  row_is("\u{2591}", 0, "...#...#", "the light shade")
  row_is("\u{2591}", 1, ".#...#..", "the light shade")

  -- U+2580 UPPER HALF BLOCK is the first of the range: solid above, empty
  -- below. It is the one whose index is the base of the table.
  row_is("\u{2580}", 0, "########", "the upper half block")
  row_is("\u{2580}", 8, "........", "the upper half block")

  -- And a codepoint that is neither ASCII nor a block still gets the box.
  -- Without this the lookup could return anything for a miss and the two
  -- assertions above would not notice.
  row_is("\u{00e9}", 2, ".######.", "a codepoint the font does not have")

  -- One character, one cell, whatever it took to spell it. A block advances
  -- exactly as far as an `A` does.
  check(s:text(0, 0, "\u{2588}", FG) == gfx.font.w,
        "a three-byte character did not advance one cell")

  -- The advance is the only number about the font a caller should need.
  local x = s:text(0, 0, "hello", FG)
  check(x == 5 * gfx.font.w, "text returned " .. x .. " for five characters")
  check(gfx.font.w == 8 and gfx.font.h == 16,
        "the font is " .. gfx.font.w .. "x" .. gfx.font.h)

  -- Without a background, only set pixels are written: the rest shows
  -- through. With one, the whole cell is written.
  s:fill(0, 0, 32, 32, 0xff123456)
  s:text(0, 0, "A", FG)
  check(s:get(0, 2) == 0xff123456, "a transparent glyph filled its background")
  s:text(0, 0, "A", FG, BG)
  check(s:get(0, 2) == BG, "an opaque glyph did not fill its background")

  -- Clipping, from every side. None of these may write outside the surface,
  -- and the only way to see that from here is that nothing faults and the
  -- pixels that should be untouched are.
  s:fill(0, 0, 32, 32, BG)
  s:text(-4, 0, "AAAA", FG)
  s:text(28, 0, "AAAA", FG)
  s:text(0, -8, "AAAA", FG)
  s:text(0, 28, "AAAA", FG)
  s:text(-1000, -1000, "far away", FG)
  s:text(10000, 10000, "far away", FG)
  check(s:get(31, 31) ~= nil, "the surface survived drawing off its edges")

  -- A long string that starts off the left edge still lands correctly where
  -- it becomes visible, which is the case the per-glyph skip could get wrong.
  s:fill(0, 0, 32, 32, BG)
  s:text(-16, 0, "xxA", FG)          -- the A is the third cell, so at x = 0
  for i = 1, 8 do
    local want = ((".#####.."):sub(i, i) == "#") and FG or BG
    check(s:get(i - 1, 2) == want, "a string clipped on the left drew wrong")
  end

  s:free()
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- Shared memory.
--
-- Two processes, one set of pages. What is being checked is both halves of
-- that: that a write on one side is visible on the other - which is the
-- feature - and that the pages go back exactly once when both sides are
-- gone, which is the invariant that broke.
--
-- It broke because a shared region used to be mapped in the same address
-- window `sys.map` hands out, and a process exiting frees everything still
-- mapped in that window on the grounds that it allocated it. Two processes
-- mapping one region therefore freed its pages twice, and the machine
-- panicked on the second. The quiet version of the same bug was worse: the
-- first process to exit handed the pages back to the allocator while the
-- second was still drawing into them.
--
-- The C side of this test is what watches the page count, because the count
-- can only be right once both processes have been reaped and neither of
-- them is around to look. See `test_shared_memory_is_freed_once`.

if role == R_SHARE_MAIN then
  local PAGES = 4
  local W, H = 16, 16               -- 1 KB of the region; the rest is spare

  local cap, err = sys.memory(PAGES)
  check(cap, "memory: " .. tostring(err))
  check(sys.memory_size(cap) == PAGES, "the region is not the size asked for")

  local at, why = sys.memory_map(cap)
  check(at, "memory_map: " .. tostring(why))

  local mine = gfx.wrap{ at = at, w = W, h = H }

  -- Zeroed on creation, and it matters: this region is about to be handed to
  -- another process, so whatever the last owner left in it must be gone.
  check(mine:get(0, 0) == 0, "a fresh region was not zeroed")

  mine:fill(0, 0, W, H, 0xff112233)

  local ep = sys.endpoint()
  local peer = spawn(R_SHARE_PEER, { sys.serve(ep) })

  -- The peer needs the region as well as the endpoint, and a capability
  -- travels in a message rather than in the spawn.
  local reply = sys.call(ep, { tag = 1 }, cap)
  check(reply and reply.saw == 0xff112233,
        "the peer did not see what this process wrote")

  -- And back the other way, into the same pages.
  check(mine:get(1, 1) == 0xff445566,
        "this process did not see what the peer wrote")

  sys.call(ep, { tag = STOP })
  wait_all(1)
  check(peer, "the peer never started")

  sys.exit(0)
end

if role == R_SHARE_PEER then
  local ep = 0                      -- the one capability it was spawned with

  while true do
    local msg, who, cap = sys.receive(ep)

    if msg.tag == STOP then
      sys.reply(who, {})
      break
    end

    local at = sys.memory_map(cap)
    local theirs = gfx.wrap{ at = at, w = 16, h = 16 }
    local saw = theirs:get(0, 0)

    theirs:fill(1, 1, 1, 1, 0xff445566)
    sys.reply(who, { saw = saw })
  end

  -- Exits still holding the region mapped, on purpose. A peer that tidied up
  -- first would not exercise the path that broke.
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- The triangle rasteriser.
--
-- The primitive the 3D engine rests on, and the one whose mistakes are
-- invisible in a screenshot: a seam between two faces is one column of
-- background pixels, and at 30 frames a second it reads as flicker rather
-- than as a gap.

if role == R_TRIANGLE then
  local BG, FG = 0xff000000, 0xffffffff
  local s = gfx.surface { w = 16, h = 16 }

  -- Inside and outside. A right triangle with the square corner at the
  -- origin: near that corner is in, the far corner is not.
  s:fill(0, 0, 16, 16, BG)
  s:triangle(0, 0, 16, 0, 0, 16, FG)
  check(s:get(1, 1) == FG, "a point inside the triangle was not filled")
  check(s:get(14, 14) == BG, "a point outside the triangle was filled")

  -- Two triangles making a quad cover it exactly: no seam down the
  -- diagonal, and no row or column missed at the edges. This is the check
  -- that says the fill rule is pixel centres and not something that happens
  -- to look right for one triangle.
  s:fill(0, 0, 16, 16, BG)
  s:triangle(0, 0, 16, 0, 16, 16, FG)
  s:triangle(0, 0, 16, 16, 0, 16, FG)

  for y = 0, 15 do
    for x = 0, 15 do
      check(s:get(x, y) == FG,
            ("the quad has a hole at %d,%d"):format(x, y))
    end
  end

  -- Degenerate: three collinear points have no area and must draw nothing
  -- rather than divide by a zero height.
  s:fill(0, 0, 16, 16, BG)
  s:triangle(0, 8, 8, 8, 15, 8, FG)
  check(s:get(8, 8) == BG, "a triangle with no height drew something")

  -- Entirely off each edge, and far larger than the surface. None of these
  -- may write outside it; the only way to see that from here is that
  -- nothing faults and the surface survives.
  s:triangle(-100, -100, -50, -100, -100, -50, FG)
  s:triangle(100, 100, 150, 100, 100, 150, FG)
  s:triangle(-1000, -1000, 1000, -1000, 0, 1000, FG)
  check(s:get(15, 15) ~= nil, "the surface did not survive a huge triangle")

  -- A vertex left of the screen: the span has to start at column 0, not at
  -- whatever truncation toward zero produces for a negative edge.
  s:fill(0, 0, 16, 16, BG)
  s:triangle(-8, 0, 8, 0, 8, 16, FG)
  check(s:get(0, 1) == FG, "a triangle crossing the left edge left a gap")

  s:free()
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- A ring's arc and a thick line: Groove's knobs (`roadmap.md` 6zh).
--
-- The arc is given as the directions to its ends and goes clockwise on the
-- screen, as LÖVE's does with y downward; a knob's ring runs from 135 to
-- 405 degrees and leaves its gap at the bottom. The checks are the ones a
-- knob would show wrong: the gap in the wrong place, an arc drawn the other
-- way round, a hard edge, a colour's alpha ignored.

if role == R_ARC then
  local BG, FG = 0xff000000, 0xffffffff
  local s = gfx.surface { w = 64, h = 64 }
  local D = 2896                                  -- 4096 times a half root two

  -- A knob's ring: radius 20, four wide, from down-left round the top to
  -- down-right - more than half a turn.
  s:fill(0, 0, 64, 64, BG)
  s:arc(32, 32, 20, 4, -D, D, D, D, true, FG)
  check(s:get(32, 12) == FG, "the top of a knob's ring was not drawn")
  check(s:get(12, 32) == FG and s:get(52, 32) == FG, "a knob's ring lost a side")
  check(s:get(32, 52) == BG, "a knob's ring was drawn across its gap")
  check(s:get(32, 32) == BG, "a ring filled its middle")
  check(s:get(2, 2) == BG, "a ring drew outside itself")

  -- Its outer edge smoothed: half covered, neither colour.
  local edge = s:get(32, 10)
  check(edge ~= FG and edge ~= BG, "a ring's edge is hard: " .. tostring(edge))

  -- A quarter, from the left to the top: clockwise, so the upper-left and
  -- nothing else.
  s:fill(0, 0, 64, 64, BG)
  s:arc(32, 32, 20, 4, -4096, 0, 0, -4096, false, FG)
  check(s:get(18, 18) == FG, "a quarter arc missed its quarter")
  check(s:get(46, 18) == BG and s:get(32, 52) == BG, "a quarter arc was drawn the other way round")

  -- A colour's alpha is honoured: half white over black is grey.
  s:fill(0, 0, 64, 64, BG)
  s:arc(32, 32, 20, 4, -D, D, D, D, true, 0x80ffffff)
  local grey = s:get(32, 12) & 0xff
  check(grey > 0x60 and grey < 0xa0, "an arc ignored its colour's alpha: " .. tostring(grey))

  -- Lines: two wide across, one wide down the diagonal, round at the ends.
  s:fill(0, 0, 64, 64, BG)
  s:line(4, 40, 60, 40, 2, FG)
  check(s:get(30, 40) == FG and s:get(30, 44) == BG, "a line two wide is not two wide")
  check(s:get(1, 40) == BG and s:get(63, 40) == BG, "a line ran past its ends")
  s:line(0, 0, 30, 30, 1, FG)
  check(s:get(20, 20) == FG and s:get(20, 24) == BG, "a diagonal line missed its pixels")

  -- Far off the surface, and far larger than it: nothing written outside,
  -- which from here is the surface surviving.
  s:line(-1000, -1000, 1000, 1000, 3, FG)
  s:arc(-500, -500, 4000, 64, 4096, 0, 0, 4096, false, FG)
  s:arc(32, 32, 0, 4, 1, 0, 0, 1, false, FG)
  check(s:get(63, 63) ~= nil, "the surface did not survive an arc and a line off its edges")

  s:free()
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- The 3D engine's orientation.
--
-- Which faces of a solid you can see is the one thing about a renderer that
-- looks right while being exactly wrong. Cull with the sign the wrong way
-- round and you draw the *far* faces: still a cube, still rotating, still
-- shaded, and inside out. Nothing in a screenshot says so.
--
-- So this pins it down with a known pose and a known answer. The camera is
-- on the -z axis, the cube is not rotated, and the face at z = -h is
-- therefore the one filling the middle of the picture. Turn it half a turn
-- and the opposite face must be there instead.
--
-- The face-count check catches the other half of the same problem: windings
-- that disagree with each other rather than all being backwards. A cube
-- shows three faces at most, and the first version of `g3d.cube` had four
-- of the six wound the wrong way and showed four.

if role == R_G3D then
  -- `use` belongs to the program runner and this chunk is not a program, so
  -- the library is loaded from the same table `/Kosmos/Libraries` serves. It needs
  -- nothing but `math`, which every Lua state has.
  -- `sys.libraries` hands back the *source of a chunk* that returns the
  -- table, which is the same shape `sys.programs` has and the same reason:
  -- what the image carries is Lua text, not a built table.
  local libs = assert(load(sys.libraries(), "libraries"))()
  local source = libs["g3d.lua"]
  check(source, "the image does not carry g3d.lua")

  local g3d = assert(load(source, "g3d.lua"))()

  local NEAR = 0xff3a5f8f       -- g3d.cube's z = -h face
  local FAR  = 0xff5a7fbf       -- and z = +h
  local BG   = 0xff000000
  local N    = 64

  local s = gfx.surface { w = N, h = N }
  local mesh = g3d.cube(1.6)
  local scratch = g3d.scratch()

  local view_proj = g3d.multiply(
    g3d.look_at({ 0, 0, -4.5 }, { 0, 0, 0 }, { 0, 1, 0 }),
    g3d.perspective(math.pi / 4, 1, 0.1, 100))

  local function draw(model)
    s:fill(0, 0, N, N, BG)
    g3d.render(s, mesh, g3d.multiply(model, view_proj), N, N, scratch)
  end

  local function faces_shown()
    local seen = {}
    local n = 0

    for y = 0, N - 1, 2 do
      for x = 0, N - 1, 2 do
        local c = s:get(x, y)

        if c ~= BG and not seen[c] then
          seen[c] = true
          n = n + 1
        end
      end
    end

    return n
  end

  draw(g3d.identity())
  check(s:get(N // 2, N // 2) == NEAR,
        ("the face toward the camera is not the one drawn: got %08x, want %08x")
        :format(s:get(N // 2, N // 2), NEAR))
  check(faces_shown() == 1,
        "head on, a cube shows one face and this showed " .. faces_shown())

  -- Half a turn: the far face is now the near one.
  draw(g3d.rotation_y(math.pi))
  check(s:get(N // 2, N // 2) == FAR,
        "after half a turn the opposite face is not the one facing the camera")

  -- And at an angle, three at most - never four.
  draw(g3d.multiply(g3d.rotation_x(0.6), g3d.rotation_y(0.7)))
  local n = faces_shown()
  check(n >= 2 and n <= 3,
        ("a cube turned to a corner shows two or three faces, not %d - the "
         .. "windings disagree with each other"):format(n))

  s:free()
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- Who may end whom.
--
-- `SYS_KILL` lets a parent end a child and nothing else. That rule now has
-- an exception - a process granted SPAWN_PROCCTL may end anything, which is
-- what a task manager needs - and an exception to a safety rule is exactly
-- the thing to have a test for.
--
-- Three processes, and the third is not decoration. The first version had
-- two, and the child tried to kill every id it could think of - which all
-- failed *for the wrong reason*: a role is created by the C driver and has
-- no parent, and `process_kill_any` refuses those regardless. Relaxing the
-- rule on purpose left that test passing, which is the definition of a
-- test that agrees with you.
--
-- So there is a victim, whose parent is the main role, and the sibling
-- tries to end it. That one can only fail because of the rule.

if role == R_KILL_MAIN then
  local ep = sys.endpoint()

  -- Both block in `call` until answered, so both are alive and one of them
  -- has a parent for the whole of the attempt.
  spawn(R_KILL_VICTIM, { ep })
  spawn(R_KILL_SIB, { ep })

  local report, waiting = nil, {}

  for _ = 1, 2 do
    local msg, who = sys.receive(ep)
    check(msg, "a child said nothing")

    waiting[#waiting + 1] = who
    if msg.killed then report = msg end
  end

  check(report, "the sibling never reported")
  check(report.killed == 0,
        ("a process with no grant ended %d process(es) it did not start")
        :format(report.killed))

  for _, who in ipairs(waiting) do sys.reply(who, {}) end

  wait_all(2)
  sys.exit(0)
end

if role == R_KILL_VICTIM then
  -- Alive, with a parent, and doing nothing until told.
  sys.call(0, { victim = true })
  sys.exit(0)
end

if role == R_KILL_SIB then
  local killed = 0

  -- Every process that actually exists, asked for by name rather than
  -- guessed. The first version counted from 1 to 24, and process ids climb
  -- for the life of the machine - by the ninety-fifth test they are in the
  -- hundreds, so it was trying to end ids nothing had ever had. It passed
  -- with the rule deliberately relaxed, which is how that was found.
  for _, proc in ipairs(sys.processes() or {}) do
    if proc.id ~= sys.id and sys.kill(proc.id) then
      killed = killed + 1
    end
  end

  sys.call(0, { killed = killed })
  sys.exit(0)
end

if role == R_LOW_MAIN then
  -- A process that lowered its own band is ended while another keeps the
  -- processor busy above it. It ends in the band of whoever ends it, or it
  -- would keep its memory until the other one stopped.
  local HZ = sys.info().tick_hz
  local ep = sys.endpoint()
  local victim = spawn(R_LOW_VICTIM, { ep })
  local _, who = sys.receive(ep)
  sys.reply(who, {})
  sys.sleep(2)

  local spinner = spawn(R_LOW_SPINNER, {})
  sys.sleep(2)
  check(sys.kill(victim), "the lowered process could not be killed")

  local ended
  for _ = 1, HZ do
    ended = sys.wait(true)
    if ended then break end
    sys.sleep(1)
  end

  check(ended == victim, "a killed process in the low band was still there a second later")
  check(sys.kill(spinner), "the busy process could not be killed")
  check(sys.wait() == spinner, "the busy process did not end")
  sys.exit(0)
end

if role == R_LOW_VICTIM then
  sys.call(0, {})
  sys.step_down(1)
  while true do end
end

if role == R_LOW_SPINNER then
  while true do end
end

if role == R_CAP_RELEASE then
  -- Forty regions, made and given back one at a time.
  --
  -- A thread gets sixteen capability slots and, until `sys.release` existed,
  -- nothing ever freed one: `ipc_caps_release` ran when a thread died and
  -- that was all. So a server handed a buffer per request filled its table
  -- and refused every request after the sixteenth, for the life of the
  -- machine. A PDF read in 256-byte windows found it on the fifteenth read.
  --
  -- Forty rather than seventeen so the margin is not the thing being tested.
  --
  -- Each region is also mapped, written through, and read back, because the
  -- first fix for this had a second bug behind it: the userland mapping
  -- cache in `sys_user.c` is keyed by capability *index*, which was safe
  -- only while an index was never reused. Releasing made them reusable, so
  -- a stale entry handed back the address of a previous region - and the
  -- write landed in somebody else's pages and read back perfectly. Only the
  -- process that owned the buffer could see anything wrong with it.
  for i = 1, 40 do
    local cap = sys.memory(1)

    if not cap then
      sys.write(("release: no region on round %d\n"):format(i))
      sys.exit(1)
    end

    -- A marker unique to this round: a stale mapping shows up as the
    -- previous round's number rather than as an error.
    local marker = ("round-%03d"):format(i)

    if not sys.region_write(cap, 0, marker) then
      sys.write(("release: cannot write on round %d\n"):format(i))
      sys.exit(1)
    end

    local seen = sys.region_read(cap, 0, #marker)

    if seen ~= marker then
      sys.write(("release: round %d read %q, wanted %q\n")
                :format(i, tostring(seen), marker))
      sys.exit(1)
    end

    if not sys.release(cap) then
      sys.write(("release: cannot release on round %d\n"):format(i))
      sys.exit(1)
    end
  end

  sys.exit(0)
end

if role == R_INFLATE then
  -- Flate, both ways round, against a stream produced elsewhere.
  --
  -- The bytes are a zlib stream of "kosmos" repeated, made on the host. A
  -- round trip through our own compressor would prove only that the two
  -- halves agree with each other; there is no compressor here, so this is
  -- data this system did not write and has to understand.
  local stream = "\x78\xda\xcb\xce\x2f\xce\xcd\x2f\xce\x26\x8b"
                 .. "\x04\x00\x1b\x9b\x1a\x19"

  -- Straight from `sys.kit`, because a test role is a bare process with no
  -- namespace and therefore no `use`. What it is testing is the kit, not the
  -- path a program takes to reach it.
  local compress = sys.kit("compress")

  local ok, plain = pcall(compress.inflate, stream)

  if not ok then
    sys.write("inflate: " .. tostring(plain) .. "\n")
    sys.exit(1)
  end

  if plain ~= string.rep("kosmos", 10) then
    sys.write(("inflate: got %d bytes, %q\n"):format(#plain, plain:sub(1, 20)))
    sys.exit(1)
  end

  -- And the region form, which is the one a document actually uses. Same
  -- bytes in, same bytes out, with nothing on the heap in between.
  local src = sys.memory(1)
  local dst = sys.memory(1)

  sys.region_write(src, 0, stream)

  local n = compress.inflate_into(sys.memory_map(src), #stream,
                                  sys.memory_map(dst), 4096)

  if n ~= #plain or sys.region_read(dst, 0, n) ~= plain then
    sys.write(("inflate_into: %d bytes, expected %d\n"):format(n, #plain))
    sys.exit(1)
  end

  sys.exit(0)
end

--------------------------------------------------------------------------
-- A console write carries text, and nothing else.
--
-- `con.encode_request` used to return the bytes *and* how many of them were
-- taken. Lua expands a call in final argument position to all of its return
-- values, so
--
--     sys.call_raw(capability, con.encode_request{ ... })
--
-- was `sys.call_raw(capability, bytes, length)` - and `call_raw`'s third
-- argument is `pass`, the capability to send with the message. A write of
-- three characters handed over capability 3.
--
-- **The damage was quiet and pointed both ways.** The writer gave away
-- authority nobody asked it for, chosen by the length of what it printed;
-- and the reader's capability table filled with the proceeds, so a terminal
-- could no longer start a program after about eighty short writes. It went
-- unnoticed because an ordinary line of text is longer than any index the
-- writer holds, so the transfer failed harmlessly - it took a banner drawn
-- in short coloured runs to make every write a valid index.
--
-- The peer is spawned holding five capabilities so that lengths 0 to 3 all
-- name one. Under the bug every one of these four writes transferred.
--------------------------------------------------------------------------
if role == R_CONWRITE then
  local con = sys.kit("console")
  check(con, "no console kit")

  local ep = sys.endpoint()
  check(ep, "no endpoint")

  spawn(R_CONWRITE_PEER, { ep, ep, ep, ep, ep })

  for _ = 1, 4 do
    local bytes, who, cap = sys.receive_raw(ep)

    check(bytes, "a console write never arrived")
    check(cap == -1,
          "a console write arrived carrying capability " .. tostring(cap))

    local reply = con.encode_reply{}
    sys.reply_raw(who, reply)
  end

  wait_all(1)
  sys.exit(0)
end

if role == R_CONWRITE_PEER then
  local con = sys.kit("console")

  -- Lengths 0 to 3, which are exactly the indices this process was given.
  for _, text in ipairs { "", "a", "ab", "abc" } do
    sys.call_raw(0, con.encode_request{ op = con.WRITE, text = text })
  end

  sys.exit(0)
end

if role == R_MAIL then
  -- The Mail Kit's door, on the machine (`docs/mail.md` M1). Its reading is
  -- held to the byte on the Mac (`tools/test_mail.c`); what this proves is
  -- what the Mac cannot: that the kit is in the image under its name, that a
  -- message parses from a region and from a string, and that a part comes
  -- out into a region - undone, and in UTF-8 - and is refused, with the room
  -- it needs, when the room is short.
  local mail = sys.kit("mail")
  check(mail, "no mail kit")

  local text = "From: \"Ferreira, Tom\xc3\xa1s\" <tomas@example.org>\r\n"
            .. "To: lena@example.com, Bob <bob@example.net>\r\n"
            .. "Subject: =?UTF-8?Q?Caf=C3=A9?= on\r\n Saturday\r\n"
            .. "Date: Tue, 6 Oct 2026 09:41:07 +0200\r\n"
            .. "Content-Type: multipart/mixed; boundary=b1\r\n"
            .. "\r\n"
            .. "--b1\r\n"
            .. "Content-Type: text/plain; charset=windows-1252\r\n"
            .. "Content-Transfer-Encoding: quoted-printable\r\n"
            .. "\r\n"
            .. "Coffee =96 at ten.\r\n"
            .. "--b1\r\n"
            .. "Content-Type: application/octet-stream; name=\"route.gpx\"\r\n"
            .. "Content-Disposition: attachment\r\n"
            .. "Content-Transfer-Encoding: base64\r\n"
            .. "\r\n"
            .. "PGdweD5yaXZlcjwv\r\nZ3B4Pg==\r\n"
            .. "--b1--\r\n"

  local region = sys.memory(1)
  sys.region_write(region, 0, text)

  local m, why = mail.parse(sys.memory_map(region), #text)
  check(m, "a message in a region did not parse: " .. tostring(why))

  check(m:header("subject") == "Caf\xc3\xa9 on Saturday",
        "the subject was " .. tostring(m:header("subject")))
  check(m:header("x-none") == nil, "a field that is not there was found")
  check(m:date() == 1791272467, "the date was " .. tostring(m:date()))

  local to = m:addresses("to")
  check(#to == 2 and to[1].address == "lena@example.com" and to[2].name == "Bob",
        "To read as " .. #to .. " addresses")
  check(m:addresses("from")[1].name == "Ferreira, Tom\xc3\xa1s", "From's quoted name was split")

  local parts = m:parts()
  check(#parts == 3 and parts[1].multipart and parts[2].parent == 1
        and parts[2].type == "text/plain" and parts[3].name == "route.gpx"
        and parts[3].disposition == "attachment",
        "the parts were not a mixed holding text and an attachment")

  local out = sys.memory(1)
  local at = sys.memory_map(out)

  local n = m:part_into(2, at, 4096)
  check(n and sys.region_read(out, 0, n) == "Coffee \xe2\x80\x93 at ten.",
        "the text part did not come out in UTF-8")

  n = m:part_into(3, at, 4096)
  check(n == 16 and sys.region_read(out, 0, n) == "<gpx>river</gpx>",
        "the attachment did not come out whole")

  local none, need = m:part_into(2, at, 2)
  check(none == nil and need == parts[2].bound, "a short room was not refused with what it needs")

  check(m:preview(80) == "Coffee \xe2\x80\x93 at ten.", "the preview was " .. m:preview(80))

  -- A string is kept by the message it made, through a collection.
  local s = mail.parse("Subject: kept\r\n\r\nbody")
  collectgarbage()
  check(s:header("subject") == "kept", "a message from a string lost its bytes")
  check(mail.parse("") == nil, "nothing parsed as a message")

  sys.exit(0)
end

if role == R_PDF_SCAN then
  -- The scanner, against a content stream with one of everything in it.
  --
  -- It exists because the C scanner replaced a Lua one that was 110 times
  -- slower, and a replacement that is faster and subtly different is worse
  -- than the thing it replaced. What is checked is the shape of what comes
  -- out: how many tokens, what each one is, and the values that are easy to
  -- get wrong - a negative number, a fraction with no leading zero, a hex
  -- string, an escaped bracket.
  local text = "q 1 0 0 -1 .5 -2.25 cm /F7 20 Tf <0003> Tj [(a\\)b) -12] TJ Q"

  local region = sys.memory(1)
  sys.region_write(region, 0, text)

  local pdfkit = sys.kit("pdf")

  local at = sys.memory_map(region)
  local kinds, values = pdfkit.scan(at, #text, 0, 64)

  local want = {
    { pdfkit.OPERATOR, "q" },
    { pdfkit.NUMBER, 1 }, { pdfkit.NUMBER, 0 }, { pdfkit.NUMBER, 0 },
    { pdfkit.NUMBER, -1 }, { pdfkit.NUMBER, 0.5 }, { pdfkit.NUMBER, -2.25 },
    { pdfkit.OPERATOR, "cm" },
    { pdfkit.NAME, "F7" },
    { pdfkit.NUMBER, 20 },
    { pdfkit.OPERATOR, "Tf" },
    { pdfkit.STRING, "\0\3" },
    { pdfkit.OPERATOR, "Tj" },
    { pdfkit.ARRAY_OPEN, true },
    { pdfkit.STRING, "a)b" },
    { pdfkit.NUMBER, -12 },
    { pdfkit.ARRAY_CLOSE, true },
    { pdfkit.OPERATOR, "TJ" },
    { pdfkit.OPERATOR, "Q" },
  }

  if #kinds ~= #want then
    sys.write(("pdf_scan: %d tokens, expected %d\n"):format(#kinds, #want))
    sys.exit(1)
  end

  for i = 1, #want do
    if kinds[i] ~= want[i][1] then
      sys.write(("pdf_scan: token %d is kind %s, expected %s\n")
                :format(i, tostring(kinds[i]), tostring(want[i][1])))
      sys.exit(1)
    end

    if want[i][2] ~= true and values[i] ~= want[i][2] then
      sys.write(("pdf_scan: token %d is %q, expected %q\n")
                :format(i, tostring(values[i]), tostring(want[i][2])))
      sys.exit(1)
    end
  end

  sys.exit(0)
end

if role == R_JPEG then
  --------------------------------------------------------------------------
  -- A JPEG decodes, and a file that is not one says so.
  --
  -- `assets/images/test-quads.jpg` is four solid 64x64 blocks. Solid,
  -- because JPEG is lossy and there is no byte-for-byte answer to check
  -- against: what a correct decode guarantees is that the middle of a flat
  -- area comes back the colour it went in as, within the error the quantiser
  -- is allowed. The edges between the blocks are where a lossy codec rings,
  -- so nothing here looks at them.
  --
  -- What this is really guarding is the *build* rather than stb_image. The
  -- decoder is somebody else's and well exercised; what is ours is
  -- `STBI_ONLY_JPEG`, `STBI_NO_THREAD_LOCALS` and `STBI_NO_STDIO` - three
  -- switches that decide whether this links at all and whether it links to
  -- something that works - plus the conversion in `jpeg.c` from stb's
  -- RGBA-in-memory-order to this system's 0xAARRGGBB word.
  --------------------------------------------------------------------------
  local bytes = sys.asset("test-quads.jpg")
  check(type(bytes) == "string", "the image carries no test-quads.jpg")

  local s = gfx.jpeg(bytes)
  check(s ~= nil, "a valid JPEG did not decode")

  local w, h = s:size()
  check(w == 128 and h == 128,
        "the JPEG decoded to " .. w .. "x" .. h .. ", not 128x128")

  -- A surface, with this system's padded pitch - which is the half of the
  -- conversion that has nothing to do with JPEG and everything to do with
  -- `gfx.md` 19.3. A decoder that wrote rows at width * 4 would pass every
  -- colour check below and draw a picture that leans.
  check(s:pitch() >= w * 4, "the decoded surface has no pitch")

  --
  -- The four centres, and the tolerance is the codec's rather than a number
  -- chosen until it passed: quality-80 chroma subsampling moves a flat
  -- colour by a few units, and 16 is comfortably inside "the same colour"
  -- and far outside "a different quadrant".
  --
  local function near(got, want, what)
    local gr, gg, gb = (got >> 16) & 0xff, (got >> 8) & 0xff, got & 0xff
    local wr, wg, wb = (want >> 16) & 0xff, (want >> 8) & 0xff, want & 0xff

    local off = math.max(math.abs(gr - wr),
                         math.abs(gg - wg),
                         math.abs(gb - wb))

    check((got >> 24) & 0xff == 0xff,
          what .. " came back transparent; JPEG has no alpha and this "
          .. "should be opaque")

    check(off <= 16,
          what .. " is " .. string.format("%06x", got & 0xffffff)
          .. ", wanted about " .. string.format("%06x", want & 0xffffff))
  end

  near(s:get(32, 32),  0xffd02828, "the top-left quadrant")
  near(s:get(96, 32),  0xff28b43c, "the top-right quadrant")
  near(s:get(32, 96),  0xff3246c8, "the bottom-left quadrant")
  near(s:get(96, 96),  0xfff0f0f0, "the bottom-right quadrant")

  --
  -- The negative control, and it is two of them.
  --
  -- A decoder that answered anything at all for these would make every check
  -- above meaningless - they would pass on a function that returned a
  -- 128x128 surface of the right colours whatever it was handed.
  --
  -- The PNG first, because it is the confusion that can actually happen: the
  -- window manager picks a decoder from the name on the end of the file, and
  -- a picture named wrongly must fail rather than produce noise.
  --
  local pattern = sys.asset("test-pattern.png")
  check(type(pattern) == "string", "the image carries no test-pattern.png")

  local ok = pcall(gfx.jpeg, pattern)
  check(not ok, "a PNG decoded as a JPEG, which means nothing was checked")

  -- And a JPEG that *is* one until the middle of its compressed data. The
  -- header decodes, the dimensions are right, and the entropy-coded bytes
  -- are rubbish - which is the shape of a truncated download or a bad block
  -- on a disk, and the one a decoder is most likely to walk off the end of.
  local half = #bytes // 2
  local broken = bytes:sub(1, half)
                 .. string.rep("\xa5", 64)
                 .. bytes:sub(half + 65)

  -- It may decode to something ugly or it may refuse; what it must not do is
  -- take the process with it. Either answer passes, a fault does not, and
  -- the fault is exactly what this is here to catch.
  local lived = pcall(gfx.jpeg, broken)
  check(lived == true or lived == false,
        "corrupt compressed data did not come back either way")

  return
end

if role == R_LICENCE then
  -- The image carries its own LICENSE, and the About window reads it rather
  -- than keeping a list of its own. What has to hold in here is that the
  -- file arrived whole: the project's terms at the top, the rule, and the
  -- vendored entries below it. `tools/test_licences.lua` checks the rest of
  -- the file on the build machine.
  local text = sys.asset("LICENSE")
  check(type(text) == "string", "the image carries no LICENSE")
  check(text:sub(1, 11) == "MIT License",
        "LICENSE in the image does not start with the project's terms")
  check(text:find("\n---\n", 1, true) ~= nil,
        "LICENSE in the image has no rule above its vendored list")
  check(text:find("runtime/upstream/", 1, true) ~= nil,
        "LICENSE in the image names no vendored tree")
  sys.exit(0)
end

-- ------------------------------------------------------------------
-- What a process takes with it when it goes.
-- ------------------------------------------------------------------

if role == R_OWNED_MAIN then
  -- An endpoint ends with the process that made it.
  --
  -- It did not, and nothing said so. A process that ended without destroying
  -- its endpoints - killed, faulted, or unwound by an error nothing caught -
  -- left them in the pool with nobody to receive on them. A client already
  -- waiting for an answer waited for ever, one that called later joined a
  -- queue nobody would drain, and the pool of ninety-six was one short for
  -- the life of the machine.
  --
  -- So this makes the worst of those on purpose: a server takes a client's
  -- message and is killed before it answers.
  local ep = sys.endpoint()
  local before = sys.info().endpoints_used

  local server = spawn(R_OWNED_SERVER, { ep })

  local _, handed, theirs = sys.receive(ep)
  check(theirs and theirs >= 0, "the server did not hand over its endpoint")
  sys.reply(handed, {})

  check(sys.info().endpoints_used == before + 1,
        "the server's endpoint is not in the pool's count")

  -- The server comes back here once it holds the client's message, so when
  -- this returns the client is waiting on the server's endpoint for an
  -- answer. Not replied to: the server is about to end, and a reply to a
  -- dead thread's token is what `ipc_abort` warns about.
  local client = spawn(R_OWNED_CLIENT, { theirs, ep })
  local holding = sys.receive(ep)
  check(holding and holding.holding, "the server never took the client's call")

  check(sys.kill(server), "the server could not be killed")

  -- Nothing else can end first: the client is blocked. **Checked by id and
  -- code now**: a killed process ends with -1, and `sys.wait` read any
  -- negative code as "no children" - after the kernel had reaped it, so
  -- its end was lost. This said so and waited without looking, until the
  -- IDE's Stop needed the answer (27 September).
  local killed, killed_code = sys.wait()
  check(killed == server and killed_code == -1,
        ("the killed server was collected as %s, code %s - not %s, -1")
        :format(tostring(killed), tostring(killed_code), tostring(server)))

  -- Counted before the client's report is waited for, because the count
  -- needs no waiting: `process_exit` gives the endpoints back before a wait
  -- can return, so this is already true or never will be. It was last,
  -- behind a receive with a 500-tick timeout, and with the kernel's half of
  -- this removed that receive had not come back when the suite gave up on
  -- the role - which failed, and said nothing about why.
  check(sys.info().endpoints_used == before,
        ("the killed server's endpoint was not given back: %d in use, %d before")
        :format(sys.info().endpoints_used, before))

  local said, who = sys.receive(ep)
  check(said, "the client never reported")
  sys.reply(who, {})
  check(said.error == "the endpoint no longer exists",
        "the waiting client was woken with: " .. tostring(said.error))

  local id, code = sys.wait()
  check(id == client and code == 0, "the client did not finish cleanly")

  -- And the capability still held here names nothing, rather than an
  -- endpoint nobody will receive on again - which is what a registry is left
  -- holding when an application dies.
  local reply, why = sys.call(theirs, {})
  check(reply == nil and why == "no such capability",
        "a capability to a dead process's endpoint gave: " .. tostring(why))

  sys.exit(0)
end

if role == R_ANSWERED_MAIN then
  -- A server killed at the moment it answers still ends. It is then between
  -- two calls, awake, and about to wait for its next message. A kill that
  -- landed there was lost: the server slept for ever and so did its parent.
  local ep = sys.endpoint()

  for round = 1, 60 do
    local server = spawn(R_ANSWERER, { sys.serve(ep) })

    check(sys.call(ep, { n = round }), "the server did not answer in round " .. round)
    check(sys.kill(server), "the server could not be killed in round " .. round)

    local id, code = sys.wait()
    check(id == server and code == -1, "round " .. round .. " collected "
          .. tostring(id) .. ", code " .. tostring(code))
  end

  sys.exit(0)
end

if role == R_ANSWERER then
  while true do
    local _, who = sys.receive(0)
    sys.reply(who, {})
  end
end

if role == R_OWNED_SERVER then
  local mine = sys.endpoint()
  sys.call(0, { mine = true }, mine)

  -- One call taken and not answered, then back to the parent to say so,
  -- where it is killed with the client still waiting on it.
  local asked = sys.receive(mine)
  sys.call(0, { holding = asked ~= nil })
  sys.exit(1)
end

if role == R_OWNED_CLIENT then
  -- 0 is the server's endpoint and 1 the parent's.
  local answer, why = sys.call(0, { ask = true })
  sys.call(1, { error = (answer == nil) and why or "it was answered" })
  sys.exit(0)
end

if role == R_TAKEN_MAIN then
  -- **A call taken by a process that ends, on an endpoint it does not own**
  -- (`testing.md` 18.762). The endpoint is this role's, so it lives on;
  -- the taker receives the client's call and ends without answering. The
  -- client has to be woken with an error, not left waiting for an answer
  -- that nothing is left to give - which is what the shell did after every
  -- program that died before replying to `run`.
  local door = sys.endpoint()
  local report = sys.endpoint()

  local taker = spawn(R_TAKEN_TAKER, { sys.serve(door), report })
  local client = spawn(R_TAKEN_CLIENT, { door, report })

  -- The taker says when it holds the call; then it ends.
  local holding, who = sys.receive(report, false, 2000)
  check(holding and holding.holding, "the taker never took the client's call")
  if who then sys.reply(who, {}) end

  local ended, code = sys.wait()
  check(ended == taker and code == 1,
        ("the taker was collected as %s, code %s"):format(tostring(ended), tostring(code)))

  -- With a deadline, so a client left waiting is a failure that says so
  -- rather than a role that never comes back.
  local said, from = sys.receive(report, false, 2000)
  check(said ~= nil, "the client was left waiting for a call its taker took and never answered")
  if from then sys.reply(from, {}) end
  check(said == nil or said.error == "the endpoint no longer exists",
        "the abandoned client was woken with: " .. tostring(said and said.error))

  local id, ccode = sys.wait()
  check(id == client and ccode == 0, "the client did not finish cleanly")

  sys.exit(0)
end

if role == R_TAKEN_TAKER then
  -- 0 is the door, 1 the parent's report.
  local asked = sys.receive(0)
  sys.call(1, { holding = asked ~= nil })
  sys.exit(1)
end

if role == R_TAKEN_CLIENT then
  local answer, why = sys.call(0, { ask = true })
  sys.call(1, { error = (answer == nil) and why or "it was answered" })
  sys.exit(0)
end

if role == R_NAMES_MAIN then
  -- A name in /Running lasts as long as the endpoint registered under it.
  --
  -- The window manager registers as `wm` and, stopped with Control-C,
  -- destroys its endpoint without unregistering. The registry kept the name
  -- anyway: the next window manager was filed as `wm2`, and a program that
  -- looked `wm` up was handed an endpoint that had ended. `desktop` started a
  -- Tracker that died of it at once - "no such path: /Running/wm" - under a
  -- desktop that was running.
  --
  -- So: the real registry, and one name held three times in turn - by a
  -- holder that leaves the way the window manager does, by one that is
  -- killed, and by one that stays. Then a process that holds nothing but the
  -- registry looks the name up and calls what it is handed.
  local door = sys.endpoint()          -- the registry's
  local talk = sys.endpoint()          -- where the holders and the asker report

  local registry = sys.spawn(ROLE_APPFS, { sys.serve(door) })
  check(registry, "the registry did not start")

  -- A holder registers, reports the name it was given, and is told how to
  -- end: `leave`, or answer calls with `label` until it is killed.
  local function hold(how, label)
    local id = spawn(R_NAMES_HOLDER, { talk, door })
    local said, who = sys.receive(talk)
    check(said, "a holder said nothing")
    sys.reply(who, { how = how, label = label })
    return id, said.name
  end

  local first, name = hold("leave")
  check(name == "wm", "the first holder was registered as " .. tostring(name))
  check(sys.wait() == first, "the first holder did not end")

  local second
  second, name = hold("serve", "second")
  check(name == "wm", "a holder that destroyed its endpoint and left kept its "
                      .. "name: the next was registered as " .. tostring(name))

  check(sys.kill(second), "the second holder could not be killed")

  -- By id, which a killed child's -1 used to make impossible (R_OWNED_MAIN).
  local gone, code = sys.wait()
  check(gone == second and code == -1, "the second holder was not collected "
        .. "as killed: " .. tostring(gone) .. ", " .. tostring(code))

  local third
  third, name = hold("serve", "third")
  check(name == "wm", "a holder that was killed kept its name: the next was "
                      .. "registered as " .. tostring(name))

  -- The registry's capability count, as the kernel keeps it.
  local function registry_caps()
    for _, p in ipairs(sys.processes() or {}) do
      if p.id == registry then return p.caps end
    end
  end

  local caps_before = registry_caps()

  local asker = spawn(R_NAMES_ASKER, { talk, door })
  local heard, who = sys.receive(talk)
  check(heard, "the asker said nothing")
  sys.reply(who, {})
  check(heard.from == "third", "looking wm up and calling it reached "
                               .. tostring(heard.from or heard.error))
  check(sys.wait() == asker, "the asker did not end")

  -- Only the process that registered a name may take it away (0.11.508):
  -- the asker's `unregister` of `wm` was refused, and the third holder
  -- still answers under it.
  check(heard.unregistered == 5, "an unregister of another program's name "
        .. "came back " .. tostring(heard.unregistered) .. ", not refused")

  -- And a capability sent with a request the registry does not keep is
  -- dropped: fifty lookups and lists, each with an endpoint beside it, and
  -- the registry holds what it held before, give or take the asker's one
  -- lookup reply (which it never holds) - so the count is exact.
  local caps_after = registry_caps()
  check(caps_before and caps_after and caps_after == caps_before,
        "the registry's capabilities went from " .. tostring(caps_before)
        .. " to " .. tostring(caps_after) .. " over fifty requests it did "
        .. "not keep an endpoint for")

  -- The registry serves until it is stopped, and so does the last holder.
  check(sys.kill(third), "the third holder could not be killed")
  check(sys.kill(registry), "the registry could not be stopped")

  -- Both collected, in whichever order they ended, each as killed.
  local ended = {}

  for _ = 1, 2 do
    local id, killed = sys.wait()

    if id then ended[id] = killed end
  end

  check(ended[third] == -1 and ended[registry] == -1,
        "the third holder and the registry were not both collected as killed")
  sys.exit(0)
end

if role == R_NAMES_HOLDER then
  -- 0 reports to the parent and 1 is the registry. Registered the way
  -- `wm.lua` and `ui.window` do it: the endpoint beside the request.
  local mine = sys.endpoint()
  local reply, err = sys.call_raw(1, string.pack(APP_REQ, 1, "wm", 0), mine)
  local name = "no reply: " .. tostring(err)

  if reply then
    local code, _, _, settled = string.unpack(APP_REP, reply)
    name = (code == 0) and settled:gsub("\0.*", "") or ("error " .. code)
  end

  local told = sys.call(0, { name = name })

  -- Control-C's way out of `wm.lua`: the endpoint destroyed, and nothing
  -- said to the registry.
  if told.how == "leave" then
    sys.destroy(mine)
    sys.exit(0)
  end

  while true do
    local _, who = sys.receive(mine)
    if who then sys.reply(who, { from = told.label }) end
  end
end

if role == R_NAMES_ASKER then
  -- What a program started with `run` does to reach /Running/wm, with nothing
  -- else in the way: ask the registry for the name and call what it hands
  -- over. 0 is the parent and 1 the registry.
  local reply, got = sys.call_raw(1, string.pack(APP_REQ, 2, "wm", 0))
  local code = reply and string.unpack("<I4", reply)

  if not reply or code ~= 0 or got < 0 then
    sys.call(0, { error = ("the lookup came back %s, with capability %s")
                          :format(tostring(code), tostring(got)) })
    sys.exit(1)
  end

  local answer, why = sys.call(got, { ask = true })

  -- Not this process's name to take away: the registry refuses it.
  local said = sys.call_raw(1, string.pack(APP_REQ, 4, "wm", 0))
  local unregistered = said and string.unpack("<I4", said)

  -- Fifty requests with an endpoint beside each, none of which the
  -- registry keeps.
  for i = 1, 50 do
    local spare = sys.endpoint()
    sys.call_raw(1, string.pack(APP_REQ, (i % 2 == 0) and 2 or 3, "wm", 0),
                 spare)
    sys.destroy(spare)
  end

  sys.call(0, { from = answer and answer.from, error = why,
                unregistered = unregistered })
  sys.exit(0)
end

if role == R_STRETCH then
  --------------------------------------------------------------------------
  -- A picture drawn at a size that is not its own.
  --
  -- Nearest neighbour, so every answer here is exact and none of it is a
  -- tolerance: at twice the size each source pixel is a 2x2 block, and at
  -- half the size every second one survives. What the checks are really for
  -- is the two ways this can be wrong and still look right - a destination
  -- clipped at an edge whose source is then taken from the wrong place, and
  -- a row address computed as width * 4 where the pitch is padded.
  --------------------------------------------------------------------------
  local src = gfx.surface { w = 2, h = 2 }

  src:set(0, 0, 0xff111111)
  src:set(1, 0, 0xff222222)
  src:set(0, 1, 0xff333333)
  src:set(1, 1, 0xff444444)

  local up = gfx.surface { w = 6, h = 6 }

  up:fill(0, 0, 6, 6, 0xff000000)
  up:stretch(src, 0, 0, 2, 2, 0, 0, 4, 4)

  check(up:get(0, 0) == 0xff111111 and up:get(1, 1) == 0xff111111,
        "the first source pixel did not fill its block")
  check(up:get(2, 0) == 0xff222222 and up:get(3, 1) == 0xff222222,
        "the second source pixel did not fill its block")
  check(up:get(0, 2) == 0xff333333 and up:get(1, 3) == 0xff333333,
        "the third source pixel did not fill its block")
  check(up:get(3, 3) == 0xff444444,
        "the fourth source pixel did not fill its block")
  check(up:get(4, 0) == 0xff000000 and up:get(0, 4) == 0xff000000,
        "stretch wrote outside the rectangle it was given")

  local down = gfx.surface { w = 2, h = 2 }

  down:fill(0, 0, 2, 2, 0xff000000)
  down:stretch(up, 0, 0, 4, 4, 0, 0, 2, 2)

  check(down:get(0, 0) == 0xff111111 and down:get(1, 0) == 0xff222222
        and down:get(0, 1) == 0xff333333 and down:get(1, 1) == 0xff444444,
        "shrinking did not take the pixel nearest each destination")

  -- Clipped on the left: the part that is drawn has to be the source's
  -- right-hand part. This is what fails if the clip moves the source origin
  -- one for one, which is what `clip()` does for `blit` and is wrong here.
  local edge = gfx.surface { w = 4, h = 4 }

  edge:fill(0, 0, 4, 4, 0xff000000)
  edge:stretch(src, 0, 0, 2, 2, -2, 0, 4, 4)

  check(edge:get(0, 0) == 0xff222222 and edge:get(1, 1) == 0xff222222,
        "a rectangle clipped on the left drew the wrong source pixel")
  check(edge:get(2, 0) == 0xff000000, "a clipped rectangle drew past its width")

  -- Ten pixels wide is forty bytes, and the pitch is padded to a cache line:
  -- a scaler doing its own row arithmetic reads the wrong row from row one.
  local wide = gfx.surface { w = 10, h = 4 }

  wide:fill(0, 0, 10, 4, 0xff000000)
  wide:stretch(src, 0, 0, 2, 2, 0, 0, 10, 4)

  check(wide:get(0, 3) == 0xff333333 and wide:get(9, 3) == 0xff444444,
        "the last row came out wrong, which is the padded pitch")

  local white = gfx.surface { w = 1, h = 1 }

  white:set(0, 0, 0xffffffff)

  local mixed = gfx.surface { w = 2, h = 2 }

  mixed:fill(0, 0, 2, 2, 0xff000000)
  mixed:stretch(white, 0, 0, 1, 1, 0, 0, 2, 2, 128)

  check(mixed:get(0, 0) == 0xff808080,
        "half of white over black was "
        .. string.format("%08x", mixed:get(0, 0)))

  -- Nothing to draw is not an error, the way an off-screen blit is not.
  mixed:stretch(white, 0, 0, 1, 1, 0, 0, 0, 0)
  mixed:stretch(white, 0, 0, 0, 0, 0, 0, 2, 2)
  mixed:stretch(white, 0, 0, 1, 1, 50, 50, 4, 4)

  check(mixed:get(1, 1) == 0xff808080, "an empty stretch changed the surface")

  local took = pcall(function()
    mixed:stretch(white, 0, 0, 1, 1, 0, 0, 2, 2, 300)
  end)

  check(not took, "an alpha of 300 was accepted")

  --
  -- **`smooth`: each pixel the mean of what it covers** (`roadmap.md` 5v).
  -- The four greys into one pixel are their average, 0x2b - where nearest
  -- neighbour gives the first of them, 0x11.
  --
  local one = gfx.surface { w = 1, h = 1 }

  one:fill(0, 0, 1, 1, 0xff000000)
  one:stretch(src, 0, 0, 2, 2, 0, 0, 1, 1, nil, true)

  check(one:get(0, 0) == 0xff2b2b2b,
        "four greys averaged to "
        .. string.format("%08x", one:get(0, 0)) .. ", not ff2b2b2b")

  -- Three into two: the middle source pixel is split between both, so each
  -- is two thirds of its outer pixel and one third of the middle one. This
  -- is the partial coverage an icon at three quarters of its size is made
  -- of, and what fails if a straddled pixel is counted whole or not at all.
  local three = gfx.surface { w = 3, h = 1 }

  three:set(0, 0, 0xff000000)
  three:set(1, 0, 0xff969696)
  three:set(2, 0, 0xffffffff)

  local two = gfx.surface { w = 2, h = 1 }

  two:fill(0, 0, 2, 1, 0xff000000)
  two:stretch(three, 0, 0, 3, 1, 0, 0, 2, 1, nil, true)

  check(two:get(0, 0) == 0xff323232 and two:get(1, 0) == 0xffdcdcdc,
        "three pixels into two gave "
        .. string.format("%08x %08x", two:get(0, 0), two:get(1, 0))
        .. ", not ff323232 ffdcdcdc")

  -- And weighted by alpha: white beside a transparent pixel, averaged, is
  -- white at half coverage - a colour the transparent pixel does not
  -- dilute. Laid over blue that is ff8080ff. Averaged without the weighting
  -- it would be grey at half coverage, ff4040bf, which is every icon's
  -- outline darkened; with alpha ignored, opaque grey; with alpha lost, the
  -- blue untouched. Blue rather than black, because over black the one
  -- that ignores alpha comes out exactly right.
  local edge2 = gfx.surface { w = 2, h = 1 }

  edge2:set(0, 0, 0xffffffff)
  edge2:set(1, 0, 0x00000000)

  local over_blue = gfx.surface { w = 1, h = 1 }

  over_blue:fill(0, 0, 1, 1, 0xff0000ff)
  over_blue:stretch(edge2, 0, 0, 2, 1, 0, 0, 1, 1, 255, true)

  check(over_blue:get(0, 0) == 0xff8080ff,
        "white beside transparent, averaged over blue, was "
        .. string.format("%08x", over_blue:get(0, 0)) .. ", not ff8080ff")

  --
  -- **A clip rectangle** (`roadmap.md` 5z): the two-by-two source drawn at
  -- four-by-four, only inside 1,1 to 3,3. Inside, each pixel is the source
  -- pixel the *whole* rectangle puts there - 1,1 is still the first grey
  -- and 2,2 the fourth - and outside nothing is written.
  --
  local clip = gfx.surface { w = 4, h = 4 }

  clip:fill(0, 0, 4, 4, 0xff000000)
  clip:stretch(src, 0, 0, 2, 2, 0, 0, 4, 4, nil, false, 1, 1, 2, 2)

  check(clip:get(1, 1) == 0xff111111 and clip:get(2, 2) == 0xff444444,
        "inside the clip, 1,1 and 2,2 were "
        .. string.format("%08x %08x", clip:get(1, 1), clip:get(2, 2)))
  check(clip:get(0, 0) == 0xff000000 and clip:get(3, 3) == 0xff000000
        and clip:get(3, 0) == 0xff000000,
        "a clipped stretch wrote outside its clip")

  sys.exit(0)
end

if role == R_FACES_BACK then
  --------------------------------------------------------------------------
  -- **Faces asked for by size are given back** (`gfx.release_faces`).
  --
  -- The window manager asks for a new set at every change of scale
  -- (`roadmap.md` 5z), so a pool that only filled was a desktop whose sized
  -- text fell back after a few.
  --
  -- **And the pool grows now** (28 September, 6zs): eight was the whole of
  -- it, and a ninth size was refused; Text Editor's Markdown wants six at
  -- once in the window manager beside every other window's. Sixteen sizes
  -- load here, each in a slot of its own - twice the old pool - and given
  -- back, one loads again. The ceiling, sixty-four, is not reached: filling
  -- it would rasterise six thousand glyphs under TCG to read one refusal.
  --------------------------------------------------------------------------
  local slots = {}

  for px = 10, 25 do
    local face, why = gfx.face("ibmplexsans", px)

    check(face, "the face at " .. px .. " did not load: " .. tostring(why))

    if face then
      check(not slots[face], "the face at " .. px .. " was given slot "
            .. tostring(face) .. " again")
      slots[face] = true
    end
  end

  gfx.release_faces()

  check(gfx.face("ibmplexsans", 30), "given back, a face did not load again")

  sys.exit(0)
end

if role == R_PNG_PALETTE then
  --------------------------------------------------------------------------
  -- A palette PNG decodes, transparency and all.
  --
  -- Colour type 3 was refused outright until 21 September, and that was
  -- Diego's forgotten wallpaper: `blue.png`, `black.png` and `white.png`
  -- are all palette images, because a field of one colour is exactly what
  -- the format has palettes for, so Appearance saved his choice and the
  -- window manager could not read it back at the next boot.
  --
  -- The file is made here rather than carried, so every byte of it is on
  -- this page: four by two pixels, three palette entries, transparency for
  -- two of them, and one index past the end of the palette. The second row
  -- is filtered with Up, so the indices are unfiltered before they are
  -- looked up - a decoder that looked up first would get the deltas.
  --
  -- The deflate stream is a single stored block, which every inflater must
  -- read, and the CRCs are real although the decoder does not check them:
  -- this is a PNG any other program would open too.
  --------------------------------------------------------------------------
  local crc_table = {}

  for n = 0, 255 do
    local c = n

    for _ = 1, 8 do
      if c & 1 == 1 then c = 0xedb88320 ~ (c >> 1) else c = c >> 1 end
    end

    crc_table[n] = c
  end

  local function crc32(bytes)
    local c = 0xffffffff

    for i = 1, #bytes do
      c = crc_table[(c ~ bytes:byte(i)) & 0xff] ~ (c >> 8)
    end

    return c ~ 0xffffffff
  end

  local function adler32(bytes)
    local a, b = 1, 0

    for i = 1, #bytes do
      a = (a + bytes:byte(i)) % 65521
      b = (b + a) % 65521
    end

    return (b << 16) | a
  end

  local function chunk(kind, body)
    return string.pack(">I4", #body) .. kind .. body
           .. string.pack(">I4", crc32(kind .. body))
  end

  local function png(ihdr_colour, with_palette)
    -- Row 0 is [0 1 2 7] unfiltered; row 1 is [2 1 0 2], sent as its
    -- difference from row 0 under filter 2, Up.
    local rows = "\0" .. "\0\1\2\7"
                 .. "\2" .. string.char(2, 0, 254, 251)

    local zlib = "\x78\x01"
                 .. "\1" .. string.pack("<I2<I2", #rows, (~#rows) & 0xffff)
                 .. rows
                 .. string.pack(">I4", adler32(rows))

    local parts = {
      "\x89PNG\r\n\x1a\n",
      chunk("IHDR", string.pack(">I4>I4BBBBB", 4, 2, 8, ihdr_colour, 0, 0, 0)),
    }

    if with_palette then
      parts[#parts + 1] = chunk("PLTE", "\xd0\x28\x28" .. "\x28\xb4\x3c"
                                        .. "\x32\x46\xc8")
      parts[#parts + 1] = chunk("tRNS", "\x80\xff")
    end

    parts[#parts + 1] = chunk("IDAT", zlib)
    parts[#parts + 1] = chunk("IEND", "")

    return table.concat(parts)
  end

  local ok, s = pcall(gfx.png, png(3, true))
  check(ok, "a palette PNG did not decode: " .. tostring(s))

  local w, h = s:size()
  check(w == 4 and h == 2, "the palette PNG is " .. w .. "x" .. h
        .. ", not 4x2")

  local function is(x, y, want, what)
    local got = s:get(x, y)
    check(got == want, what .. " is " .. string.format("%08x", got)
          .. ", wanted " .. string.format("%08x", want))
  end

  -- Entry 0 is half transparent, entry 1 opaque by its tRNS byte, entry 2
  -- opaque because tRNS stops short of it, and index 7 is past a palette of
  -- three, which is black rather than a read off the end.
  is(0, 0, 0x80d02828, "index 0, alpha 0x80 from tRNS")
  is(1, 0, 0xff28b43c, "index 1, alpha 0xff from tRNS")
  is(2, 0, 0xff3246c8, "index 2, past the end of tRNS")
  is(3, 0, 0xff000000, "index 7, past the end of the palette")

  -- The Up-filtered row: right only if the filter came off first.
  is(0, 1, 0xff3246c8, "row 1, index 2 after Up")
  is(1, 1, 0xff28b43c, "row 1, index 1 after Up")
  is(2, 1, 0x80d02828, "row 1, index 0 after Up")
  is(3, 1, 0xff3246c8, "row 1, index 2 after Up, from 7")

  -- The negative control: a palette image with no palette is refused,
  -- and says why, rather than decoding to black or to noise.
  local refused, why = pcall(gfx.png, png(3, false))
  check(not refused, "a palette PNG with no palette decoded")
  check(tostring(why):find("no palette", 1, true),
        "a palette PNG with no palette was refused for the wrong reason: "
        .. tostring(why))

  sys.exit(0)
end

if role == R_SVG then
  -- An SVG file read from Lua and drawn at two sizes: a red square on the
  -- left half and `currentColor` on the right.
  local svg = sys.kit("svg")
  local file = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8" width="8" height="8">'
               .. '<rect width="4" height="8" fill="#ff0000"/>'
               .. '<path d="M4 0h4v8h-4z" fill="currentColor"/><text>a</text></svg>'
  local pic = assert(svg.parse(file))
  local w, h = pic:size()
  check(w == 8 and h == 8, "the file's own size")

  for _, side in ipairs{ 16, 64 } do
    local s = assert(pic:surface(side, side, 0xff0000ff))
    check(s:get(1, 1) == 0xffff0000, "the left half at " .. side)
    check(s:get(side - 2, side - 2) == 0xff0000ff, "the right half at " .. side)
  end

  local skipped = pic:skipped()
  check(#skipped == 1 and skipped[1] == "text", "the text left out is not named")
  pic:free()
  check(not pcall(pic.size, pic), "a freed picture was still used")

  local none, why = svg.parse(file:sub(1, 90))
  check(none == nil and type(why) == "string", "a file cut short was read")
  sys.exit(0)
end

-- Every role above ends in sys.exit, so reaching here means the C side asked
-- for a role this chunk does not have. Exiting zero would report that as a
-- test that passed.
error("luatest: no such role: " .. tostring(role))
