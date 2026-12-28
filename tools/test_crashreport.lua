-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a crash report says, held on the Mac.
--
--   build/host/lua tools/test_crashreport.lua

local crashreport = assert(loadfile("user/lib/crashreport.lua"))()
local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if ok then return end

  failed = failed + 1
  print("  FAIL: " .. what)
end

local lua = crashreport.text{
  name = "Mail", program = "/Kosmos/Apps/mail.lua", system = "Kosmos 1.0.0", when = "2026-12-27 22.15",
  error = "mail.lua:10: no box for lena.b+x@example.com",
  trace = "stack traceback:\n\tmail.lua:10: in function 'open_box'" }

check(lua:find("^Mail stopped\n"), "the name first")
check(lua:find("mail.lua:10: no box for %(an address%)"), "the error, its address hidden")
check(not lua:find("example.com", 1, true), "no address anywhere")
check(lua:find("in function 'open_box'", 1, true), "where it was")
check(lua:find(crashreport.ISSUES, 1, true), "where to send it")
check(not lua:find("Fault", 1, true), "no fault in an error's report")

local fault = crashreport.text{ name = "Doom", program = "/Home/Apps/Doom/doom.lua",
                                fault = "page fault", pc = 0x40001234, addr = 16, thread = 2,
                                where = "R_DrawColumn + 0x1c" }

check(fault:find("Fault +page fault"), "the fault's name")
check(fault:find("At +0x40001234"), "where, as an address")
check(fault:find("In +R_DrawColumn %+ 0x1c"), "and as a function")
check(fault:find("Address +0x10"), "what it reached for")

if failed > 0 then os.exit(1) end
print(("PASS: %d checks on what a crash report says"):format(checks))
