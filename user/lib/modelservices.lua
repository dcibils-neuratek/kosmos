-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The model services a person has added, their keys, and what was spent
-- (`docs/xavierclient.md`, L3). `askmodel.lua` asks a model; this says which
-- can be asked and fills in the question's address and key.
--
--   local services = use("/Kosmos/Libraries/modelservices.lua")
--   services.fill(q)                 -- the address and key of q.service, or nil and why
--   services.ask_in(win, q, say)     -- asked, the limit kept and the cost counted
--   services.may_ask(q.service)      -- false once this month's limit is reached
--   services.count(q, event)         -- an answer's cost added; dollars, and whether about
--   services.state()                 -- everything the Services sheet shows
--
-- Every function reads the disk, the keyring or the network, so a window
-- calls them with `win:ask_with`. Keys need `kosmos: needs keyring-models`.

local askmodel = use("/Kosmos/Libraries/askmodel.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")

local services = {}

services.ALL = {
  { id = "here", name = "This Computer", colour = 0xff3584e4 },
  { id = "anthropic", name = "Anthropic", colour = 0xffc96442 },
  { id = "openai", name = "OpenAI", colour = 0xff10876a },
  { id = "openrouter", name = "OpenRouter", colour = 0xff6b63d8 },
  { id = "other", name = "Another Address", colour = 0xff7d8590 },
}

services.LIMIT = 10                     -- dollars a month, until a person changes it

local function settings()
  return prefs.open("modelservices", { limit = services.LIMIT, limited = true, anyone = false })
end

-- For the test suite: a server that stands in for all of them. Only the
-- machine's start can say it, so no program can send a key elsewhere.
local STAND_IN = sys and sys.boot and sys.boot("opt/kosmos/modelservices") or nil

local function home(id) return STAND_IN and STAND_IN .. "/" .. id or nil end

-- A key at another address is kept under that address: a changed address
-- has no key.
local function key_name(id, address) return id == "other" and "other " .. address or id end

function services.fill(q)
  if q.service == "here" then return q end

  local set = settings()

  q.address = q.service == "other" and set.other or home(q.service)
  q.anyone = set.anyone
  if q.service == "other" and not q.address then return nil, "no address has been added" end

  local key, why = fs.model_key(key_name(q.service, q.address))

  if not key and q.service ~= "other" then return nil, why end
  q.key = key
  return q
end

-- Whether a key or an address works. Returns true, or nil and why.
function services.check(q)
  local service, why = askmodel.service(q.service)

  if not service then return nil, why end

  local ok, wrong = (service.check or service.list)(q)

  if not ok then return nil, wrong end
  return true
end

--------------------------------------------------------------------------
-- Money.
--------------------------------------------------------------------------

local function month()
  local now = clock.now()

  return now and ("%04d-%02d"):format(now.year, now.month) or "no clock"
end

local function spent_table(set)
  local s = set.spent

  return type(s) == "table" and s.month == month() and s or { month = month() }
end

function services.spent()
  local total = 0

  for id, usd in pairs(spent_table(settings())) do
    if id ~= "month" and tonumber(usd) then total = total + usd end
  end

  return total
end

-- Models are named with dots at one service and dashes at another, and some
-- end in a date.
local function plain(model)
  return (model:lower():gsub("^.*/", ""):gsub("%-?%d%d%d%d%-?%d%d%-?%d%d$", ""):gsub("[^%w]", ""))
end

-- Anthropic and OpenAI don't list prices. OpenRouter's public list has them,
-- and reading it needs no account and says nothing about the person.
function services.refresh_prices()
  local rows, why = askmodel.list{ service = "openrouter", address = home("openrouter") }

  if not rows then return nil, why end

  local out = {}

  for _, m in ipairs(rows) do
    if m.reading and m.writing and (m.id:find("^anthropic/") or m.id:find("^openai/")) then
      out[plain(m.id)] = { m.reading, m.writing }
    end
  end

  return prefs.write("modelprices", out)
end

function services.price(model)
  local p = prefs.read("modelprices")[plain(model)]

  if type(p) == "table" then return tonumber(p[1]), tonumber(p[2]) end
end

function services.count(q, event)
  local usd, about = tonumber(event.usd), false

  if q.service == "here" then return 0 end

  if not usd then
    local reading, writing = services.price(q.model)

    if not reading or not writing then return nil end
    usd = ((event.read or 0) * reading + (event.written or 0) * writing) / 1e6
    about = true
  end

  local set = settings()
  local spent = spent_table(set)

  spent[q.service] = (tonumber(spent[q.service]) or 0) + usd
  set:set("spent", spent)
  return usd, about
end

function services.may_ask(id)
  local set = settings()

  if id == "here" or not set.limited or set.past == month() then return true end
  return services.spent() < set.limit
end

-- `askmodel.ask` with the key filled in, the limit kept and the cost
-- counted. The `cost` event says dollars where they are known.
function services.ask(q, say, stopped)
  if not services.may_ask(q.service) then
    return say{ kind = "failed", limit = true, why = "This month\u{2019}s limit has been reached" }
  end

  local ok, why = services.fill(q)

  if not ok then return say{ kind = "failed", why = why } end

  askmodel.ask(q, function(event)
    if event.kind == "cost" then event.usd, event.about = services.count(q, event) end
    say(event)
  end, stopped)
end

-- `askmodel.ask_in` by way of `services.ask`.
function services.ask_in(win, q, say)
  q.by = "/Kosmos/Libraries/modelservices.lua"
  return askmodel.ask_in(win, q, say)
end

-- This month's limit put aside, by a person asked about it.
function services.go_past() return settings():set("past", month()) end

--------------------------------------------------------------------------
-- What the Services sheet shows and changes.
--------------------------------------------------------------------------

function services.state()
  local set = settings()
  local spent = spent_table(set)
  local out = { limit = set.limit, limited = set.limited, anyone = set.anyone, spent = services.spent(), rows = {} }

  for i, s in ipairs(services.ALL) do
    local row = { id = s.id, spent = tonumber(spent[s.id]) or 0 }

    if s.id == "here" then
      row.models = #(askmodel.list{ service = "here" } or {})
    elseif s.id ~= "other" or set.other then
      local key = fs.model_key(key_name(s.id, set.other))

      row.address = s.id == "other" and set.other or nil
      row.ends = key and #key > 12 and key:sub(-4) or nil
      row.has = key ~= nil or s.id == "other"
    end

    out.rows[i] = row
  end

  return out
end

-- `{ service =, key =, address = }`: tried, and kept if it works.
function services.add(new)
  local set = settings()
  local key = tostring(new.key or ""):gsub("%s", "")
  local address = home(new.service)

  if key == "" then key = nil end

  if new.service == "other" then
    address = tostring(new.address or ""):gsub("%s", ""):gsub("/+$", "")
    if not address:match("^https?://[^/]+") then return nil, "An address begins with http:// or https://" end
    if #address > 100 then return nil, "That address is too long to keep" end
  elseif not key then
    return nil, "Paste the key first"
  end

  local ok, why = services.check{ service = new.service, address = address, key = key }

  if not ok then return nil, why end

  if key then
    ok, why = fs.model_key_keep(key_name(new.service, address), key, services.name(new.service))
    if not ok then return nil, why end
  end

  if new.service == "other" then set:set("other", address) end
  if new.service == "anthropic" or new.service == "openai" then services.refresh_prices() end
  return services.state()
end

function services.remove(id)
  local set = settings()
  local ok, why = fs.model_key_forget(key_name(id, set.other))

  if id == "other" then
    set:set("other", nil)
  elseif not ok then
    return nil, why
  end

  return services.state()
end

-- `{ limit =, limited =, anyone = }`, any of them.
function services.change(new)
  local ok, why = settings():set(new)

  if not ok then return nil, why end
  return services.state()
end

function services.name(id)
  for _, s in ipairs(services.ALL) do
    if s.id == id then return s.name end
  end
end

return services
