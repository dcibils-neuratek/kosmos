-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's mailboxes column (`docs/mailrework.md` R1): All Inboxes and
-- Flagged, then each account's heading and its mailboxes, their unread
-- counts, scrolled when Gmail's labels are more than the window holds.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

return function(_ENV)

  said_side = nil

  side = ui.sidebar{ name = "Mailboxes", x = 0, y = L.head + 8, w = SIDE_W - 1, h = 100, pitch = 31 }
  win:add(side)

  -- The row a mailbox is: `a` its account, nil for All Inboxes and Flagged.
  local function box_id(a, b)
    return (a and a.address or "") .. "\n" .. tostring(b.name or b.use)
  end

  local function box_item(a, b)
    return { id = box_id(a, b), name = b.label or b.title or b.name, icon = USE_ICON[b.use] or "folder",
             indent = 16 * math.min(3, b.depth or 0), note = (b.unseen or 0) > 0 and b.unseen or nil,
             again = true, account = a, box = b }
  end

  -- All Inboxes, with what is unread in every Inbox, and Flagged; then each
  -- account's name, with a red dot when it is not well, and its mailboxes.
  local function side_items()
    local items, unseen = {}, 0

    for _, a in ipairs(accounts) do
      local inbox = box_for(a, "inbox")

      unseen = unseen + (inbox and inbox.unseen or 0)
    end

    VIRTUAL.inboxes.unseen = unseen
    items[1], items[2] = box_item(nil, VIRTUAL.inboxes), box_item(nil, VIRTUAL.flagged)

    for _, a in ipairs(accounts) do
      items[#items + 1] = { gap = true }
      items[#items + 1] = { heading = true, id = a.address, name = a.name or a.address, account = a,
                            dot = a.state == "error" and "bad" or nil }

      for _, b in ipairs(a.boxes) do items[#items + 1] = box_item(a, b) end
    end

    return items
  end

  local function item_of(id)
    for _, it in ipairs(side.items) do
      if it.id == id then return it end
    end
  end

  function side:on_select(id)
    local it = item_of(id)

    if it then open_box(it.account, it.box) end
  end

  -- An account's dot pressed: why it is not well, and Get Mail to try again.
  function side:on_action(id)
    local a = item_of(id).account
    local x, y = self:action_at(id)

    menu_at(self.x + x, self.y + y + 10, {
      { text = tostring(a.why or "Not signed in"), heading = true },
      { text = "Get Mail", on_choose = function() ask{ type = "sync" } end },
    }, "account")
    print(("mail: %s is not well: %s"):format(tostring(a.address), tostring(a.why)))
  end

  -- The row of the sidebar at a point of the window, or nil.
  function side_item(x, y)
    if not sidebar or x >= SIDE_W or y < side.y or y >= side.y + side.h then return nil end

    return (side:item_at(y - side.y))
  end

  -- Tells the log where the first mailboxes in view are, for the suites.
  local function tell_side()
    local where = {}

    for _, it in ipairs(side.items) do
      local y, h = side:row_of(it.id)

      if it.box and y >= 0 and y + h <= side.h and #where < 16 then
        where[#where + 1] = ("%s 48,%d"):format(it.box.use or "box", side.y + y + h // 2)
      end
    end

    where = table.concat(where, " ")

    if where ~= said_side then
      said_side = where
      print("mail: side " .. where)
    end
  end

  function draw_sidebar(s)
    side.hidden = not sidebar
    if not sidebar then return end

    side.h = H - STAT - side.y
    side.items = side_items()
    side.selected = current and box_id(not current.box.virtual and current.account or nil, current.box)

    s:fill(0, L.head, SIDE_W, H - STAT - L.head, theme.window)
    s:fill(SIDE_W - 1, L.head, 1, H - STAT - L.head, theme.line_soft)
    ui.paint_view(side, s, side.x, side.y)
    tell_side()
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
    local it = side_item(x, y)

    if not it then return false end

    menu_at(x, y, mailbox_items(it.account, it.box), "mailbox")
    return true
  end
end
