-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- askmodel/here: the models on this computer, for `askmodel.lua`, by the LLM
-- server (`llm.lua`).

local llm = use("/Kosmos/Libraries/llm.lua")

local here = { name = "This computer", stays = true }

function here.list()
  local out = {}

  for _, file in ipairs(llm.models()) do
    out[#out + 1] = { id = file, name = (file:gsub("%.gguf$", "")) }
  end

  return out
end

-- The turns before the question as `llm.chat` takes them, `{ you, xavier }`.
local function pairs_of(turns)
  local out, you = {}, nil

  for i = 1, #turns - 1 do
    local t = turns[i]

    if t.who == "you" then
      you = t.text
    elseif you then
      out[#out + 1], you = { you = you, xavier = t.text }, nil
    end
  end

  return out, turns[#turns].text
end

function here.ask(q, say, stopped)
  local held = llm.stats()

  if not held or held.model ~= q.model then
    local ok, why = llm.load(q.model)

    if not ok then return nil, why end
    held = llm.stats()
  end

  if not held then return nil, "the LLM server is not running" end

  local before, question = pairs_of(q.turns)
  local tokens, dropped = q.tokens or 512, 0
  local a, why

  -- A conversation longer than the model holds loses its oldest turns.
  repeat
    local text, stops = llm.chat(held.arch, before, question, q.before)

    a, why = llm.ask(text, { tokens = tokens, stops = stops, seed = q.seed or llm.seed() })

    local again = not a and llm.too_long(why) and #before > 0

    if again then
      table.remove(before, 1)
      dropped = dropped + 1
    end
  until not again

  if not a then return nil, why end
  if dropped > 0 then say{ kind = "shortened", turns = dropped } end

  while true do
    if stopped() then
      a:stop()
      a:close()
      return "stopped"
    end

    local text, wrong = a:wait()

    if wrong then return nil, wrong end
    if not text then break end
    say{ kind = "text", text = text }
  end

  local after = llm.stats() or {}

  say{ kind = "cost", read = after.prompt_tokens, written = after.answer_tokens, usd = 0 }
  return (after.answer_tokens or 0) >= tokens and "length" or "end"
end

return here
