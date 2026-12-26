-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Mail's rules held on the Mac (`user/lib/mailrules.lua`): which messages a
-- rule is for, what several do together and in which order, and a rule in
-- words.
--
--   build/host/lua tools/test_mailrules.lua

local R = dofile(arg and arg[1] or "user/lib/mailrules.lua")
local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1
  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

local ME = "ana@example.org"
local m = { from = "Northbank Library", from_address = "news@northbank.example",
            to = { "Ana", "ana@example.org", "rides@club.example" },
            subject = "Your RECEIPT for May", list = "<news.northbank.example>",
            attachments = { "receipt.pdf", "logo.png" } }
local function every() return true end
local function c(field, how, text) return { field = field, how = how, text = text } end
local function hit(cond) return R.matches({ when = { cond } }, m, ME) end

ok("a sender's name", hit(c("from", "contains", "northbank lib")))
ok("a sender's address", hit(c("from", "is", "News@Northbank.example")))
ok("is, and not only part of it", not hit(c("from", "is", "northbank")))
ok("someone in To or Cc", hit(c("to", "contains", "rides@")))
ok("the subject, whatever its case", hit(c("subject", "contains", "receipt")))
ok("the mailing list", hit(c("list", "contains", "news.northbank")))
ok("an attachment's name", hit(c("attachment", "contains", ".pdf")))
ok("does not contain, when it does not", hit(c("subject", "without", "invoice")))
ok("does not contain, when one of several does", not hit(c("to", "without", "rides@")))
ok("signs that mean something in a pattern", not hit(c("subject", "contains", ".*")))
ok("no text matches nothing", not hit(c("subject", "contains", "  ")) and not hit(c("subject", "without", "")))
ok("a field it does not know", not hit(c("colour", "without", "red")))
ok("no conditions match nothing", not R.matches({ when = {} }, m, ME) and not R.matches({}, m, ME))

local two = { when = { c("from", "contains", "northbank"), c("subject", "contains", "invoice") } }
ok("all of them", not R.matches(two, m, ME))
two.any = true
ok("any of them", R.matches(two, m, ME))
two.off = true
ok("one turned off", not R.matches(two, m, ME))
ok("another account's", not R.matches({ account = "b@example.org", when = two.when, any = true }, m, ME))
ok("this account's, whatever its case", R.matches({ account = "ANA@example.org", when = two.when, any = true }, m, ME))

local from = { c("from", "contains", "northbank") }
local rules = {
  { name = "Flag", when = from, flag = true },
  { name = "File", when = from, move = "Receipts", read = true },
  { name = "After", when = from, move = "Other", quiet = true },
}
local did = R.apply(rules, m, ME, every)
ok("every rule until one moves it", did.flag and did.read and did.move == "Receipts" and not did.quiet
   and table.concat(did.names, ",") == "Flag,File")
did = R.apply(rules, m, ME, function(name) return name == "Other" end)
ok("a rule whose folder is gone does nothing", did.move == "Other" and not did.read and did.quiet)
ok("none that match", R.apply({ two }, m, ME, every) == nil and R.apply(nil, m, ME, every) == nil)
ok("a message with nothing in it", R.apply(rules, {}, ME, every) == nil)

ok("in words", R.words({ when = { c("from", "contains", "Northbank Library"), c("subject", "contains", "receipt") },
                         move = "INBOX.Receipts", title = "Receipts" })
   == "From contains Northbank Library, Subject contains receipt: move to Receipts")
ok("in words, two things done", R.words({ when = { c("to", "contains", "rides@") }, read = true, quiet = true })
   == "To contains rides@: mark as read, no notification")
ok("one that can be kept", R.wrong({ name = "x", when = from, flag = true }) == nil)
ok("ones that cannot", R.wrong({ name = " ", when = from, flag = true }) and R.wrong({ name = "x", when = {}, flag = true })
   and R.wrong({ name = "x", when = { c("from", "is", "") }, flag = true }) and R.wrong({ name = "x", when = from }))

print(("%s: Mail's rules, %d checks"):format(failed == 0 and "PASS" or "FAIL", checks))
if failed > 0 then os.exit(1) end
