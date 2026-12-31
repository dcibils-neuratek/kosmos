-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's folder sheet (`docs/mailrework.md` R3): New Folder, Rename, and Move
-- to Trash asked first. `maild` does each at the server, and the sheet stays,
-- with the server's own words when it refuses, until it is done.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

local names = use("/Kosmos/Libraries/mailnames.lua")

return function(_ENV)

  folder_sheet = nil

  local ACTS = { new = "Create", rename = "Rename", trash = "Move to Trash" }
  local asked = 0
  local heard = {}                  -- by account, the last answer taken

  local function heading(act, b)
    if act == "rename" then return ("Rename %s"):format(b.label) end
    if act == "trash" then return ("Move %s to the Trash?"):format(b.label) end

    return b and ("New Folder in %s"):format(b.label) or "New Folder"
  end

  -- What goes with a folder, said before it goes.
  local function going(a, b)
    local inside = #names.below(a.boxes, b) - 1
    local with = inside > 0 and (" and the %s in it"):format(inside == 1 and "folder" or inside .. " folders") or ""

    if a.gmail then return ("This deletes this folder%s. The messages stay in All Mail."):format(with) end

    return ("The messages in this folder%s go to the Trash."):format(with)
  end

  local function close_folder_sheet()
    if folder_sheet then folder_sheet.view:close() end
    folder_sheet = nil
  end

  -- `act` on `b`: "new" makes a folder inside it, or at the top when it is a
  -- mailbox with a use of its own, or nil.
  function open_folder_sheet(act, a, b)
    if act == "new" and b and b.use then b = nil end

    local f = { act = act, account = a.address, box = b }
    local s = ui.sheet{ title = heading(act, b), w = 400 }
    local note = act == "trash" and going(a, b) or tostring(a.name or a.address)

    if act ~= "trash" then
      f.field = s:line(ui.field{ hint = "Name", name = "Name", text = act == "rename" and names.leaf(a.boxes, b) or "",
                                 on_change = function() f.said = nil end,
                                 on_enter = function() folder_go() end })
    end

    s:line(sheet_note(400 - 36, 3, function()
      if f.said then return f.said, "bad" end
      return f.waiting and "Asking the server\u{2026}" or note
    end))
    s:foot{ { ACTS[act], function() folder_go() end, act ~= "trash", stop = act == "trash" },
            { "Cancel", close_folder_sheet } }

    folder_sheet, f.view = f, win:add(s)

    if f.field then
      win:focus_on(f.field)
      f.field:edit("selectall")
    end

    print(("mail: folder sheet %s %s"):format(act, b and b.title or a.address))
  end

  -- `words`, without the code a server puts before its own.
  local function says(words)
    words = words:gsub("%[[%u%d%-]+%]%s*", ""):gsub("^%l", string.upper)
    folder_sheet.said, folder_sheet.waiting = words, nil
    print("mail: folder sheet says " .. words)
  end

  function folder_go()
    local f = folder_sheet

    if not f or f.waiting then return end

    local a = account_of(f.account)

    if not a then return close_folder_sheet() end

    if f.field then
      local _, why = names[f.act == "new" and "inside" or "beside"](a.boxes, f.box, f.field.text)

      if why then return says(why) end
    end

    asked = asked + 1
    f.waiting, f.said = ("%d-%d"):format(sys.ticks(), asked), nil

    win:ask(ASK_MAILD, { { type = "folder", act = f.act, account = f.account, id = f.waiting,
                           mailbox = f.box and f.box.name, name = f.field and f.field.text } },
            function(refused, why)
              if folder_sheet == f and (not refused or refused[1]) then
                says(refused and refused[1]:gsub("^folder: ", "") or tostring(why))
              end
            end, "folder")
  end

  -- What `maild` says of a folder asked for: the sheet put away, or why it was
  -- refused. The mailbox shown is followed to its new name.
  function folder_heard()
    for _, a in ipairs(accounts) do
      local f = a.folder

      if f and heard[a.address] ~= f.id then
        heard[a.address] = f.id

        if folder_sheet and folder_sheet.waiting == f.id then
          if f.ok then close_folder_sheet() else says(f.why or "The server refused.") end
        end

        if f.ok and f.was and current and current.account and current.account.address == a.address
           and current.box.name == f.was then
          local b = f.name and box_of(a, f.name) or not box_of(a, f.was) and box_for(a, "inbox")

          if b then open_box(a, b) end
        end
      end
    end
  end

  function draw_folder_sheet(s)
    if not folder_sheet then return end

    folder_sheet.view.buttons[ACTS[folder_sheet.act]].disabled = folder_sheet.waiting ~= nil
    win:paint_sheet(s)
  end
end
