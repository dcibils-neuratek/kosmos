-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/text: words to read, for `preview.lua`.
--
-- Markdown is a page with its marks taken out (`markdown.page`), plain text
-- the same page as it is, and code its lines, numbered and in its colours.
-- A drag selects, and the window's Copy copies.

local ui       = use("/Kosmos/Libraries/ui.lua")
local docview  = use("/Kosmos/Libraries/docview.lua")
local markdown = use("/Kosmos/Libraries/markdown.lua")

local LEAST, MOST = 0.5, 3      -- the text's scale
local LONGEST = 512 * 1024      -- a longer file is not laid out here
local LANGUAGES = { lua = "lua", c = "c", h = "c" }
local FOLLOW = { "left", "right", "top", "bottom" }

local viewer = {}

local function counted(n, word)
  local said = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")

  return ("%s %s%s"):format(said, word, n == 1 and "" or "s")
end

function viewer.open(view, path, _, place)
  if ((view.attrs or {}).size or 0) > LONGEST then return nil, "too long to show here" end

  local body, why = fs.read(path)

  if type(body) ~= "string" then return nil, "it would not open: " .. tostring(why or "not text") end

  local scale = 1
  local code = view.kind == "code"
  local page

  local function px()
    local face = ui.theme.fonts[code and "mono" or "ui"]

    return math.max(6, math.floor((face and face.px or 16) * scale + 0.5))
  end

  if code then
    page = ui.editor{ x = 0, y = 0, w = view.w, h = view.h, follow = FOLLOW, text = body,
                      read_only = true, plain = true, inset = { 6, 8 },
                      code = LANGUAGES[path:lower():match("%.(%w+)$") or ""],
                      face = function() return ui.sized("mono", px()) end }
  else
    local style

    if view.kind == "markdown" then
      local infos

      body, infos = markdown.page(body)
      style = markdown.style(infos)
    end

    page = docview.new(ui, { x = 0, y = 0, w = view.w, h = view.h, follow = FOLLOW, text = body,
                             read_only = true, faces = docview.faces(ui, px), headings = 6,
                             style = style,
                             on_link = function(address)
                               if view.on_link then view.on_link(address) end
                             end })
  end

  -- The view that holds it has the keyboard.
  page.focusable = false
  view:add(page)

  local o = { facts = { code and counted(#page.lines, "line") or counted(page:words(), "word") } }
  local wheel = page.wheel

  function page:wheel(n, x, y, mods) return view:wheel(n, x, y, mods) end

  -- Where it is: the line at the top.
  function o:place() return code and page.top or page:top_line() end

  function o:to(n)
    if code then page.top, page.followed = math.max(1, n), page.buf.cy else page:to_line(n) end
  end

  function o:scroll(by)
    if code then
      local lines = by // gfx.height(ui.sized("mono", px()))

      self:to(page.top + (by < 0 and math.min(-1, lines) or math.max(1, lines)))
    else
      page.scroll, page.followed = page.scroll + by, true
    end

    return true
  end

  function o:wheel(n) return wheel(page, n) end
  function o:zoom() return scale, false end

  function o:zoom_to(to)
    local at = self:place()

    scale = math.max(LEAST, math.min(MOST, to or 1))
    self:to(at)
  end

  function o:edit(kind) return page:edit(kind) end

  function o:can_edit(kind)
    return kind == "selectall" or kind == "copy" and page:selected() ~= nil
  end

  local hits, now = {}, 0       -- code's matches, and which is current

  local function choose(i)
    now = i
    if hits[i] then page:select_range(hits[i][1], hits[i][2], hits[i][3]) end
  end

  -- Finds `needle` from the line at the top, or stops finding for nil.
  function o:find(needle)
    if not code then
      page:find(needle)
      return
    end

    local first = page.top

    page:show_found(needle)
    hits, now = page.buf:matches(needle), 0
    if #hits == 0 then return end

    local i = 1

    while i < #hits and hits[i][1] < first do i = i + 1 end
    choose(hits[i][1] >= first and i or 1)
  end

  function o:step_match(by)
    if not code then page:step_match(by) return end
    if #hits > 0 then choose((now - 1 + by) % #hits + 1) end
  end

  -- Which match is current, how many there are, whether all are found, and
  -- whether there are words at all.
  function o:matches()
    if code then return now, #hits, true, true end
    return page.current or 0, page:match_count(), true, true
  end

  function o:draw() end
  function o:close() view:remove(page) end

  if place then o:to(math.floor(place)) end

  return o
end

return viewer
