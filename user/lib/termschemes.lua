-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Colour schemes for a terminal: a background, a foreground, a cursor, a
-- selection and the sixteen ANSI colours, for the Terminal and for anything
-- else that draws a console - the IDE's console could take the same list.
--
--   local termschemes = use("/Kosmos/Libraries/termschemes.lua")
--   termschemes.list                  -- every scheme, "System" first
--   termschemes.find("Nord")          -- one by name, or nil
--   termschemes.paint(s, colour)      -- a console colour in scheme `s`
--   termschemes.cell(s, argb)         -- a grid cell's colour in scheme `s`
--
-- **"System" is no scheme at all**: it has no colours, and a window that
-- chose it draws with the look's `console`, `console_text`, `good` and the
-- rest, as the Terminal always has. It is first so it is the default.
--
-- **Where the colours come from.** Each one is copied from the scheme's
-- page on terminalcolors.com, out of the Ghostty file the page offers for
-- download (`/downloads/ghostty/<scheme>`), on 1 December 2026: the
-- background, foreground, cursor colour, cursor text, selection colours and
-- `palette = 0` to `15`. The site names no author and no licence on those
-- pages. The authors and licences below are the schemes' own projects', as
-- they publish them, and were not read from the site.
--
-- A colour is 0xAARRGGBB, which is what `g:text` and `g:fill` take.

local termschemes = {}

local function scheme(t)
  for i, c in ipairs(t.ansi) do t.ansi[i] = 0xff000000 | c end

  for _, k in ipairs{ "background", "foreground", "cursor", "cursor_text",
                      "selection", "selection_text" } do
    t[k] = 0xff000000 | t[k]
  end

  return t
end

termschemes.list = {
  -- The desktop's look, as before there were schemes.
  { name = "System", system = true },

  -- Dracula, by Zeno Rocha and the Dracula team; MIT.
  -- https://terminalcolors.com/themes/dracula/default/
  scheme{ name = "Dracula",
          background = 0x282a36, foreground = 0xf8f8f2,
          cursor = 0xf8f8f2, cursor_text = 0x282a36,
          selection = 0x44475a, selection_text = 0xf8f8f2,
          ansi = { 0x21222c, 0xff5555, 0x50fa7b, 0xf1fa8c, 0xbd93f9, 0xff79c6, 0x8be9fd, 0xf8f8f2,
                   0x6272a4, 0xff6e6e, 0x69ff94, 0xffffa5, 0xd6acff, 0xff92df, 0xa4ffff, 0xffffff } },

  -- Nord, by Arctic Ice Studio and Sven Greb; MIT.
  -- https://terminalcolors.com/themes/nord/default/
  scheme{ name = "Nord",
          background = 0x2e3440, foreground = 0xd8dee9,
          cursor = 0xd8dee9, cursor_text = 0x2e3440,
          selection = 0x3f4758, selection_text = 0xd8dee9,
          ansi = { 0x3b4252, 0xbf616a, 0xa3be8c, 0xebcb8b, 0x81a1c1, 0xb48ead, 0x88c0d0, 0xe5e9f0,
                   0x4c566a, 0xbf616a, 0xa3be8c, 0xebcb8b, 0x81a1c1, 0xb48ead, 0x8fbcbb, 0xeceff4 } },

  -- Gruvbox Dark, by Pavel Pertsev (morhetz); MIT.
  -- https://terminalcolors.com/themes/gruvbox/dark/
  scheme{ name = "Gruvbox Dark",
          background = 0x282828, foreground = 0xebdbb2,
          cursor = 0xebdbb2, cursor_text = 0x282828,
          selection = 0xebdbb2, selection_text = 0x282828,
          ansi = { 0x282828, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0xa89984,
                   0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xebdbb2 } },

  -- Catppuccin Mocha, by the Catppuccin organisation; MIT.
  -- https://terminalcolors.com/themes/catppuccin/mocha/
  scheme{ name = "Catppuccin Mocha",
          background = 0x1e1e2e, foreground = 0xcdd6f4,
          cursor = 0xf5e0dc, cursor_text = 0x11111b,
          selection = 0x353748, selection_text = 0xcdd6f4,
          ansi = { 0x45475a, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xa6adc8,
                   0x585b70, 0xf37799, 0x89d88b, 0xebd391, 0x74a8fc, 0xf2aede, 0x6bd7ca, 0xbac2de } },

  -- Solarized Light, by Ethan Schoonover; MIT.
  -- https://terminalcolors.com/themes/solarized/light/
  scheme{ name = "Solarized Light",
          background = 0xfdf6e3, foreground = 0x657b83,
          cursor = 0x657b83, cursor_text = 0xfdf6e3,
          selection = 0xeee8d5, selection_text = 0x586e75,
          ansi = { 0x073642, 0xdc322f, 0x859900, 0xb58900, 0x268bd2, 0xd33682, 0x2aa198, 0xeee8d5,
                   0x002b36, 0xcb4b16, 0x586e75, 0x657b83, 0x839496, 0x6c71c4, 0x93a1a1, 0xfdf6e3 } },

  -- GitHub Dark High Contrast, by GitHub (primer/github-vscode-theme); MIT.
  -- https://terminalcolors.com/themes/github/dark-high-contrast/
  scheme{ name = "GitHub High Contrast",
          background = 0x010409, foreground = 0xf0f3f6,
          cursor = 0xf0f3f6, cursor_text = 0x010409,
          selection = 0xffffff, selection_text = 0xf0f3f6,
          ansi = { 0x7a828e, 0xff9492, 0x26cd4d, 0xf0b72f, 0x71b7ff, 0xcb9eff, 0x39c5cf, 0xd9dee3,
                   0x9ea7b3, 0xffb1af, 0x4ae168, 0xf7c843, 0x91cbff, 0xdbb7ff, 0x56d4dd, 0xffffff } },
}

function termschemes.find(name)
  for _, s in ipairs(termschemes.list) do
    if s.name == name then return s end
  end

  return nil
end

--
-- **What a console colour becomes in a scheme.** A console program says a
-- colour by one of the console's names - `good`, `bad`, `dim` - which leave
-- it as fixed numbers (`init.lua`, `CONSOLE_COLOURS`), and a window's own
-- words use the look's names. Both are given the ANSI colour that means
-- the same thing, so `ls`'s errors are the scheme's red and the prompt its
-- green. Anything else - a picture's own colours, as `neofetch` draws -
-- is left as it was sent.
--
-- The numbers here are `CONSOLE_COLOURS`' and have to stay the same as it.
--
local ROLE = {
  text = "fg", console_text = "fg", [0xffd8d8d8] = "fg",
  dim = 9, text_dim = 9, [0xff8b949e] = 9,
  good = 3, [0xff3fb950] = 3,
  bad = 2, [0xffda3633] = 2,
  accent = 5, [0xff1f6feb] = 5,
  tab = 4, [0xffffc700] = 4,
  ring = 13, [0xff58a6ff] = 13,
  console = "bg",
}

-- The console's colour `colour` (a name, a number, or nil for the text's
-- own) as scheme `s` draws it; with "System" or no scheme, unchanged.
function termschemes.paint(s, colour)
  if not s or s.system then return colour end

  local role = ROLE[colour == nil and "text" or colour]

  if role == "fg" then return s.foreground end
  if role == "bg" then return s.background end
  if role then return s.ansi[role] end

  return colour
end

--
-- **A grid cell's colour** (the VT Kit's `fg` and `bg`, 0xFFRRGGBB, or 0
-- for the terminal's own). The VT Kit gives an ANSI colour as xterm's
-- value for it, so xterm's sixteen are turned back into their numbers and
-- given the scheme's. A 256-colour or a true colour that happens to equal
-- one of xterm's sixteen - pure red, say - is taken for it too.
--
local XTERM = {
  0x000000, 0xcd0000, 0x00cd00, 0xcdcd00, 0x0000ee, 0xcd00cd, 0x00cdcd, 0xe5e5e5,
  0x7f7f7f, 0xff0000, 0x00ff00, 0xffff00, 0x5c5cff, 0xff00ff, 0x00ffff, 0xffffff,
}
local XTERM_INDEX = {}

for i, c in ipairs(XTERM) do
  if XTERM_INDEX[0xff000000 | c] == nil then XTERM_INDEX[0xff000000 | c] = i end
end

function termschemes.cell(s, argb)
  if not s or s.system or argb == 0 then return argb end

  local i = XTERM_INDEX[argb]

  return i and s.ansi[i] or argb
end

return termschemes
