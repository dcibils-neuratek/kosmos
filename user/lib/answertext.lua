-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A model's answer laid out as it grows: headings, lists, bold and code read
-- from its Markdown, in lines a selection can go through
-- (`docs/xavierclient.md`, L4).
--
--   local a = answertext.new(ui)
--   a:set(text, room)                  -- again at every few words; only the end is laid again
--   a.h                                -- how tall it is
--   a:draw(g, sel, x, y, hidden)       -- through a `ui.selection`; answers the last line's x and y
--   a.blocks                           -- the code in it: { x, y, w, h, text }, as last drawn

local markdown = use("/Kosmos/Libraries/markdown.lua")

local answertext = {}

-- Runs of indented lines a model wrote as code without a fence, fenced. A
-- line indented under a list is the list's.
function answertext.fenced(text)
  local out, in_fence, in_run, in_list = {}, false, false, false

  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    local mark = line:match("^%s*[%-%*%+]%s") or line:match("^%s*%d+[.)]%s")
    local blank = not line:find("%S")

    if line:match("^%s*```") then
      if in_run then out[#out + 1], in_run = "```", false end
      in_fence = not in_fence
    elseif not in_fence then
      local code = line:match("^  ") and not blank and not mark and not in_list

      if code and not in_run then out[#out + 1], in_run = "```", true end
      if not code and in_run then out[#out + 1], in_run = "```", false end
      if mark then in_list = true elseif not blank and not line:match("^%s") then in_list = false end
    end

    out[#out + 1] = line
  end

  if in_run then out[#out + 1] = "```" end
  return table.concat(out, "\n")
end

-- How much of `text`, from `from`, will not change as it grows: up to its
-- last blank line outside code.
function answertext.settled(text, from)
  local at, good, open = from, from - 1, false

  while true do
    local stop = text:find("\n", at, true)

    if not stop then return good end

    local line = text:sub(at, stop - 1)

    if line:match("^%s*```") then open = not open
    elseif not open and not line:find("%S") then good = stop end
    at = stop + 1
  end
end

function answertext.new(ui)
  local theme = ui.theme
  local a = { lines = {}, blocks = {}, h = 0 }
  local kept, done, text, room = {}, 0, nil, 0

  local FACES = { body = "text", bold = ui.sized("text", nil, "bold"), italic = ui.sized("text", nil, "italic"),
                  bolditalic = ui.sized("text", nil, "bolditalic"), code = "mono", link = "text",
                  h1 = ui.type("page"), h2 = ui.type("page"), h3 = "heading" }
  local LH, MONO, SMALL = gfx.height("text"), gfx.height("mono") + 4, gfx.height("ui")

  -- A line of words and its spans, wrapped into rows of pieces.
  local function wrap(out, words, info, base, left, mark)
    local face_at = {}

    for _, sp in ipairs(info.spans or {}) do
      for i = sp[1], sp[2] do face_at[i] = sp[3] end
    end

    local row = { pieces = {}, h = 0 }
    local x = left

    if mark then row.pieces[1] = { x = left - 16, s = mark, face = "text", dim = true } end

    local function put(s, face, what)
      local last = row.pieces[#row.pieces]
      local w = gfx.measure(s, face)

      if last and last.face == face and last.what == what and not last.dim then
        last.s = last.s .. s
      else
        row.pieces[#row.pieces + 1] = { x = x, s = s, face = face, what = what }
      end

      row.h = math.max(row.h, gfx.height(face))
      x = x + w
    end

    -- A word is what stands between spaces, in as many faces as it has.
    for from, word in words:gmatch("()(%S+%s*)") do
      local parts, w, bare = {}, 0, #word:match("^%S+")
      local i = 1

      while i <= #word do
        local what, j = face_at[from + i - 1], i

        while j < #word and face_at[from + j] == what do j = j + 1 end

        local face = base ~= "body" and FACES[base] or FACES[what] or FACES.body

        parts[#parts + 1] = { word:sub(i, j), face, what }
        w = w + gfx.measure(word:sub(i, math.min(j, bare)), face)
        i = j + 1
      end

      if x + w > room and x > left then
        row.goes_on = true
        out[#out + 1] = row
        row, x = { pieces = {}, h = 0 }, left
      end

      for _, p in ipairs(parts) do put(p[1], p[2], p[3]) end
    end

    if row.h == 0 then row.h = LH end
    out[#out + 1] = row
  end

  local function lay(source)
    local out = {}
    local words, infos = markdown.page(answertext.fenced(source))
    local block, n = nil, 0
    local name = {}

    -- The language each fence names, in order.
    local opened = false
    for line in source:gmatch("[^\n]+") do
      local lang = line:match("^%s*```%s*([%w+#%-]*)")

      if lang then
        if not opened then name[#name + 1] = lang end
        opened = not opened
      end
    end

    local blocks = 0

    for line in (words .. "\n"):gmatch("([^\n]*)\n") do
      n = n + 1

      local info = infos[n] or { kind = "para" }
      local kind = info.kind

      if kind == "code" then
        if not block then
          blocks = blocks + 1
          block = { code = true, first = true, h = SMALL + 12, name = name[blocks] or "", text = {} }
          out[#out + 1] = block
        end

        block.text[#block.text + 1] = line
        out[#out + 1] = { code = block, h = MONO, whole = line,
                          pieces = { { x = 12, s = ui.fitted(line, room - 24, "mono"), face = "mono" } } }
      else
        if block then
          out[#out].h, out[#out].foot = MONO + 8, 8
          block = nil
        end

        if kind == "blank" then out[#out + 1] = { gap = true, h = LH // 2 }
        elseif kind == "rule" then out[#out + 1] = { rule = true, h = 9 }
        elseif kind == "item" or kind == "check" then
          local mark = kind == "check" and (info.checked and "\u{2713}" or "\u{25a1}") or "\u{2022}"

          wrap(out, line, info, "body", 20 + 18 * (info.level or 0), mark)
        elseif kind == "number" then
          wrap(out, line, info, "body", 4 + 18 * (info.level or 0))
        elseif kind == "quote" then
          wrap(out, line, info, "body", 14)
          out[#out].quote = true
        else
          wrap(out, line, info, kind:match("^h[123]$") or (kind:match("^h%d$") and "bold") or "body", 0)
        end
      end
    end

    if block then out[#out].h, out[#out].foot = MONO + 8, 8 end
    return out
  end

  function a:set(now, width)
    if now == text and width == room then return end

    if width ~= room or not text or now:sub(1, done) ~= text:sub(1, done) then kept, done = {}, 0 end
    text, room = now, width

    local upto = answertext.settled(text, done + 1)

    if upto > done then
      local part = text:sub(done + 1, upto)

      if part:find("%S") then
        for _, l in ipairs(lay((part:gsub("%s+$", "")))) do kept[#kept + 1] = l end
        kept[#kept + 1] = { gap = true, h = LH // 2 }
      end

      done = upto
    end

    self.lines = table.move(kept, 1, #kept, 1, {})

    local rest = text:sub(done + 1)

    if rest:find("%S") then
      for _, l in ipairs(lay(rest)) do self.lines[#self.lines + 1] = l end
    end

    while #self.lines > 0 and self.lines[#self.lines].gap do self.lines[#self.lines] = nil end

    self.h = 0
    for _, l in ipairs(self.lines) do self.h = self.h + l.h end
  end

  function a:draw(g, sel, x, y, hidden)
    local edge, end_y = x, y

    self.blocks = {}

    for i, l in ipairs(self.lines) do
      if l.first then
        local h = l.h

        for k = i + 1, #self.lines do
          if self.lines[k].code ~= l then break end
          h = h + self.lines[k].h
        end

        self.blocks[#self.blocks + 1] = { x = x, y = y, w = room, h = l.h, text = table.concat(l.text, "\n") }

        if not hidden then
          g:fill_round(x, y, room, h, theme.mix(theme.sunken, theme.text, 40), theme.radius.control)
          g:frame_round(x, y, room, h, theme.line, theme.radius.control)
          g:fill(x, y + l.h - 5, room, 1, theme.line)
          g:text(x + 10, y + 3, l.name:gsub("^%l", string.upper), theme.text_dim, nil, "ui")
          g:text(x + room - 10 - gfx.measure("Copy", "ui"), y + 3, "Copy", theme.text_dim, nil, "ui")
        end
      elseif l.rule and not hidden then
        g:fill(x, y + 4, room, 1, theme.line)
      elseif l.quote and not hidden then
        g:fill(x, y, 3, l.h, theme.line)
      end

      local after = self.lines[i + 1]

      for n, p in ipairs(l.pieces or {}) do
        local last = n == #l.pieces
        local ink = p.dim and theme.text_dim or p.what == "link" and theme.accent or theme.text

        sel:put(g, x + p.x, y + l.h - (l.foot or 0) - gfx.height(p.face), p.s, ink, nil, p.face, nil,
                { hidden = hidden, whole = l.whole, goes_on = last and l.goes_on or nil,
                  join = p.dim and " " or not last and "" or after and after.gap and "\n\n" or nil })
        edge, end_y = x + p.x + gfx.measure(p.s, p.face), y
      end

      y = y + l.h
    end

    return edge, end_y
  end

  return a
end

return answertext
