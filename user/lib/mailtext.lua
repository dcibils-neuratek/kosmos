-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A message's plain text as styled paragraphs, and back
-- (`docs/mailrework.md` R8). The reading pane sets what `paragraphs`
-- returns, and the composer changes between Plain Text and Styled with it.
--
--   local mailtext = use("/Kosmos/Libraries/mailtext.lua")
--   local styles, by_name = mailtext.styles("#22252b", "#5b6677")
--   local body = mailtext.paragraphs(text, by_name, true)
--   text = mailtext.text(body, by_name)
--   body = mailtext.swap(body, old, new, by_name)   -- a signature
--   styles, by_name = mailtext.look(theme)
--   body = mailtext.body(kept, by_name)             -- one from a file
--   mailtext.others(body)    -- the paragraph somebody else's words begin at

local mailtext = {}

local richtext = use("/Kosmos/Libraries/richtext.lua")
local richhtml = use("/Kosmos/Libraries/richhtml.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")

local URL = "https?://[%w%-%._~:/%?#%[%]@!%$&'%(%)%*%+,;=%%]+"

-- The two styles of a message, `ink` and `quote_ink` their colours, and the
-- same by name.
function mailtext.styles(ink, quote_ink)
  return richtext.styles({
    { name = "Body", face = "IBM Plex Sans", weight = "Regular", size_pt = 11,
      colour = ink, spacing_lines = 1.25, after_pt = 8, next = "Body" },
    { name = "Quote", face = "IBM Plex Sans", weight = "Regular", size_pt = 11,
      colour = quote_ink, italic = false, spacing_lines = 1.2, after_pt = 8, indent_left_mm = 4,
      next = "Body" },
  }, writedoc.STYLES)
end

-- The same in a look's own colours, `theme` the kit's.
function mailtext.look(theme)
  local function hex(c) return ("#%06x"):format(c & 0xffffff) end

  return mailtext.styles(hex(theme.text), hex(theme.text_dim))
end

-- A body from a file, each paragraph made whole; nil when there is none.
function mailtext.body(kept, by_name)
  local out = {}

  for i, p in ipairs(type(kept) == "table" and kept or {}) do
    out[i] = richtext.paragraph(type(p) == "table" and p or {}, by_name, "Body")
  end

  return #out > 0 and out or nil
end

-- A paragraph's words as runs, each web address in them a link.
local function runs_of(words)
  local runs, at = {}, 1

  while true do
    local s, e = words:find(URL, at)

    if not s then break end

    -- A sentence's full stop or a bracket after an address is not in it.
    while e > s and words:sub(e, e):match("[%.,;:%)%]]") do e = e - 1 end

    if s > at then runs[#runs + 1] = { text = words:sub(at, s - 1) } end
    runs[#runs + 1] = { text = words:sub(s, e), link = words:sub(s, e) }
    at = e + 1
  end

  if at <= #words then runs[#runs + 1] = { text = words:sub(at) } end

  return runs
end

--
-- Text's lines as paragraphs. A blank line ends one, lines inside one keep
-- their breaks, and lines that begin with `>` are quotes. `spaced` keeps the
-- blank lines past the first between two paragraphs, and those at the start,
-- as empty paragraphs.
--
function mailtext.paragraphs(text, by_name, spaced)
  local out, lines, kind, blank = {}, {}, nil, 0

  local function add(style, words)
    out[#out + 1] = richtext.paragraph({ style = style, runs = runs_of(words) }, by_name, "Body")
  end

  local function flush()
    if #lines > 0 then add(kind, table.concat(lines, "\n")) end
    lines, kind = {}, nil
  end

  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    if line:match("^%s*$") then
      flush()
      blank = blank + 1
    else
      local quoted = line:match("^%s*>")
      local this = quoted and "Quote" or "Body"

      if spaced and blank > 0 then
        for _ = 1, #out == 0 and (blank + 1) // 2 or blank // 2 do add("Body", "") end
      end

      if kind and kind ~= this then flush() end

      kind, blank = this, 0
      lines[#lines + 1] = quoted and line:gsub("^%s*>%s?", "") or line
    end
  end

  flush()

  if #out == 0 then add("Body", "") end

  return out
end

-- The body as plain text. The line that says who wrote a quote stands
-- against it, as a reply has it.
function mailtext.text(body, by_name)
  local text = richhtml.text(body, { by_name = by_name })

  return (text:gsub("(wrote:)\n\n>", "%1\n>"))
end

-- The paragraph somebody else's words begin at: a forwarded message, or the
-- line over a quote. Nil when there is none.
function mailtext.others(body)
  for n, p in ipairs(body) do
    local words, after = richtext.plain(p), body[n + 1]

    if words:find("^%-%-%-%-%-+ Forwarded message") or (words:find("wrote:$") and after and after.style == "Quote") then
      return n
    end
  end
end

--
-- `body` with signature `old` changed for `new`, each of them text, a styled
-- body, or nil. A new
-- one goes at the foot, above somebody else's words. Returns the body and the
-- paragraph the change begins at, or nil when `old` was written over.
--
function mailtext.swap(body, old, new, by_name)
  local function of(text)
    if type(text) == "table" then return mailtext.body(text, by_name) or {} end
    return text and text ~= "" and mailtext.paragraphs(text, by_name, true) or {}
  end

  local was, put, at = of(old), of(new), nil

  if #was == 0 then
    at = mailtext.others(body) or #body + 1
  else
    for n = 1, #body - #was + 1 do
      local same = true

      for k, p in ipairs(was) do same = same and richtext.plain(body[n + k - 1]) == richtext.plain(p) end
      if same then at = n break end
    end

    if not at then return nil end
  end

  local out = {}

  for n = 1, at - 1 do out[n] = body[n] end
  for _, p in ipairs(put) do out[#out + 1] = p end
  for n = at + #was, #body do out[#out + 1] = body[n] end
  if #out == 0 then out = mailtext.paragraphs("", by_name) end

  return out, at
end

return mailtext
