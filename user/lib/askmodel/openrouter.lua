-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- askmodel/openrouter: many companies' models through one service, for
-- `askmodel.lua`. It speaks `askmodel/other.lua`'s protocol and says what an
-- answer cost.
--
-- Each question asks for companies that neither keep nor train on what they
-- are sent, unless `q.anyone` is set.

local askmodel = use("/Kosmos/Libraries/askmodel.lua")
local other = use("/Kosmos/Libraries/askmodel/other.lua")

local openrouter = { name = "OpenRouter", stays = false }

local HOME = "https://openrouter.ai/api/v1"

-- Prices come as dollars a token, in text; here dollars a million.
local function price(text)
  local n = tonumber(text)

  return n and n >= 0 and n * 1e6 or nil
end

local function sees_pictures(architecture)
  local takes = type(architecture) == "table" and architecture.input_modalities

  for _, kind in ipairs(type(takes) == "table" and takes or {}) do
    if kind == "image" then return true end
  end

  return false
end

function openrouter.list(q)
  local data, why = askmodel.get((q.address or HOME) .. "/models")

  if not data then return nil, why end

  local out = {}

  for _, m in ipairs(data) do
    local p = type(m.pricing) == "table" and m.pricing or {}

    out[#out + 1] = { id = m.id, name = m.name or m.id, holds = tonumber(m.context_length),
                      reading = price(p.prompt), writing = price(p.completion),
                      pictures = sees_pictures(m.architecture) }
  end

  return out
end

-- The list of models is public, so a key is tried on its own account.
function openrouter.check(q)
  return askmodel.get((q.address or HOME) .. "/key", { Authorization = "Bearer " .. tostring(q.key) })
end

function openrouter.ask(q, say, stopped)
  local extra = { usage = { include = true } }

  if not q.anyone then extra.provider = { data_collection = "deny", zdr = true } end
  return other.ask(setmetatable({ address = q.address or HOME, extra = extra }, { __index = q }), say, stopped)
end

return openrouter
