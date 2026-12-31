-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Network's Connections page, as `docs/netadapters.html` draws it: one
-- sentence, the adapters in the order they are used, and what goes on top of
-- whichever is in use. The words are `connections.lua`'s.
--
--   local v = connview.new{ x =, y =, w =, h =, open = f, order = f }
--   v:show(page, order)        what `connections.page` returned, and the order
--
-- `open(id)` is called with the page a row leads to, and `order(kinds)` when a
-- row is dragged to another place or Use First is chosen.
-- kosmos: words network

local ui = use("/Kosmos/Libraries/ui.lua")
local connections = use("/Kosmos/Libraries/connections.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

local PADX, ROWH = 24, 58
local GRIP = 14                         -- before a row that can be dragged

local function grip(g, x, y, ink)
  for row = 0, 2 do
    for col = 0, 1 do g:fill(x + col * 5, y + row * 5, 2, 2, ink) end
  end
end

local function pill(g, right, y, h, r)
  local small = ui.type("small")
  local w = gfx.measure(r.word, small) + 20
  local used = r.word == "In use"
  local ground = r.word == "No internet" and (select(2, ui.warning_colours())) or used and theme.good or theme.mix(theme.sunken, theme.text, 60)
  local tall = 22

  g:fill_round(right - w, y + (h - tall) // 2, w, tall, ground, tall // 2)
  g:text(right - w + 10, y + (h - gfx.height(small)) // 2, r.word,
         used and theme.text_on or theme.text_dim, nil, small)
  return w
end

-- One row: a button to its page, and with `movable` a thing to drag.
local function row_view(owner, r, movable)
  local v = ui.view{ w = 0, h = ROWH }

  v.control, v.label, v.text = "button", r.name, r.name
  v.focusable = true
  v.row = r

  function v:press() owner.open(r.page) end

  function v:read() return r.line .. (r.word and " | " .. r.word or "") end

  function v:draw(g)
    local ink = r.dim and theme.text_dim or theme.text
    local x = 16
    local lh, uh = gfx.height("label"), gfx.height("ui")
    local ty = (self.h - lh - uh - 3) // 2

    if owner.dragging == self then
      g:fill_round(1, 1, self.w - 2, self.h - 2, theme.mix(theme.sunken, theme.accent, 200), L.card_r)
    end

    if movable then
      grip(g, x, (self.h - 12) // 2, theme.mix(theme.sunken, theme.text, 350))
      x = x + 7 + GRIP
    end

    g:line_icon(x, (self.h - 19) // 2, r.icon, r.dim and theme.text_dim or theme.accent, 19)
    x = x + 19 + 14

    local right = self.w - 16

    g:line_icon(right - 15, (self.h - 15) // 2, "forward", theme.text_dim, 15)
    right = right - 15 - 12

    if r.word then right = right - pill(g, right, 0, self.h, r) - 12 end

    g:text(x, ty, ui.fitted(r.name, right - x, "label"), ink, nil, "label")
    g:text(x, ty + lh + 3, ui.fitted(r.line, right - x, "ui"), theme.text_dim, nil, "ui")
  end

  -- A press that moves drags the row. One that does not opens its page.
  function v:mouse(action, x, y)
    if action == "press" then
      self.from = y
      owner.held = true
      return true
    end

    if not self.from then return false end

    if action == "move" then
      if movable and (owner.dragging == self or math.abs(y - self.from) > 6) then
        owner:drag(self, self.y + y)
      end
    elseif action == "release" then
      self.from, owner.held = nil, false

      if owner.dragging == self then owner:drop(self)
      elseif x >= 0 and x < self.w and y >= 0 and y < self.h then self:press() end
    end

    return true
  end

  function v:on_context(x, y)
    if not movable then return false end

    owner.win:open_menu((owner.win.origin_x or 0) + owner.x + self.x + x,
                        (owner.win.origin_y or 0) + owner.y + self.y + y,
                        { { text = "Use First", disabled = owner.kinds[1] == r.kind,
                            on_choose = function() owner.order(connections.first(owner.kinds, r.kind)) end },
                          { text = "Open", on_choose = function() owner.open(r.page) end } })
    return true
  end

  return v
end

function M.new(spec)
  local v = ui.view{ x = spec.x, y = spec.y, w = spec.w, h = spec.h }

  v.control, v.name = "networks", "Connections"
  v.win, v.open, v.order = spec.win, spec.open, spec.order
  v.kinds, v.rows = {}, {}
  v.PADX, v.ROWH = PADX, ROWH

  function v:show(page, kinds)
    if self.held then return end        -- nothing moves under the pointer

    self.page, self.kinds = page, kinds or self.kinds
    for i = #self.children, 1, -1 do self.children[i] = nil end

    local y = 20 + gfx.height(ui.type("page")) + 4 + gfx.height("ui") + 18

    self.order_at = y
    y = y + gfx.height("ui") + 8
    self.card_y, self.rows = y, {}

    for i, r in ipairs(page.rows) do
      local row = row_view(self, r, true)

      row.x, row.y, row.w = PADX, y, self.w - 2 * PADX
      self.rows[i] = row
      self:add(row)
      y = y + ROWH
    end

    self.card_h = y - self.card_y
    self.hint_y = y + 8
    y = self.hint_y + gfx.height("ui") + 18
    self.also_at = y
    y = y + gfx.height("ui") + 8
    self.also_y = y

    for _, r in ipairs{ { name = "VPN", icon = "shield", line = page.vpn, page = "vpn" },
                        { name = "Firewall", icon = "secure", line = page.firewall, page = "firewall" } } do
      local row = row_view(self, r, false)

      row.x, row.y, row.w = PADX, y, self.w - 2 * PADX
      self:add(row)
      y = y + ROWH
    end

    self.also_h = y - self.also_y
    self.win.dirty = true
  end

  -- The row follows the pointer, and the others make room.
  function v:drag(row, py)
    local at = math.max(1, math.min(#self.rows, (py - self.card_y) // ROWH + 1))
    local was

    self.dragging = row
    for i, r in ipairs(self.rows) do was = r == row and i or was end

    if was ~= at then
      table.remove(self.rows, was)
      table.insert(self.rows, at, row)
      for i, r in ipairs(self.rows) do r.y = self.card_y + (i - 1) * ROWH end
    end

    self.win.dirty = true
  end

  function v:drop(row)
    local kinds, met = {}, {}

    self.dragging = nil

    for _, r in ipairs(self.rows) do
      if not met[r.row.kind] then kinds[#kinds + 1] = r.row.kind end
      met[r.row.kind] = true
    end

    -- A kind with no row keeps its place after the ones shown.
    for _, k in ipairs(self.kinds) do
      if not met[k] then kinds[#kinds + 1] = k end
    end

    self.win.dirty = true
    if table.concat(kinds, " ") ~= table.concat(self.kinds, " ") then self.order(kinds) end
  end

  function v:draw(g)
    g:fill(0, 0, self.w, self.h, "window")

    local p = self.page

    if not p then
      g:text(PADX, 20, "Looking…", theme.text_dim, nil, "ui")
      return
    end

    local big = ui.type("page")
    local w = self.w - 2 * PADX

    g:text(PADX, 20, ui.fitted(p.say, w, big), theme.text, nil, big)
    g:text(PADX, 20 + gfx.height(big) + 4, ui.fitted(p.more, w, "ui"), theme.text_dim, nil, "ui")

    local function card(y, h)
      if h <= 0 then return end

      g:fill_round(PADX, y, w, h, theme.sunken, L.card_r)
      g:frame_round(PADX, y, w, h, theme.line_soft, L.card_r)
      for at = y + ROWH, y + h - 1, ROWH do g:fill(PADX + 1, at, w - 2, 1, theme.line_soft) end
    end

    card(self.card_y, self.card_h)
    card(self.also_y, self.also_h)

    if #self.rows > 0 then
      g:text(PADX + 2, self.order_at, "Used in this order", theme.text_dim, nil, "ui")
      g:text(PADX + 2, self.hint_y, #self.rows > 1
             and "Kosmos uses the first one that works. Drag to change the order."
             or "Plug in another adapter to see it here.", theme.text_dim, nil, "ui")
    end

    g:text(PADX + 2, self.also_at, "On top of the one in use", theme.text_dim, nil, "ui")
  end

  -- The page as words, for an automation and a suite.
  function v:read()
    if not self.page then return "Looking" end

    local out = { self.page.say, self.page.more }

    for i, r in ipairs(self.page.rows) do
      out[#out + 1] = ("%d %s | %s | %s"):format(i, r.name, r.line, r.word)
    end

    out[#out + 1] = "VPN | " .. self.page.vpn
    out[#out + 1] = "Firewall | " .. self.page.firewall
    return table.concat(out, "\n")
  end

  return v
end

return M
