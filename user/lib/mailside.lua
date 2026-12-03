-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's mailboxes column (`docs/mailrework.md` R1): All Inboxes and
-- Flagged, then each account's heading and its mailboxes, their unread
-- counts, scrolled when Gmail's labels are more than the window holds.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

return function(_ENV)

  side_rows = {}

  -- How far the sidebar is turned down, in pixels, and how tall all of it
  -- is: Gmail's labels are more than a window holds.
  side_scroll, side_total = 0, 0
  said_side = nil

  function draw_sidebar(s)
    side_rows = {}

    if not sidebar then return end

    s:fill(0, L.head, SIDE_W, H - STAT - L.head, theme.window)
    s:fill(SIDE_W - 1, L.head, 1, H - STAT - L.head, theme.line_soft)

    local y = L.head + 10 - side_scroll

    -- One mailbox's row: its picture, its name, its unread count.
    local function box_row(a, b)
      local on = current and current.box == b
                 or current and a and current.account and not current.box.virtual
                    and current.account.address == a.address and current.box.name == b.name
      local h = 32

      -- Only a row wholly in the column is drawn, or pressed.
      if y < L.head or y + h > H then
        y = y + h + 2
        return
      end

      if on then s:fill_round(8, y, SIDE_W - 16, h, theme.line_soft, 7) end

      local inset = 16 * math.min(3, b.depth or 0)

      pk.icon(s, USE_ICON[b.use] or "folder", 18 + inset, y + (h - 15) // 2,
              on and theme.accent or theme.text_dim)
      s:text(18 + inset + 15 + 10, y + (h - gfx.height()) // 2,
             ui.fitted(b.label or b.title or b.name, SIDE_W - 110 - inset, "ui"),
             theme.text, nil, "ui")

      if (b.unseen or 0) > 0 then
        local n = tostring(b.unseen)

        s:text(SIDE_W - 18 - gfx.measure(n), y + (h - gfx.height()) // 2, n,
               on and theme.text or theme.text_dim, nil, "ui")
      end

      side_rows[#side_rows + 1] = { x = 8, y = y, w = SIDE_W - 16, h = h, account = a, box = b }
      y = y + h + 2
    end

    -- **All Inboxes and Flagged first** (M8), over every account, as drawn:
    -- All Inboxes counting what is unread in each Inbox.
    if #accounts > 0 then
      local unseen = 0

      for _, a in ipairs(accounts) do
        local inbox = box_for(a, "inbox")

        unseen = unseen + (inbox and inbox.unseen or 0)
      end

      VIRTUAL.inboxes.unseen = unseen
      box_row(nil, VIRTUAL.inboxes)
      box_row(nil, VIRTUAL.flagged)
      y = y + 10
    end

    for _, a in ipairs(accounts) do
      -- An account's heading: its name, "Lena".
      local words = a.name or a.address

      if y + 8 >= L.head then
        s:text(16, y + 8, ui.fitted(words, SIDE_W - 32, "label"), theme.text_dim, nil, "label")
      end

      y = y + 8 + gfx.height("label") + 6

      if a.state == "error" then
        if y >= L.head then
          s:text(16, y, ui.fitted(tostring(a.why), SIDE_W - 32, "ui"), theme.text_dim, nil, "ui")
        end

        y = y + gfx.height("ui") + 4
      end

      for _, b in ipairs(a.boxes) do box_row(a, b) end

      y = y + 10
    end

    side_total = y + side_scroll - L.head

    -- Where the first mailboxes are, for whoever drives Mail from outside.
    local where = {}

    for i = 1, math.min(6, #side_rows) do
      local r = side_rows[i]

      where[#where + 1] = ("%s %d,%d"):format(r.box.use or "box", r.x + 40, r.y + r.h // 2)
    end

    where = table.concat(where, " ")

    if where ~= said_side then
      said_side = where
      print("mail: side " .. where)
    end
  end
end
