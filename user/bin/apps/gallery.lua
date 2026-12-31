-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon gallery
-- kosmos: name Widget Gallery
-- kosmos: section Development
-- kosmos: about Every control the kit has, in one window
-- kosmos: folders none
-- The widget gallery. Every control the kit has, in one window.
--
--   wm gallery
--
--   click          focus and operate a control
--   Tab            move the focus
--   Enter / Space  activate
--   arrows         move in a list, or a level
--
-- Started by `wm`, which hands it /Running/wm and nothing else it did not
-- already have. It draws by sending commands; the pixels stay in the
-- window manager, which is why this window would survive this program
-- hanging.
--
-- **As `docs/apps.html` draws it** (`roadmap.md` 5zp): a header, a card of
-- controls each named on its left, and the list under it at the page's
-- margins. It was labels and buttons placed by hand at x = 16 and 150, a
-- panel of words beside them, and a status line at the bottom - which is
-- what "no margin or spacing" looked like in the one window whose job is to
-- show the kit off.
--
-- What the last control did goes where every converted window says what it
-- is doing: beside the title.

local ui = use("/Kosmos/Libraries/ui.lua")
local L = ui.layout

local W = 460
local LIST_ROWS = 3                      -- of five, so the list scrolls
local ITEMS = { "Threads", "Address spaces", "Endpoints", "Capabilities",
                "Nothing else" }

local foot                               -- where `say` writes

local function say(text)
  if foot then foot.text = text end
  if text ~= "" then print("gallery: said " .. text) end
end

--
-- The card of controls, one of each, each named on its left.
--
-- **A function, called twice.** A control measures its words when it is
-- made and the faces arrive with the window, so the real ones are made
-- after it opens - but the window has to be asked for at its height, and a
-- page's height is its rows. Every row here is a control of a fixed height
-- inside the drawings' padding, so a page built before the window is the
-- right height with the wrong widths, which is all the window needs.
--
local function page()
  local c = {}

  c.press = ui.button{ text = "Press me",
                       on_click = function() say("Button pressed") end }
  c.verb = ui.button{ text = "And me", go = true,
                      on_click = function() say("Default button pressed") end }
  c.switch = ui.switch{ on = true,
                        on_change = function(_, on)
                          say(on and "Switched on" or "Switched off")
                        end }
  c.tick = ui.checkbox{ text = "", h = 25,
                        on_change = function(_, on)
                          say(on and "Checked" or "Not checked")
                        end }

  local choices = {}

  for _, item in ipairs(ITEMS) do choices[#choices + 1] = { item, item } end

  c.choice = ui.dropdown{ choices = choices, value = ITEMS[1],
                          on_change = function(_, value)
                            say("Chose " .. value)
                          end }
  c.level = ui.slider{ value = 60,
                       on_change = function(_, value)
                         say(("%d of 100"):format(value))
                       end }
  c.words = ui.field{ w = 220, text = "Some text",
                      on_enter = function(_, t) say("Entered " .. t) end }

  c.cards = ui.cards{
    x = 0, y = L.head, w = W, h = 1,
    follow = { "left", "right", "top" },
    groups = {
      { name = "Controls", rows = {
          { label = "Button", control = c.press },
          { label = "Default button", control = c.verb },
          { label = "Switch", control = c.switch },
          { label = "Checkbox", control = c.tick },
          { label = "Menu", control = c.choice },
          { label = "Slider", control = c.level },
          { label = "Text field", control = c.words } } },
    },
  }

  c.cards.h = c.cards.content_h
  return c
end

--
-- The list, under the card at the drawings' spacing - a group's name, then
-- the list 26 below it - and the page's note under that.
--
local content_h = page().cards.content_h
local list_name_y = L.head + content_h + L.between
local list_y = list_name_y + L.to_card
local list_h = 4 + LIST_ROWS * ui.metrics.row
local foot_y = list_y + list_h + 10
local H = foot_y + L.line + L.page_foot

local win, err = ui.window{ title = "gallery", w = W, h = H, x = 60, y = 90,
                            header = true }

if not win then
  print("gallery: " .. tostring(err))
  return
end

local c = page()

local more = ui.iconbutton{ icon = "more" }

local header = ui.header{ x = 0, y = 0, w = W, title = "Widgets", right = { more },
                         title_bar = true }

local list = ui.list{ x = L.page_side, y = list_y, w = W - 2 * L.page_side,
                      h = list_h, items = ITEMS,
                      on_select = function(_, item) say("Chose " .. item) end }

foot = ui.label{ x = L.page_side + 3, y = foot_y,
                 w = W - 2 * L.page_side - 3,
                 text = "", color = "text_dim", role = "ui" }

--
-- **The dots open the application menu as the guidelines draw it**
-- (`docs/hig.md` section 4): tiles across the top, groups under headings,
-- line icons, a tick on what is on, a submenu, a value stepped in place, and
-- a footer. The gallery is where the kit shows what it can draw, so its
-- menu has one of each - and every one of them does what it says, to the
-- controls on this page.
--
local function reset()
  c.switch.on, c.tick.checked = true, false
  c.choice.value, c.level.value = ITEMS[1], 60
  c.words.text = "Some text"
  list.selected = 1
  say("")
end

local function menu_items()
  local choices = {}

  for _, name in ipairs(ITEMS) do
    choices[#choices + 1] = { text = name, mark = (c.choice.value == name),
                              on_choose = function()
                                c.choice.value = name
                                say("Chose " .. name)
                              end }
  end

  return {
    { tile = true, text = "Reset", line = "reload", on_choose = reset },
    { tile = true, text = "First", line = "ascending",
      on_choose = function() list.selected = 1 say("Chose " .. ITEMS[1]) end },
    { tile = true, text = "Clear", line = "close",
      on_choose = function() c.words.text = "" say("") end },

    { heading = true, text = "Controls" },
    { text = "Switch", line = "power", mark = c.switch.on and true or false,
      on_choose = function() c.switch.on = not c.switch.on end },
    { text = "Tick Box", line = "document", mark = c.tick.checked and true or false,
      on_choose = function() c.tick.checked = not c.tick.checked end },
    { text = "Choice", line = "insert", submenu = choices },
    { text = "Level", line = "zoom",
      value = function() return tostring(math.floor(c.level.value)) end,
      less = function()
        c.level.value = math.max(0, c.level.value - 10)
        print(("gallery: level %d"):format(c.level.value))
      end,
      more = function()
        c.level.value = math.min(100, c.level.value + 10)
        print(("gallery: level %d"):format(c.level.value))
      end },

    { heading = true, text = "List" },
    { text = "Next Item", line = "descending", hint = "Down",
      on_choose = function()
        list.selected = math.min(#ITEMS, (list.selected or 0) + 1)
        say("Chose " .. ITEMS[list.selected])
      end },

    { foot = "right", text = "Preferences", line = "settings",
      on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "preferences", wait = false })
      end },
  }
end

more.on_click = function()
  win:open_app_menu(more, menu_items())
end

--
-- **Added in the order Tab should visit them**: the card's controls from the
-- top, the list, and the header's dots last - so the focus starts on the
-- first button, as it did when the gallery was a column of controls, and
-- the header is where the keyboard arrives after the page rather than
-- before it.
--
win:add(c.cards)
win:add(ui.label{ x = L.page_side + 3,
                  y = list_name_y + (L.group - gfx.height("heading")) // 2,
                  w = 200, text = "List", role = "heading" })
win:add(list)
win:add(foot)
win:add(header)

--
-- Where things are, in points inside the window - for the display harness,
-- which clicks the two buttons, the list's rows and the field, and measures
-- the list's selection bar, and would otherwise hold a copy of this layout that
-- drifts from it. It did: the clicks phase aimed at a status line at 296
-- and rows 16 apart for two versions after both had gone.
--
local function centre(v)
  return c.cards.x + v.x + v.w // 2, c.cards.y + v.y + v.h // 2
end

local px, py = centre(c.press)
local vx, vy = centre(c.verb)
local fx, fy = centre(c.words)

print(("gallery: %dx%d, list at %d,%d %dx%d, buttons at %d,%d %d,%d, "
       .. "field at %d,%d, status at %d,%d %dx%d")
      :format(W, H, list.x, list.y, list.w, list.h, px, py, vx, vy, fx, fy,
              foot.x, foot.y, foot.w, foot.h or L.line))

-- And the dots, for the suite that opens the application menu.
header:measure()
print(("gallery: dots at %d,%d"):format(more.x + more.w // 2, more.y + more.h // 2))

win:run()
