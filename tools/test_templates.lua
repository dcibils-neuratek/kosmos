-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The template chooser's list on the host (`user/lib/templates.lua`,
-- `docs/office.md` O4): which files are an application's templates, the
-- order a chooser shows them in - Blank first, the system's, then the
-- person's - and where each is; and a document read from its text
-- (`docfile.document`), as the chooser reads a template with no preview.
--
--   build/host/lua tools/test_templates.lua [control]
--
-- A control, named, breaks one thing and must fail: `no-blank` puts Blank
-- in its alphabetical place, after Abstract, `no-filter` lets every file through.

tabletext = dofile("user/init/tabletext.lua")

local control = arg and arg[1]
local loaded = {}

function use(path)
  local name = path:match("^/Kosmos/Libraries/(.+)$")
  assert(name, "no such library here: " .. path)

  if not loaded[name] then loaded[name] = dofile("user/lib/" .. name) end

  return loaded[name]
end

-- Two folders and nothing else, as `fs` would list them.
local folders = {
  ["/Kosmos/Templates/write"] = { "Report.write", "Blank.write", "CV.write", "essay.write",
                                  "Letter.write", "notes.txt", "Abstract.write" },
  ["/Home/Templates/write"] = { "Club newsletter.write", "Agenda.WRITE", "picture.png" },
}
local made = {}

fs = {
  list = function(p) return folders[p] end,
  getattr = function(p) return (folders[p] or made[p]) and { kind = "directory" } or nil end,
  send = function(p, m) if m.type == "mkdir" then made[p] = true end return true end,
}

local templates = use("/Kosmos/Libraries/templates.lua")
local docfile = { document = nil }

-- `docfile.lua` reads `zip.lua` as it loads, which needs the machine; its
-- `document` alone is a sum, so it is taken from the file's text.
do
  local src = assert(io.open("user/lib/docfile.lua")):read("a")
  local body = assert(src:match("\nfunction docfile%.document%(text%)\n(.-)\nend\n"))
  docfile.document = assert(load("local text = ... " .. body, "=document", "t",
                                 setmetatable({ tabletext = tabletext }, { __index = _G })))
end

if control == "no-blank" then templates.BLANK = "nothing" end

if control == "no-filter" then
  local order = templates.order
  templates.order = function(s, m) return order(s, m, "") end
end

local checks, fails = 0, 0

local function check(ok, what)
  if ok then
    checks = checks + 1
  else
    fails = fails + 1
    print("  " .. what)
  end
end

local function names(list)
  local out = {}
  for _, t in ipairs(list) do out[#out + 1] = t.name end
  return table.concat(out, ", ")
end

-- ---- the list ----
local list = templates.list("write")

check(names(list) == "Blank, Abstract, CV, essay, Letter, Report, Agenda, Club newsletter",
      "the order is not Blank, the system's, then the person's: " .. names(list))
check(list[1].path == "/Kosmos/Templates/write/Blank.write" and not list[1].mine,
      "Blank is not the system's: " .. tostring(list[1].path))
check(list[#list].path == "/Home/Templates/write/Club newsletter.write" and list[#list].mine,
      "a person's template is not theirs: " .. tostring(list[#list].path))
check(list[7].path == "/Home/Templates/write/Agenda.WRITE",
      "an extension in capitals is not a template's: " .. tostring(list[7] and list[7].path))

-- A person's folder that is not there is made, for Save As to find.
folders["/Home/Templates/write"] = nil
list = templates.list("write")
check(made["/Home/Templates"] and made["/Home/Templates/write"],
      "the person's folder was not made")
check(names(list) == "Blank, Abstract, CV, essay, Letter, Report",
      "with no folder of one's own, the list is not the system's: " .. names(list))

-- A Blank of one's own is not the system's Blank, and does not jump the queue.
check(names(templates.order({ "Letter.write" }, { "Blank.write", "Agenda.write" }, ".write"))
      == "Letter, Agenda, Blank", "a person's Blank went first")

-- Only the three applications have templates.
check(not pcall(templates.list, "../etc"), "an application that does not exist was listed")
check(not pcall(templates.folders, "photo"), "Photo has templates")

local s, m = templates.folders("present")
check(s == "/Kosmos/Templates/present" and m == "/Home/Templates/present",
      "Present's folders are " .. tostring(s) .. " and " .. tostring(m))

-- ---- a document from its text ----
local text = tabletext.encode({ format = "kosmos-write", version = 1, body = {} })
local d = docfile.document(text)

check(type(d) == "table" and d.format == "kosmos-write", "a document's text was not read")

local none, why = docfile.document("not a table")
check(none == nil and why == "its document is not a stored table",
      "text that is not a table was read: " .. tostring(why))
check(docfile.document(nil) == nil, "nothing was read as a document")

if fails > 0 then
  print(("FAIL: %d of %d checks on the templates' list"):format(fails, checks + fails))
  os.exit(1)
end

print(("PASS: %d checks on the templates' list"):format(checks))
