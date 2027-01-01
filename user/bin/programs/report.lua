-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: folders Backlog
-- Kosmos Backlog at the prompt (`docs/backlog.md` 3.2, B2).
--
--   report list                  every item, one line each, and its files with their sizes
--   report show N                the item and its answers, as text
--   report new KIND TITLE...     an item, with --about PART, --soon later|soon|now,
--                                --text FILE for what it says
--   report answer N FILE         Claude's answer in FILE added to N.answers.md
--   report ... --folder PATH     another folder than /Home/Backlog, for a suite
--
-- Named `report` because the application has `backlog`, which the
-- namespace finds first. Every rule is the Backlog library's.

local backlog = use("/Kosmos/Libraries/backlog.lua")
local hardware = use("/Kosmos/Libraries/hardware.lua")

local words, folder, about, soon, text_file = {}, "/Home/Backlog", nil, nil, nil
local list = {}

for w in tostring(args or ""):gmatch("%S+") do list[#list + 1] = w end

local i = 1

while i <= #list do
  local w = list[i]

  if w == "--folder" and list[i + 1] then folder, i = list[i + 1], i + 2
  elseif w == "--about" and list[i + 1] then about, i = list[i + 1], i + 2
  elseif w == "--soon" and list[i + 1] then soon, i = list[i + 1], i + 2
  elseif w == "--text" and list[i + 1] then text_file, i = list[i + 1], i + 2
  else words[#words + 1], i = w, i + 1 end
end

local b = backlog.open(folder)
local verb = words[1]

local function usage()
  print("report list | show N | new KIND TITLE... | answer N FILE")
end

if verb == "list" then
  for _, e in ipairs(b:list()) do
    local sizes = {}

    for _, f in ipairs(e.files) do sizes[#sizes + 1] = f.name .. "=" .. f.size end
    print(("%d %s %s %s %s | %s"):format(e.number, e.item.head.kind or "?", e.state,
                                         e.changed:gsub(" ", "T"), table.concat(sizes, " "),
                                         e.item.head.title or ""))
  end
elseif verb == "show" and tonumber(words[2]) then
  local item, answers = b:read(tonumber(words[2]))

  if not item then
    print("report: there is no item " .. words[2])
  else
    print((backlog.format(item):gsub("\n$", "")))
    if answers then print("\n-- answers --\n" .. backlog.format(answers):gsub("\n$", "")) end
  end
elseif verb == "new" and words[2] and words[3] then
  local info = sys.info() or {}
  local screen = fs.read("/Devices/screen")
  local body = text_file and fs.read(text_file) or ""
  local n, why = b:add{
    kind = words[2], title = table.concat(words, " ", 3), about = about, soon = soon,
    body = type(body) == "string" and body:gsub("%s+$", "") or "",
    machine = hardware.name(info), version = (sys.build() or {}).version,
    screen = type(screen) == "table" and screen.width and (screen.width .. "x" .. screen.height) or nil,
  }

  print(n and ("report: added #%d"):format(n) or ("report: " .. tostring(why)))
elseif verb == "answer" and tonumber(words[2]) and words[3] then
  local text = fs.read(words[3])
  local ok, why

  if type(text) ~= "string" then
    ok, why = nil, "can't read " .. words[3]
  else
    ok, why = b:answer(tonumber(words[2]), text)
  end

  print(ok and ("report: answered #%s"):format(words[2]) or ("report: refused: " .. tostring(why)))

  -- Told in a banner, which Do Not Disturb holds as any other.
  if ok then
    local n = tonumber(words[2])
    local _, answers = b:read(n)
    local last = answers and answers.notes[#answers.notes] or {}
    local version = answers and answers.head.version
    local said = backlog.STATE_NAMES[last.state or ""] or "Answered"

    if last.state == "built" and version then said = said .. " in " .. version end
    use("/Kosmos/Libraries/notify.lua").post{ title = ("Claude answered #%d"):format(n), body = said,
                                              actions = { { "Open Item", "backlog " .. n } } }
    print(("report: the banner posted, %s"):format(said))
  end
else
  usage()
end
