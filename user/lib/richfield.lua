-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Styled text as a control: a box to write in with bold, italic, underline
-- and a link over it. Mail Settings writes signatures in it.
--
--   local richfield = use("/Kosmos/Libraries/richfield.lua")
--   local f = richfield.new(ui, { w = 300, h = 80, body = body, styles = styles, by_name = by_name,
--                                 name = "Text 1", on_change = fn, on_link = fn })
--   f:body()                 a `richtext` body
--   f:text()                 the same as plain text
--   f:words()                what a link would go on: two places and its address
--   f:link(a, b, address)    a link there; false takes it off
--   f:close()                its surface given back
--
-- `on_link(f)` is called by the link button. Return starts a line; in a list
-- it starts an item. A script reads and writes the plain text by `name`.

local richfield = {}

local keys = use("/Kosmos/Libraries/keys.lua")
local richview = use("/Kosmos/Libraries/richview.lua")
local mailtext = use("/Kosmos/Libraries/mailtext.lua")

local TOOLS = { { "bold", "bold", "Bold" }, { "italic", "italic", "Italic" },
                { "underline", "underline", "Underline" }, { "link", "link", "Link" } }
local TOOL, BORDER = 26, 1

local made = 0

function richfield.new(ui, o)
  local f = ui.view{ x = 0, y = 0, w = o.w or 300, h = (o.h or 80) + TOOL + 4 }
  local box = ui.view{ x = 0, y = TOOL + 4, w = f.w, h = o.h or 80 }
  local page, tools = nil, {}

  made = made + 1

  local lent = "richfield-" .. made

  page = richview.new(ui, { body = o.body, styles = o.styles, by_name = o.by_name, w = box.w - 2 * BORDER,
                            h = box.h - 2 * BORDER, inset_x = 8, inset_y = 5, ground = ui.theme.sunken,
                            on_change = function() if o.on_change then o.on_change(f) end end })

  box.focusable, box.control, box.name = true, "text", o.name

  function box:draw(g)
    local look = page:look()

    for what, b in pairs(tools) do b.ground = look[what] and ui.theme.line_soft or nil end

    page.focused, page.ground = self.focused == true, ui.theme.sunken

    local band = page:render()
    local w, h = band:size()

    ui.lend_picture(lent, band)
    g:sunken(0, 0, self.w, self.h, "sunken")
    g:lent(BORDER, BORDER, w, h, lent, w, h)
    if self.focused then g:frame_round(0, 0, self.w, self.h, "accent", ui.theme.radius.control) end
  end

  function box:key(c)
    local k, mods = keys.parts(c)

    if k == keys.TAB and mods == 0 then return false end
    if mods == 0 and (k == keys.ENTER or k == 10) and not page:look().list then
      c = keys.with(keys.ENTER, keys.SHIFT)
    end

    return page:key(c)
  end

  function box:edit(kind) return page:edit(kind) end
  function box:mouse(action, x, y) return page:mouse(action, x - BORDER, y - BORDER) end

  function box:wheel(n)
    if page:tall() <= page.h then return false end
    return page:wheel(n)
  end

  function box:content() return f:text() end

  -- Text in place of what is chosen, its lines kept.
  function box:insert(text)
    local first = true

    for line in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
      if not first then page.ed:line_break() end
      page.ed:type(line)
      first = false
    end
  end

  for i, t in ipairs(TOOLS) do
    local b = ui.iconbutton{ x = (i - 1) * (TOOL + 4), y = 0, icon = t[2], name = t[3] .. " " .. (o.name or ""),
      on_click = function()
        local _, _, win = box:in_window()

        if win then win:focus_on(box) end
        if t[1] ~= "link" then page:toggle(t[1])
        elseif o.on_link then o.on_link(f) end
      end }

    b.focusable = false
    tools[t[1]] = b
    f:add(b)
  end

  f:add(box)
  f.box = box

  function f:body() return page:body() end
  function f:text() return (mailtext.text(page:body(), page.by_name):gsub("%s+$", "")) end

  function f:words() return page:words() end
  function f:link(a, b, address) page:link(a, b, address) end

  -- The link's own words typed at the caret, when there are none to link.
  function f:link_new(words, address)
    local at = page.ed.caret

    page.ed:type(words)
    page:link(at, page.ed.caret, address)
  end

  function f:close()
    ui.lend_picture(lent, nil)
    page:close()
  end

  return f
end

return richfield
