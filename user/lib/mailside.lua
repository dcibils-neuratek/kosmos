-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's mailboxes column (`docs/mailrework.md` R1): All Inboxes and
-- Flagged, then each account's heading and its mailboxes, their unread
-- counts, scrolled when Gmail's labels are more than the window holds.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

return function(_ENV)

  side_rows, side_heads = {}, {}

  -- How far the sidebar is turned down, in pixels, and how tall all of it
  -- is: Gmail's labels are more than a window holds.
  side_scroll, side_total = 0, 0
  said_side = nil

  side_dots = {}

  function draw_sidebar(s)
    side_rows, side_heads, side_dots = {}, {}, {}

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
      -- An account's heading: its name, "Lena", and when it is not well a
      -- dot at the right, red for an error, which says why when pressed.
      local words = a.name or a.address
      local ill = a.state == "error"

      if y + 8 >= L.head then
        side_heads[#side_heads + 1] = { x = 8, y = y + 4, w = SIDE_W - 16, h = gfx.height("label") + 8, account = a }
        s:text(16, y + 8, ui.fitted(words, SIDE_W - 32 - (ill and 20 or 0), "label"), theme.text_dim,
               nil, "label")

        if ill then
          local dy = y + 8 + gfx.height("label") // 2

          s:disc(SIDE_W - 22, dy, 4, theme.bad)
          side_dots[#side_dots + 1] = { x = SIDE_W - 32, y = dy - 10, w = 20, h = 20, account = a }
        end
      end

      y = y + 8 + gfx.height("label") + 6

      for _, b in ipairs(a.boxes) do box_row(a, b) end

      y = y + 10
    end

    side_total = y + side_scroll - L.head

    -- Where the first mailboxes are, for whoever drives Mail from outside.
    local where = {}

    for i = 1, math.min(16, #side_rows) do
      local r = side_rows[i]

      where[#where + 1] = ("%s %d,%d"):format(r.box.use or "box", r.x + 40, r.y + r.h // 2)
    end

    where = table.concat(where, " ")

    if where ~= said_side then
      said_side = where
      print("mail: side " .. where)
    end
  end

  --
  -- **The right button on a mailbox** (`docs/mailrework.md` R3): Get Mail,
  -- and Mark All as Read - its messages read from its index on the worker,
  -- as a mailbox is opened, and `maild` asked once with every unread UID.
  -- New Folder on any of them, and Rename and Move to Trash on a folder of
  -- the person's own (`mailfolder.lua`). A POP3 account has no folders.
  --
  function mark_box_read(a, b)
    if not (a and b and b.folder) or b.virtual then return end

    win:ask(READ_FOLDERS, { folders = { b.folder }, seed = { [b.folder] = true } }, function(answer)
      local got = answer and answer[1]
      local uids = {}

      for _, e in ipairs(got and got.index or {}) do
        local path = ("%s/%d.eml"):format(b.folder, e.uid)
        local f = facts[path]

        if not (f and f.seen) and not e.seen then
          uids[#uids + 1] = e.uid
          if f then f.seen = true end
          fs.setattr(path, { seen = true })
        end
      end

      if #uids > 0 then
        ask{ type = "flag", account = a.address, mailbox = b.name, uids = uids, flag = "seen", on = true }
      end

      b.unseen = 0
      print(("mail: %d marked as read in %s"):format(#uids, tostring(b.label)))
    end, "mark read")
  end

  -- An account's dot pressed: why it is not well, and Get Mail to try
  -- again.
  function press_side_dot(x, y)
    for _, d in ipairs(side_dots) do
      if pk.inside(d, x, y) then
        local a = d.account

        menu_at(d.x, d.y + d.h, {
          { text = tostring(a.why or "Not signed in"), heading = true },
          { text = "Get Mail", on_choose = function() ask{ type = "sync" } end },
        }, "account")
        print(("mail: %s is not well: %s"):format(tostring(a.address), tostring(a.why)))
        return true
      end
    end

    return false
  end

  function mailbox_items(a, b)
    local items = { { text = "Get Mail", on_choose = function() ask{ type = "sync" } end } }

    if b and not b.virtual then
      items[#items + 1] = { text = "Mark All as Read", on_choose = function() mark_box_read(a, b) end }
    end

    if a and a.kind ~= "pop3" then
      items[#items + 1] = { separator = true }
      items[#items + 1] = { text = "New Folder\u{2026}", on_choose = function() open_folder_sheet("new", a, b) end }
    end

    if a and a.kind ~= "pop3" and b and not (b.use or b.virtual) then
      items[#items + 1] = { text = "Rename\u{2026}", on_choose = function() open_folder_sheet("rename", a, b) end }
      items[#items + 1] = { text = "Move to Trash\u{2026}", disabled = not (a.gmail or box_for(a, "trash")),
                            on_choose = function() open_folder_sheet("trash", a, b) end }
    end

    return items
  end

  function context_on_side(x, y)
    if not sidebar then return false end

    for _, rows in ipairs({ side_rows, side_heads }) do
      for _, r in ipairs(rows) do
        if pk.inside(r, x, y) then
          menu_at(x, y, mailbox_items(r.account, r.box), "mailbox")
          return true
        end
      end
    end

    return false
  end
end
