-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- **Mail's signatures**, the one door to them (`docs/mailrework.md` D4c,
-- `docs/mail.md` N2): one or more for each account, kept in the account's
-- folder as `signatures`, a tabletext file -
--
--   { chosen = "Home", list = { { name = "Home", text = "Lena" },
--                               { name = "Work", text = "Lena Moreau\nNorthbank Studio", rich = ... } } }
--
-- `chosen` is the one a new message starts with; none when it is nil. The
-- composer reads it and puts a signature at the foot of what is written;
-- Settings' Signatures page (D5) writes it. `rich` is the same signature as
-- a `richtext` body, for a styled message; one without it is plain.
--

local sigs = {}

local HOME = "/Home/Mail"
local MOST, NAME_MOST, TEXT_MOST = 20, 40, 2000

local function path(address) return HOME .. "/" .. tostring(address) .. "/signatures" end

--
-- An account's signatures, always in this shape whatever the file held: a
-- list of `{ name, text, rich }`, names unique and none empty, and `chosen` one of
-- them or nil.
--
function sigs.read(address)
  local t = address and fs.read(path(address))
  local out, seen = { list = {} }, {}

  if type(t) ~= "table" then return out end

  for _, s in ipairs(type(t.list) == "table" and t.list or {}) do
    local name = type(s) == "table" and type(s.name) == "string" and s.name:sub(1, NAME_MOST) or ""

    if name ~= "" and not seen[name] and #out.list < MOST then
      seen[name] = true
      local text = tostring(s.text or "")

      -- One cut short is plain, or its two halves would differ.
      out.list[#out.list + 1] = { name = name, text = text:sub(1, TEXT_MOST),
                                  rich = #text <= TEXT_MOST and type(s.rich) == "table" and s.rich or nil }
    end
  end

  if type(t.chosen) == "string" and seen[t.chosen] then out.chosen = t.chosen end
  return out
end

function sigs.write(address, t)
  return fs.write(path(address), { chosen = t.chosen, list = t.list })
end

-- One by its name, or nil.
function sigs.named(t, name)
  for _, s in ipairs(t.list) do
    if s.name == name then return s end
  end
  return nil
end

--
-- **What goes in the message**: a blank line and the signature's text, at
-- the foot of what is written - before a quoted message, when there is one,
-- so it reads under the reply rather than under the quote.
--
function sigs.block(text)
  return (text and text ~= "") and ("\n\n" .. text) or ""
end

--
-- `body` with signature `old` changed for `new`: the block found where it
-- was put and replaced. A body whose signature was written over is left
-- as it is, and nil says so.
--
function sigs.swap(body, old, new)
  local was = sigs.block(old)

  if was == "" then
    -- None before: the new one at the foot, above a quote if one starts
    -- the reply's lower part.
    local quote = body:find("\n\n[^\n]*wrote:\n>", 1)
    local fwd = body:find("\n\n---------- Forwarded message ----------\n", 1, true)

    if fwd and (not quote or fwd < quote) then quote = fwd end
    if quote then return body:sub(1, quote - 1) .. sigs.block(new) .. body:sub(quote) end
    return body .. sigs.block(new)
  end

  local at = body:find(was, 1, true)

  if not at then return nil end
  return body:sub(1, at - 1) .. sigs.block(new) .. body:sub(at + #was)
end

return sigs
