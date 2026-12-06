-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The palette, in one file, and now more than one of them.
--
-- `ui.md` 16.8b, which was reversed in September 2026: the look is
-- dimensional on purpose. It used to say flat surfaces and one-pixel
-- separators, with weight and spacing doing the work a bevel used to do -
-- and that mistook the bevel for decoration. It is not decoration. Raised
-- means you can press this, sunken means content lives in here, and a
-- groove means these two things are separate: a two-pixel sentence about
-- what a thing does, read without looking straight at it.
--
-- So every palette carries `edge_light` and `edge_dark` as well as its
-- surfaces. A raised control takes the light edge on its top and left and
-- the dark edge on its bottom and right; a sunken one swaps them, which is
-- the whole trick and the reason the two are named rather than derived.
--
-- Derived would have been tempting and wrong: on the dark palette the
-- highlight is *not* simply a lightened surface - a flat lightening reads
-- as fog rather than as an edge - and on the light one the highlight is
-- pure white while the shadow is a mid grey, which no single formula gives.
--
-- There are two palettes, and the second is unashamedly the 1998 grey.
--
-- **The table is mutated in place, never replaced.** Every widget in
-- `ui.lua` reads `theme.text` at the moment it draws, so changing the
-- fields of this one table changes what the next repaint looks like -
-- across every widget, without any of them subscribing to anything. A new
-- table would leave every existing reference pointing at the old one, and
-- the theme would change only for windows opened afterwards. That is the
-- whole mechanism and it is one sentence, which is why it is written down
-- here rather than discovered later.

local theme = {}

--------------------------------------------------------------------------
-- The palettes.
--------------------------------------------------------------------------

theme.palettes = {}

-- Dark: what Kosmos looked like first, and still what the kit starts with.
-- A desktop with nothing saved is not this but the first look `themes.lua`
-- offers, Starlight, which the window manager reads over this one and
-- applies in `default_appearance`. The display harness names this one,
-- because its colours are the ones that harness looks for.
-- The overlay every look has unless it names its own (`overlay` below).
theme.OVERLAY, theme.OVERLAY_TEXT = 0xf0262a31, 0xfff1f3f7

theme.palettes.dark = {
  name      = "dark",

  desktop   = 0xff1c2530,
  window    = 0xff161b22,
  raised    = 0xff21262d,
  sunken    = 0xff0d1117,

  line      = 0xff30363d,
  line_soft = 0xff21262d,
  track     = 0xff3a3f47,
  swatch    = 0xff1e1e1e,

  -- The two edges a bevel is made of. Top-left light, bottom-right dark,
  -- and swapped for a sunken well.
  edge_light = 0xff424a55,
  edge_dark  = 0xff05080c,

  text      = 0xffc9d1d9,
  text_dim  = 0xff8b949e,
  text_on   = 0xff0d1117,

  -- **The look's accent**: a focused window's tab and the Deskbar - and a
  -- scrollbar's thumb from 22 to 24 September, when Diego sent the thumb
  -- back to the scrollbar's own grey (`roadmap.md` 5y). The Deskbar had colours
  -- of its own, `bar` and `bar_text`, until Diego, 22 September: "the
  -- deskbar tab color should be yellow or at least the same color of the
  -- acccent color of the theme" - one token, so no look can let the two
  -- drift apart. Its words are `tab_text`.
  tab       = 0xffffc700,

  -- An unfocused window's whole decoration, so it has to read as grey
  -- against the desktop rather than merge into it. The palette's darker
  -- greys are for surfaces *inside* a window, where there is a window
  -- behind them; this sits on the desktop.
  tab_idle  = 0xffb8b8b8,
  tab_text  = 0xff101010,

  -- Ink for a label lying on the desktop itself, which is not the ink for
  -- a label in a window and cannot be. `text` is chosen to read against
  -- `window`; the desktop is a colour the user picks, and every default
  -- here and in `themes.lua` picks a mid-to-dark blue, so black text on it
  -- is unreadable in exactly the themes that look best. Same reason
  -- `tab_text` is separate: the title bar is not a window surface either.
  desktop_text = 0xffffffff,

  --
  -- A terminal is black, in every theme, and that is not laziness.
  --
  -- It used to draw on `sunken`, which is the colour of a well - white in
  -- every light theme - and a white terminal is not a light-themed terminal,
  -- it is a text editor with a prompt in it. A console has been dark since
  -- it was a phosphor tube, the programs that write into one assume it, and
  -- the one thing a terminal must not do is make its own output hard to
  -- read.
  --
  -- Tokens rather than a literal in `terminal.lua`, so a theme that really
  -- does want a paper-white console can say so - but it has to say so.
  --
  console      = 0xff0b0b0b,
  console_text = 0xffd8d8d8,

  accent    = 0xff1f6feb,
  good      = 0xff3fb950,
  bad       = 0xffda3633,
  ring      = 0xff58a6ff,

  stamp     = 0xff3d4a58,

  -- **A rate's two ways** (`docs/netmonitor.md` N2): blue for what comes
  -- in or is read, orange for what goes out or is written - every monitor
  -- and any application that shows a rate, so a colour means one thing.
  io_in     = 0xff4fb3ff,
  io_out    = 0xffffa64d,
}

-- Light: the 1998 one, on purpose.
--
-- The panel grey is BeOS's own #d8d8d8 rather than something near it, and
-- the yellow is the same yellow the dark palette uses - it was always the
-- inherited colour and it does not need to change to sit on grey.
--
-- Text is black rather than a dark grey. On a light panel a "softer" near
-- black is the thing that reads as a smudge, which is the opposite of what
-- it does on a dark one.
theme.palettes.light = {
  name      = "light",

  desktop   = 0xff336699,          -- the classic desktop blue
  window    = 0xffd8d8d8,          -- BeOS panel grey
  raised    = 0xffe4e4e4,
  sunken    = 0xffffffff,

  line      = 0xff8c8c8c,
  line_soft = 0xffbfbfbf,
  track     = 0xffcdd0d6,
  swatch    = 0xffd8d8d4,

  -- Pure white against a mid grey, which is what makes the grey read as
  -- moulded rather than merely shaded.
  edge_light = 0xffffffff,
  edge_dark  = 0xff707070,

  text      = 0xff000000,
  text_dim  = 0xff5a5a5a,
  text_on   = 0xffffffff,

  tab       = 0xffffc700,

  -- Darker than the panel grey it sits next to, or an unfocused window
  -- has no edge at all on a light desktop.
  tab_idle  = 0xffb0b0b0,
  tab_text  = 0xff101010,

  desktop_text = 0xffffffff,

  -- Dark here too. See the note in the dark palette: a terminal is a
  -- terminal in every theme.
  console      = 0xff0b0b0b,
  console_text = 0xffd8d8d8,

  accent    = 0xff2d5faf,
  good      = 0xff1a7f37,
  bad       = 0xffbb2222,
  ring      = 0xff2d5faf,

  stamp     = 0xff97b4d1,

  -- Darker on a light panel, the same two hues.
  io_in     = 0xff1f7fd0,
  io_out    = 0xffd9771a,
}

--------------------------------------------------------------------------
-- Themes as text.
--
-- GTK's idea, and the useful half of it. GTK2 kept themes in `gtkrc` files
-- naming *semantic roles* - `bg[NORMAL]`, `fg[ACTIVE]` - so a theme was
-- data a person could write rather than code somebody had to compile. That
-- is exactly the shape wanted here, and this file already had the hard
-- half: the tokens below are named for what they mean rather than for what
-- they colour, which is `ui.md` 16.9 arriving at GTK's answer independently.
--
-- What is deliberately *not* taken is GTK3's CSS - selectors, a cascade and
-- specificity, which is a constraint solver's worth of machinery, and
-- `ui.md` 16.4 already refuses one of those for layout. A theme here is a
-- flat list of key and value with no rules about which one wins, because
-- there is only ever one.
--
-- Also not taken: GTK's *engines*. A GTK theme could ship drawing code as a
-- shared object the toolkit loaded. `layout.md` records that Kosmos has no
-- dynamic linking, and more to the point the drawing vocabulary is the
-- kit's: `gc:raised`, `gc:sunken`, `gc:groove`. A theme picks the colours,
-- never the algorithm.
--
-- The format, in full:
--
--   # a comment
--   name       = Photon
--   desktop    = #a4b8cc
--   edge_light = #ffffff
--
-- A file may set as few tokens as it likes; anything it does not mention is
-- inherited from the palette it is based on. That is what makes "the dark
-- theme but with a green desktop" a three-line file instead of a copy of
-- twenty values that then drifts.
--
-- **And a face and a size for each of the five roles**, since 22 September
-- 2026 (`roadmap.md` 5s, `docs/plex.html`):
--
--   font.ui      = ibmplexsans 14
--   font.heading = ibmplexsans-semibold 15
--
-- Diego, asking for a theme called Plex that looks "exactly as the mockup":
-- "like a theme is a complete color scheme + font selection?" A theme was a
-- palette and nothing else, the faces were chosen role by role, and so no
-- theme could say how its words look. **Every theme that ships names all
-- five**, so what each looks like is written in it; a file somebody writes
-- may name only the roles it changes, and the rest come from the faces the
-- system ships with - `theme.default_fonts` - by the same rule colours
-- follow above.
--------------------------------------------------------------------------

-- Every token a palette has, so a typo in a theme file can be *told* rather
-- than silently ignored - which is the failure mode that makes text
-- configuration miserable everywhere it is miserable.
theme.tokens = {
  "name", "desktop", "window", "raised", "sunken", "line", "line_soft",
  --
  -- **`track`: the rail under a control that slides** - a switch that is
  -- off, and the part of a slider not yet filled. The mockups draw both
  -- (`docs/preferences.html`: `#cdd0d6` under a switch, `#d6d9df` under a
  -- slider) and no other token was that colour in every look: `line_soft`
  -- is too faint to read as a control on a white card in the light looks,
  -- and `line` is a border's weight, not a surface's.
  --
  "track",
  "edge_light", "edge_dark", "text", "text_dim", "text_on",
  "tab", "tab_idle", "tab_text", "desktop_text",
  --
  -- **`strip` and `strip_text`: the Deskbar's ground and its words**, where
  -- a look wants them other than its tab's. The Starlight look's bar is
  -- night (`docs/astra.md` S1), and only the Kosmos button wears its amber
  -- `tab`. A look that does not say them has them as `tab` and `tab_text`,
  -- as every bar had (`theme.apply`).
  --
  "strip", "strip_text",
  --
  -- **`overlay` and `overlay_text`: what floats over everything** - the
  -- Deskbar's tip, the window switcher's panel. Dark and nearly opaque in
  -- every look, because it sits over windows of any colour and has to read
  -- on all of them (`docs/astra.md` 3.5). They had a number each,
  -- `0xf0202227` and `0xf0262a31`; this is the switcher's, as
  -- `docs/switcher.html` draws it. A look that does not say them has these
  -- (`theme.apply`), never the look before's.
  --
  "overlay", "overlay_text",
  --
  -- **`swatch`: the one colour that stands for the look** where somebody
  -- chooses between looks - Preferences' Theme row, as `docs/
  -- preferences.html` draws it, a row of small squares. It is a property of
  -- the look rather than something Preferences works out, because no rule
  -- gives five distinguishable colours from five palettes: three of them
  -- have yellow tabs and three have blue desks.
  --
  "swatch",
  "console", "console_text",
  "accent", "good", "bad", "ring", "stamp",
  --
  -- **`io_in` and `io_out`: a rate's two ways** - in or read, out or
  -- written. Diego, 12 October 2026: "we should stick to a single color
  -- schemem for all reading/writing in all monitoring apps".
  --
  "io_in", "io_out",

  --
  -- **`flat`: a hairline where this system would draw two edges** -
  -- `gc:raised` and `gc:sunken` in the kit, and the window manager's own
  -- boxes. Diego, 23 September 2026: "the endeavor theme uses flat shading
  -- and our theme uses bevels in the deskbar and else, lets use flat
  -- shading like the mockups".
  --
  -- It was a look's, as "part of what a look is" (`ui.md` 16.8b), and is a
  -- *desktop's* since 0.11.506 (`desktops.lua`, M.STYLE; Diego, 18
  -- November: "yes move all three to the desktop"): bevels are how a
  -- control is drawn, not what colour it is. Astra is flat.
  --
  "flat",

  --
  -- **`title_bars`: whether a window with a header of its own wears a
  -- title bar above it** (`roadmap.md` 6zj, `docs/nochrome.html`). Diego,
  -- 27 September 2026, of the mockups: "i love the fact that the mokcups
  -- dont have an actual window crome above the app contents". `no` and the
  -- header is the title bar: the window manager draws the three at its
  -- right end and a press on its empty band moves the window. A window that
  -- draws its own pixels may offer a bar of its own the same way - Groove's
  -- (`roadmap.md` 6zh); one that does not keeps its bar in every look.
  --
  -- A desktop's since 0.11.506, with `flat` and `shadow` (`desktops.lua`,
  -- M.STYLE): it was a look's, and choosing Plex took the room for a title
  -- bar away from a maximised window while Night gave it back. Since one
  -- chrome (7 October) it decides only that room (`wm.lua`, `workarea`).
  --
  "title_bars",

  --
  -- **`shadow`: how far a window's shadow reaches**, in points - a look's
  -- own from Night until 0.11.506, and a desktop's since (`desktops.lua`,
  -- M.STYLE). **Not `corner` any more**: Diego, 8 October, "rounded
  -- corners should always stay the same regardless of the color theme, use
  -- the dark one as the default". One radius is every look's (`CORNER`),
  -- and a look that still names one is told it has no such token. It was
  -- Night's 18 from 0.11.59, and is 10 again since the same day's
  -- afternoon: "i want to rever to how it was before, smaller radius", "to
  -- all themes the same" - 10 being what every look but Night had.
  --
  "shadow",

  --
  -- **The glass** (`docs/astra.md`, *Liquid Glass*; LG1). Liquid Glass's
  -- two looks say them and no other look does; a look that does not has
  -- `glass = none` and noughts (`theme.GLASS_NONE`), said by `theme.read`
  -- and by `theme.apply`, so a look chosen after a glass one is not glass.
  --
  --   - `glass`: `none`, `frosted` (blurred and tinted, for anything with
  --     words on it) or `clear` (unblurred, only the rim bending);
  --   - `glass_tint`: the colour over the blur, `#aarrggbb` with its alpha;
  --   - `glass_blur` and `bevel`: how far the frost reaches and how wide
  --     the rim is, in points;
  --   - `refraction`, `split` and `specular`: how hard the rim bends, how
  --     far its colours part, and how bright its lit edge is - in percent;
  --   - `rim_front`: the colour the window in front's rim is lit in;
  --   - **Starlight's nebula glass** (S3): `glass_top` and `glass_bottom`,
  --     the gradient the glass itself is shaded with from the head of the
  --     screen to its foot, `#aarrggbb` - under the surfaces' own
  --     `glass_tint`; `grain`, its star dust, in levels of 255 from 0
  --     to 32; `horizon`, the one-pixel line along the top of every glass
  --     surface, `#rrggbb`. Each baked into the wallpaper's glass once, or
  --     a row, so a frame pays nothing for them;
  --   - `glass_windows`: `no` for a look whose windows keep their own
  --     ground and only its floating surfaces are glass - Starlight's,
  --     whose plate is on a header. `yes` when not said.
  --
  -- The window server's scene draws them (`user/kits/gfx/scene.c`): the
  -- blur since LG2 and the lens since LG3 (`lens.c`), and the rest of
  -- Liquid Glass's steps on top.
  --
  "glass", "glass_tint", "glass_blur", "bevel", "refraction", "split",
  "specular", "rim_front", "glass_top", "glass_bottom", "grain", "horizon", "glass_windows",

  --
  -- **`transparency`: Appearance's choice, carried with the palette**
  -- (`docs/astra.md` A4, section 4.3): `off`, `tinted`, `wallpaper` or
  -- `glass`. The window manager holds it and works the glass keys above
  -- out of it (`theme.transparent`); every window is handed both in the
  -- palette, so one that draws a surface - the dock's pill - knows which
  -- of the four it is drawing without reading a preference of its own.
  --
  "transparency",
}

-- What a look that is not glass has, and what each glass number may be.
theme.GLASS_NONE = {
  glass = "none", glass_tint = 0, glass_blur = 0, bevel = 0, refraction = 0,
  split = 0, specular = 0, rim_front = 0, glass_top = 0, glass_bottom = 0, grain = 0,
  horizon = 0, glass_windows = true,
}
theme.GLASS_KINDS = { none = true, frosted = true, clear = true }
theme.GLASS_POINTS_MOST = 64
local GLASS_POINTS = { glass_blur = true, bevel = true }
local GLASS_PERCENT = { refraction = true, split = true, specular = true }
theme.GRAIN_MOST = 32

--
-- **Appearance's Transparency, four choices** (`docs/astra.md` A4): `off`,
-- every surface opaque, a glass look's too - the *Reduce transparency* of
-- L8; `tinted`, the floating surfaces their own colour at a fixed alpha
-- and nothing blurred, a glass look's included - the dock as its slider
-- had it before A4;
-- `wallpaper`, the default, the wallpaper's blur under the strip, the
-- dock, menus and banners in every look; `glass`, what is really behind
-- them, blurred (live glass, LG6). In this order in Appearance.
--
theme.TRANSPARENCY = { "off", "tinted", "wallpaper", "glass" }
theme.TRANSPARENCY_DEFAULT = "wallpaper"

local TRANSPARENCY_KNOWN = { off = true, tinted = true, wallpaper = true, glass = true }

-- What `/Home/Preferences/appearance` says, as one of the four. A file
-- from before A4 said it in two switches, and says the same here: live
-- glass is `glass`, and anything else the default.
function theme.transparency_of(saved)
  saved = type(saved) == "table" and saved or {}
  if TRANSPARENCY_KNOWN[saved.transparency] then return saved.transparency end
  if saved.live_glass == true then return "glass" end
  return theme.TRANSPARENCY_DEFAULT
end

--
-- **A look with no glass of its own, given the wallpaper's**: the window's
-- colour at the alpha the dock's glass switch used (1 December 2026), the
-- frost at Night's reach, and the windows keeping their ground - what
-- Starlight's glass does, for any look.
--
theme.GLASS_ANY_ALPHA = 0x8c
theme.GLASS_ANY_BLUR = 24

-- What `corner` and `shadow` are when nothing names them, and the most a
-- desktop's shadow may be: past that a window is a capsule.
theme.CORNER, theme.SHADOW, theme.METRIC_MOST = 10, 40, 40

--
-- **How round a thing is, by what kind of thing it is** (`docs/hig.md` 2.3
-- and 3, `docs/astra.md` 3.1, decision 5). A control - a button, a field,
-- a sidebar's chosen row, a menu's lit row - is 7; a card of rows is 10,
-- as a window is; and what floats over the desktop without being a window -
-- the dock, a banner, the notification centre's cards - is 18, as
-- `docs/dock.html` and `docs/notifications.html` draw it. Every look's,
-- as `CORNER` is: a look chooses colours, never shapes. A pill is none of
-- these - it is half its own height, worked out where it is drawn.
--
theme.radius = { control = 7, card = 10, window = theme.CORNER, float = 18 }

local known = {}

for _, k in ipairs(theme.tokens) do known[k] = true end

-- A desktop's style, which a look is told it may not say: `theme.STYLE`'s
-- keys, filled in where that list is (below), so there is one list.
local STYLED = {}

--
-- **The fixed layout** (`roadmap.md` 5x), the same in every look and at
-- every face. Diego, 22 September 2026, after using faces at 16 over a
-- layout that followed them: "I realized the changing of spacing on fonts
-- alter the window widget placing and brakes it. We should have a fixed
-- widget layout and just use fonts that adhere to the widget and windows
-- layout", and "And that layout is fixed".
--
-- So a list or menu row, a button, a field, a title and the Deskbar each
-- have one height - `theme.metrics` below - whatever face is in force; the
-- kit places words inside those boxes, and a look's faces are chosen to fit them
-- (`tools/test_theme.lua` holds each to its box). The same morning a theme
-- could pad a row, a button and a field; that was the other direction and
-- it is gone.
--
-- **The Deskbar is part of it, at 32, since 22 September** (`roadmap.md`
-- 5v). It was the one geometric thing a person chose - 36, 44 or 52 in
-- Appearance, carried to every window beside the colours - until Diego,
-- on the ThinkPad: "Taskbar size should not be changeable let's make it
-- fixed at 32". Making everything larger is a different setting, and one
-- that moves every size here together rather than one of them
-- (`roadmap.md` 5z).
--
-- **`tab` is a title's height**: the box `tools/test_theme.lua` holds the
-- title face to, and the step the window manager cascades new windows by
-- (`OUT.cascade`), so the one underneath keeps a title's height showing.
-- It was the window manager's `TAB_H` while windows wore a tab, which one
-- chrome (7 October) took away. It said 20 here then, with a comment that
-- `wm.lua` agreed, while `wm.lua` had drawn 26 since the tab grew for the
-- ThinkPad - two numbers for one thing, and the test that held the title
-- face to its box was holding it to the wrong one.
--
--
-- **The drawings' numbers since 24 September** (`roadmap.md` 5zp), measured
-- off `docs/tracker2.html` and `docs/preferences.html` at one pixel to one:
-- a list's row 32 (it was 24), a button and a field the dropdown's 31 (they
-- were 28 and 26), a window's corner 12 (it was 8; it is 10 since 8 October,
-- `CORNER` below). Diego: "The spacing of
-- elements in the ui is key to a nice design... Make sure all widgets are
-- spaced and have the correct margin as the mockups."
--
-- A row of 24 put a 16-pixel face in 24 pixels of height - four above and
-- four below - which is the "too close to other elements" he saw. The
-- drawings give a row 7 above and 7 below a 17-pixel line.
--
theme.metrics = {
  row     = 32,   -- a list, a tree or a menu row
  button  = 31,   -- a button: the dropdown's height, so a header has one
  field   = 31,   -- a one-line field, the same
  tab     = 26,   -- a title's height, and the cascade's step
  deskbar = 32,   -- the Deskbar
  gap     = 12,   -- between widgets, and from a window's edge

  --
  -- **What a window's outside looks like**, which the compositor reads and
  -- nothing else does.
  --
  -- `corner` is how far the four corners are rounded; `shadow` how far the
  -- soft edge reaches past the frame. Both are in points and go through
  -- `scale.px` like every other metric, so a desktop at 150 per cent gets a
  -- corner and a shadow that are a half larger rather than the same pixels
  -- on a bigger screen.
  --
  -- Zero for either is a square, hard-edged window, which is what this drew
  -- until 23 September. Neither is a look's to say any more: the corner is
  -- every look's (`theme.read` sets it to `CORNER`), and the shadow is the
  -- desktop's style (`theme.wear`): a desktop may say `shadow = 0`, and
  -- nothing squares the corner.
  --
  corner  = theme.CORNER,   -- a window's rounded corner: the drawings' `.win`
  shadow  = theme.SHADOW,   -- how far its shadow reaches, until a desktop says
}

-- The five roles and their faces are defined at the end of this file;
-- these are the bounds a theme's size is held to, the same as anything the
-- Appearance panel offers and a little either side.
local FONT_PX_LEAST = 6
local FONT_PX_MOST  = 96

--
-- `#rrggbb` or `#aarrggbb` to the 0xAARRGGBB this system draws with.
--
-- Opaque unless the file says otherwise: a theme that writes six digits
-- means a colour, not a colour that is invisible because alpha defaulted to
-- zero. That is a one-character mistake with a completely blank window as
-- its symptom.
--
local function colour(v)
  local hex = v:match("^#(%x+)$")

  if not hex then return nil end

  if #hex == 6 then
    return 0xff000000 | tonumber(hex, 16)
  elseif #hex == 8 then
    return tonumber(hex, 16)
  end

  return nil
end

--
-- **The format's lines, for whoever reads a file in it**: each line that
-- says something, as its number, its key and its value - or its number
-- and no key, when it is not `key = value`. A look is the first file in
-- this format and a desktop (`desktops.lua`) the second, so the lines are
-- read here, once, and each reader decides what its keys mean.
--
-- Comments and blank lines are skipped, and a comment may follow a value.
--
-- **A line that starts with `#` is a comment whatever follows it**, a bare
-- `#` included. The trailing rule wants a space after the `#` so that
-- `#ffffff` is a colour rather than a comment, and applied to a whole line
-- it made every bare `#` - the blank line inside a block of comments, which
-- every shipped theme has - a line that was "not `key = value`".
-- `tools/test_theme.lua` found five themes read with complaints on 22
-- September.
--
function theme.lines(text)
  local next_line = tostring(text or ""):gmatch("([^\n]*)\n?")
  local n = 0

  return function()
    while true do
      local line = next_line()

      if line == nil then return nil end

      n = n + 1

      local body = line:match("^%s*#") and ""
                   or line:gsub("#%s.*$", ""):match("^%s*(.-)%s*$")

      if body ~= "" then
        local key, value = body:match("^([%w_%.]+)%s*=%s*(.-)$")

        return n, key, value
      end
    end
  end
end

--
-- Read a theme from text. Returns a palette table, plus a list of
-- complaints - lines that were not understood and keys that are not
-- tokens. The caller decides whether to care; `appearance` shows them,
-- because a theme that silently half-loaded is worse than one that says
-- which line it could not read.
--
function theme.read(text, base)
  local out = {}
  local said = {}
  local n = 0
  local roles = {}

  for _, r in ipairs(theme.roles) do roles[r] = true end

  for k, v in pairs(theme.palettes[base or "dark"] or {}) do out[k] = v end

  -- Its own table of faces, copied: a theme that shares the defaults'
  -- tables would change them for every other theme the first time one of
  -- its roles was set.
  out.fonts = {}

  for _, r in ipairs(theme.roles) do
    local d = theme.default_fonts[r]

    out.fonts[r] = { font = d.font, px = d.px }
  end

  for n_, key, value in theme.lines(text) do
    n = n_

    do
      local role = key and key:match("^font%.([%w_]+)$")

      if not key then
        said[#said + 1] = ("line %d: not `key = value`"):format(n)
      elseif role then
        local face, px = value:match("^(%S+)%s+(%d+)$")

        px = tonumber(px)

        if not roles[role] then
          said[#said + 1] = ("line %d: no role called `%s`"):format(n, role)
        elseif not face then
          said[#said + 1] =
            ("line %d: `%s` is not a face and a size"):format(n, value)
        elseif px < FONT_PX_LEAST or px > FONT_PX_MOST then
          said[#said + 1] = ("line %d: %d pixels is not a size between %d "
                             .. "and %d"):format(n, px, FONT_PX_LEAST,
                                                 FONT_PX_MOST)
        else
          out.fonts[role] = { font = face, px = px }
        end
      elseif not known[key] then
        said[#said + 1] = ("line %d: no token called `%s`"):format(n, key)
      elseif key == "name" then
        out.name = value
      elseif key == "glass" then
        if theme.GLASS_KINDS[value] then
          out[key] = value
        else
          said[#said + 1] = ("line %d: `glass` is none, frosted or clear, "
                             .. "not `%s`"):format(n, value)
        end
      elseif key == "grain" then
        local v = math.tointeger(tonumber(value))

        if v and v >= 0 and v <= theme.GRAIN_MOST then
          out[key] = v
        else
          said[#said + 1] = ("line %d: `grain` is a number of levels from 0 "
                             .. "to %d, not `%s`"):format(n, theme.GRAIN_MOST, value)
        end
      elseif GLASS_POINTS[key] or GLASS_PERCENT[key] then
        local v = math.tointeger(tonumber(value))
        local most = GLASS_POINTS[key] and theme.GLASS_POINTS_MOST or 100
        local unit = GLASS_POINTS[key] and "points" or "percent"

        if v and v >= 0 and v <= most then
          out[key] = v
        else
          said[#said + 1] = ("line %d: `%s` is a number of %s from 0 to %d, "
                             .. "not `%s`"):format(n, key, unit, most, value)
        end
      elseif STYLED[key] then
        -- A desktop's style, not a look's (`desktops.lua`, M.STYLE).
        said[#said + 1] = ("line %d: `%s` is a desktop's style, said in its "
                           .. ".desktop file, not a look's"):format(n, key)
      elseif key == "glass_windows" then
        -- `yes` or `no`, which is what a person writing a theme file would
        -- try first, and the only two words this format has.
        if value == "yes" or value == "no" then
          out[key] = (value == "yes")
        else
          said[#said + 1] =
            ("line %d: `%s` is yes or no, not `%s`"):format(n, key, value)
        end
      else
        local c = colour(value)

        if c then
          out[key] = c
        else
          said[#said + 1] =
            ("line %d: `%s` is not #rrggbb"):format(n, value)
        end
      end
    end
  end

  for k, v in pairs(theme.GLASS_NONE) do
    if out[k] == nil then out[k] = v end
  end
  out.corner = theme.CORNER             -- every look's, never its own

  return out, said
end

--
-- Read one from the namespace, so a theme can be a file on the disk that
-- nobody rebuilt anything to install.
--
function theme.load(path, base)
  local text = fs.read(path)

  if type(text) ~= "string" then
    return nil, tostring(path) .. ": no such theme"
  end

  return theme.read(text, base)
end

--
-- The palette in force, as a flat table of just the tokens.
--
-- This is what crosses to every window when the appearance changes, and it
-- has to be the *values* rather than the name. A name only works while both
-- sides already hold the same palettes - which was true when there were two
-- of them compiled in, and stopped being true the moment a theme could be a
-- file somebody wrote. An application cannot look up a theme it has never
-- read.
--
-- Twenty numbers and a string, which is nothing against a 2048-byte
-- message, and it means a theme loaded from a disk works in every window
-- without any of them knowing the file existed.
--
function theme.current()
  local out = {}

  for _, k in ipairs(theme.tokens) do out[k] = theme[k] end

  return out
end

--
-- Install a palette under a name, which is what makes a loaded file appear
-- in `appearance` beside the ones that ship.
--
function theme.install(key, palette)
  theme.palettes[key] = palette

  return palette
end

--------------------------------------------------------------------------
-- The one that is in force.
--
-- Fields are copied into this table rather than the table being swapped,
-- for the reason at the top of the file.
--------------------------------------------------------------------------

--
-- **The colours, and only the colours.** This copied every field of the
-- palette it was given, which was the same thing while a palette held
-- nothing else. Since a theme carries its faces too, the copy would have
-- put a theme's `fonts` over `theme.fonts` - the faces this process has in
-- force - in every window that was sent the palette, without a single face
-- being loaded to match. The faces are applied on purpose, by whoever
-- chooses the theme; applying a palette never touches them.
--
theme.STYLE = { "flat", "title_bars", "shadow" }

for _, k in ipairs(theme.STYLE) do STYLED[k] = true end

-- What each is where nothing says it: a desktop file that leaves one out,
-- and a window manager started with no desktop - the harness's, which
-- names its programs. Every desktop that ships says all of them.
theme.STYLE_NONE = { flat = false, title_bars = true, shadow = theme.SHADOW }

-- One of them as a desktop gives it: the yes or no as true or false, the
-- shadow as points.
local function styled(k, v)
  if k == "shadow" then
    return math.tointeger(tonumber(v)) or theme.STYLE_NONE.shadow
  end

  if v == nil then return theme.STYLE_NONE[k] end

  return v and true or false
end

-- The window manager's, from the desktop it started (`desktops.lua`): worn
-- now and over every look applied after.
function theme.wear(style)
  theme.style = {}

  for _, k in ipairs(theme.STYLE) do
    theme.style[k] = styled(k, style and style[k])
    theme[k] = theme.style[k]
  end

  theme.metrics.shadow = theme.shadow
end

function theme.apply(palette)
  if type(palette) == "string" then
    palette = theme.palettes[palette]
  end

  if type(palette) ~= "table" then
    return nil, "no such palette"
  end

  for _, k in ipairs(theme.tokens) do
    if palette[k] ~= nil then theme[k] = palette[k] end
  end

  -- A look that names no bar of its own has its tab's - and never the bar
  -- of the look before it, which a token left as it was would keep.
  if palette.strip == nil and palette.tab ~= nil then theme.strip = palette.tab end
  if palette.strip_text == nil and palette.tab_text ~= nil then
    theme.strip_text = palette.tab_text
  end
  if palette.overlay == nil then theme.overlay = theme.OVERLAY end
  if palette.overlay_text == nil then theme.overlay_text = theme.OVERLAY_TEXT end

  -- **The desktop's style over whatever came** (`theme.wear`): in the
  -- window manager, the desktop's - `flat`, `title_bars` and `shadow` - so a look cannot bring them; every other
  -- process takes them from the palette the window manager sends, which
  -- carries them. A palette that names none, with no style worn - a look
  -- read from a file - wears `STYLE_NONE`, rather than the last one's:
  -- from Plex to Classic, every control stayed flat until the window was
  -- opened again, while `flat` was a look's.
  for _, k in ipairs(theme.STYLE) do
    if theme.style then
      theme[k] = theme.style[k]
    else
      theme[k] = styled(k, palette[k])
    end
  end

  -- A palette that says nothing of glass - a built-in one, or one an older
  -- Preferences sent - is not glass, whatever the look before it was.
  for k, v in pairs(theme.GLASS_NONE) do
    if palette[k] == nil then theme[k] = v end
  end

  -- A look's own glass, kept, and Appearance's Transparency over it. A
  -- palette that carries `transparency` is one the window manager worked
  -- out already (`theme.transparent`) and is worn as it came; a look read
  -- from a file is worked out here, at the choice in force.
  theme.own_glass = {}
  for k in pairs(theme.GLASS_NONE) do theme.own_glass[k] = theme[k] end
  if palette.transparency == nil and theme.transparency then
    theme.transparent(theme.transparency)
  end

  -- **`panel`: the quiet ground beside or below a window's page** - a
  -- sidebar, a foot - derived, never named: 330 thousandths from `window`
  -- to `line_soft`, as `docs/preferences.html` draws it (`theme.mix`).
  -- Ten panels in eight applications each worked it out for themselves
  -- until Liquid Glass (L4) needed them to be glass: one name, and the kit
  -- answers it with the look's tint where the window is glass.
  theme.panel = theme.mix(theme.window, theme.line_soft, 330)

  -- A window's corner is every look's (`theme.read`); its shadow the
  -- desktop's, just put in force above. A palette from before the corner
  -- was said leaves it as it is.
  if palette.corner ~= nil then theme.metrics.corner = palette.corner end
  theme.metrics.shadow = theme.shadow

  return theme
end

--
-- **Appearance's Transparency put in force** (A4): the glass keys worked
-- out from the look's own (`theme.own_glass`) and the choice. Called by
-- the window manager, which hands the result to every window.
--
function theme.transparent(kind)
  if not TRANSPARENCY_KNOWN[kind] then kind = theme.TRANSPARENCY_DEFAULT end
  theme.transparency = kind

  local own = theme.own_glass or theme.GLASS_NONE

  for k in pairs(theme.GLASS_NONE) do
    local v = own[k]
    if v == nil then v = theme.GLASS_NONE[k] end
    theme[k] = v
  end

  if kind == "off" or kind == "tinted" then
    for k, v in pairs(theme.GLASS_NONE) do theme[k] = v end
  elseif not theme.glassy() then
    theme.glass = "frosted"
    theme.glass_tint = (theme.GLASS_ANY_ALPHA << 24) | ((theme.window or 0) & 0xffffff)
    theme.glass_blur = theme.GLASS_ANY_BLUR
    theme.glass_windows = false
  end

  return kind
end

--
-- **Whether the look in force is glass** (Liquid Glass LG4): a glass kind
-- and a tint to see it through. A floating surface - the dock, a banner, a
-- menu - asks this before painting its ground as the tint and leaving the
-- frosting to the window manager; one question, asked in one place.
--
function theme.glassy()
  return theme.glass ~= nil and theme.glass ~= "none" and (theme.glass_tint or 0) ~= 0
end

--
-- **Whether a window's own ground is glass**: a glass look whose windows
-- are - Liquid Glass's - and not Starlight's, whose glass is the dock's,
-- the menus' and the banners' and whose windows keep their ground.
--
function theme.glass_window()
  return theme.glassy() and theme.glass_windows ~= false
end

--
-- **Whether a window the kit draws is glass** (A4b): a popup - the
-- launcher pad, quick settings - is a floating surface, glanced at as a
-- menu is, so it is glass whenever the look or Appearance's Transparency
-- is, Starlight's and a look given the wallpaper's glass included; an
-- ordinary window only where the look's windows are glass. One question,
-- asked by the kit for the ground and by the window manager for the frost.
--
function theme.glass_for(popup)
  if popup then return theme.glassy() end
  return theme.glass_window()
end

--
-- **A window's glass**: the tint, its alpha taken halfway to opaque. The
-- dock, a banner and a menu are glanced at; a window is read, for minutes,
-- and its dimmer words over a vivid wallpaper at the dock's 40% were
-- legible and tiring. Liquid Glass Night's #66 becomes #b3, Liquid Glass's
-- #57 #ab - still the wallpaper's colour through it, quieter. A choice of
-- weight that the eye decides, written in one place to be tuned.
--
function theme.glass_ground()
  local tint = theme.glass_tint or 0
  local a = tint >> 24

  return ((a + (255 - a + 1) // 2) << 24) | (tint & 0xffffff)
end

-- Whatever a caller hands over on top of a palette: the desktop colour is
-- chosen separately from the palette it sits with, so a light theme with a
-- dark desktop is a thing somebody can have.
function theme.override(fields)
  if type(fields) ~= "table" then return theme end

  for k, v in pairs(fields) do
    if type(v) == "number" then theme[k] = v end
  end

  return theme
end


--------------------------------------------------------------------------
-- Chrome that is not flat.
--
-- The kit drew one-pixel bevels and no gradients, and said so in
-- `themes.lua`, on the grounds that a flat colour reading *as* a gradient
-- was honest and cheap. The bevels stay - they are the sentence about what
-- a control does - but the flat chrome underneath them was the one place
-- the look read as unfinished rather than as restrained.
--
-- **This is Lua painting a row at a time, and that is not the pixel loop
-- the rules forbid.** A row is a `fill`, which is a C span; a 20-row tab is
-- twenty crossings of the boundary and twenty tight loops on the far side
-- of it. What Lua does here is choose twenty colours, which is arithmetic
-- on twenty numbers. Moving that into C would buy twenty subtractions and
-- cost a primitive.
--------------------------------------------------------------------------

local function clamp(v)
  return (v < 0) and 0 or ((v > 255) and 255 or v)
end

--
-- The same colour, carried towards white or towards black.
--
-- Per channel and unweighted, which is wrong for a perceptual lightening
-- and exactly right here: over the ten or so counts a chrome gradient
-- moves, the hue does not visibly shift, and anything cleverer would need
-- a colour space this kit has no other use for.
--
function theme.lift(c, amount)
  return 0xff000000
         | (clamp(((c >> 16) & 0xff) + amount) << 16)
         | (clamp(((c >>  8) & 0xff) + amount) <<  8)
         |  clamp(( c        & 0xff) + amount)
end

--
-- **Part of the way from one colour to another**, `t` in thousandths.
--
-- For a surface a mockup draws that no token names, where the surface is
-- plainly *between* two that do: `docs/preferences.html`'s sidebar is
-- `#f1f2f4`, and the page it sits beside is `#fafafb` and every rule on it
-- `#e0e2e6` - so the sidebar is 300 thousandths of the way from `window` to
-- `line_soft`, to within a unit, in the look it was drawn in. Named that
-- way it is right in all five looks at once, where a sixth token would be
-- five more colours somebody has to choose and keep in step.
--
function theme.mix(a, b, t)
  local function ch(shift)
    local x, y = (a >> shift) & 0xff, (b >> shift) & 0xff
    return (x + ((y - x) * t + 500) // 1000) << shift
  end

  return 0xff000000 | ch(16) | ch(8) | ch(0)
end

--
-- The two ends of a piece of chrome, from the one colour a theme names.
--
-- Derived rather than named, and this is the opposite call from the one
-- `edge_light` and `edge_dark` got at the top of this file - so it is worth
-- saying why they differ. An edge is a single pixel doing a *semantic* job,
-- and on the dark palette a flatly-lightened highlight reads as fog: there
-- is no formula, so the palette names both. A gradient is twenty pixels
-- doing an *atmospheric* job, and over ten counts a flat lift is
-- indistinguishable from anything a formula could do better. Naming two
-- more colours per palette would be four more numbers in every theme, and
-- every one of them would be the base plus ten.
--
-- Light from above, which is where every bevel in this kit already puts it.
--
function theme.chrome(base)
  -- A flat look has no ramp: the bar is one colour, which is what makes a
  -- title bar read as a surface rather than as a moulding. The pair is
  -- still returned, because every caller draws a gradient and a gradient
  -- between one colour and itself is a fill.
  if theme.flat then return base, base end

  return theme.lift(base, 13), theme.lift(base, -9)
end

--
-- A vertical gradient, one span per row.
--
-- **The ramp is measured over `[y0, y0 + span)`, not over the rectangle
-- being painted**, and that is why this takes nine arguments rather than
-- seven. It was written for a window manager that composed in Lua, clipped
-- to the damage rectangle, so a title bar arrived here in slices; a ramp
-- that ran over each slice would restart at every damage boundary. Nothing
-- composes in Lua any more, and every caller today - `ui.menubar`, the
-- menu bar across the screen, the window manager's strip - paints a whole
-- band and passes its own extent, so a slice is something the arguments
-- allow rather than something that arrives.
--
-- `dst` is anything with `fill(x, y, w, h, colour)`, which is both a
-- surface and a `gc`. The window manager's strip paints onto one and the
-- kit's widgets through the other, and neither needs to know which this is.
--
function theme.vgradient(dst, x, y, w, h, top, bottom, y0, span)
  if w <= 0 or h <= 0 then return end

  y0   = y0 or y
  span = span or h

  -- The last row of the ramp, and never zero: a one-row band is entirely
  -- its own top, and dividing by `span - 1` would be a divide by zero.
  local last = (span > 1) and (span - 1) or 1

  local tr, tg, tb = (top >> 16) & 0xff, (top >> 8) & 0xff, top & 0xff
  local dr = ((bottom >> 16) & 0xff) - tr
  local dg = ((bottom >>  8) & 0xff) - tg
  local db = ( bottom        & 0xff) - tb

  for i = 0, h - 1 do
    -- Where this row sits in the ramp, clamped: a caller may paint rows
    -- outside the band, and they take the nearest end rather than a colour
    -- off the end of it.
    local t = y + i - y0

    if t < 0 then t = 0 elseif t > last then t = last end

    dst:fill(x, y + i, w, 1,
             0xff000000
             | ((tr + dr * t // last) << 16)
             | ((tg + dg * t // last) <<  8)
             |  (tb + db * t // last))
  end
end

-- **IBM Plex, since 19 September 2026** (`docs/styleguide.html`, roadmap 5).
--
-- It was `spleen` in all four roles, an 8 by 16 bitmap: exact, free, and
-- what every display test was written against - and what made a finished
-- desktop look like a terminal that had grown windows. Diego drew the
-- mockups in Plex, said "the fonts used in the screenhot look great", and
-- approved the style guide that proposes it: "Style guide looks great".
--
-- The bitmap is still in the image and still the right answer for a console
-- at a fixed size; `spleen` names it, and a person or an application that
-- asks for it gets it.
--
-- Four of them, because the four places text appears do not want the same
-- face: a title bar is a label on chrome and can carry a face with some
-- character in it, a widget font has to still work at every size in every
-- list in the system, a paragraph wants something to read, and a terminal
-- wants a fixed width or its columns stop lining up. One setting for all
-- four could only ever be wrong for three of them.
--
-- The title was part of `ui` until somebody chose a display face for their
-- title bars and got it in every list as well, which is the whole argument
-- for splitting it: the settings you *want* to make are the roles.
--
-- **The roles, in one place.** Three loops named them - the window
-- manager's `apply_fonts`, its startup line, and the kit's `apply_fonts` -
-- so a fifth role meant finding all three, and the fifth role is exactly
-- what was being added when this was written.
--
theme.roles = { "ui", "title", "text", "mono", "heading", "label" }

--
-- **The type scale** (`docs/astra.md` 3.2 and decision 5, A1; `hig.md`
-- 11a). Applications that wanted a hierarchy each picked their own size -
-- 12, 13, 14, 15, 19, 21, 22, 24 across sixteen files - because every role
-- is 18 and a heading differs from text by weight alone, as the mockups
-- draw it. So the steps above and below are named here, once:
--
--   caption   13   the label face   a card's small line, a panel's title
--   small     15   the text face    who and when, a note under a row
--   body      18   = `text`         and `ui`, the roles themselves
--   title     18   = `title`        semibold
--   page      22   the heading face a page's own heading
--   display   28   the title face   one large figure or name
--   figure    72   the title face   the one reading a window exists to show
--
-- **Figure is the drawing's 56**, Weather's temperature now (`weather.md`
-- decision 6, agreed 6 December 2026), carried across by the one number
-- that converts a drawing's size into this one (1.30, below) - as `text`
-- is the drawings' 13.85 at 18. Written as 56 here it would be a third
-- smaller than the page it was agreed on.
--
-- **A step is a size on a role's face, not a face of its own.** It follows
-- whatever face the role has in the look, and its size is the same in
-- every look, since no look changes the layout (`hig.md` 13). Drawn
-- through `ui.type(name)`, which is `ui.sized(role, px)`: made the first
-- time a window asks, so a process that draws no caption loads none.
--
-- **The group heading stays 18.** `heading` is the label above a group -
-- the mockups' 12.5, the size of the words beside it - and Diego chose,
-- on 4 December 2026, to keep it so and give a page's heading a step of
-- its own: "New size for page headings".
--
theme.scale = {
  caption = { role = "label",   px = 13 },
  small   = { role = "text",    px = 15 },
  page    = { role = "heading", px = 22 },
  display = { role = "title",   px = 28 },
  figure  = { role = "title",   px = 72 },
}

--
-- **The sizes are the mockups', through the one number that converts
-- them** (`roadmap.md` 5zp). Diego, 24 September 2026, with the mockups
-- beside the machine: "I prefer the mockups size", "make the screen match
-- the mockup sizes", "Not the other way around".
--
-- A size here and a size in a browser do not mean the same thing, and that
-- is the whole of why they drifted. `stbtt_ScaleForPixelHeight(px)` fits
-- the face's entire ascent-to-descent into `px`; CSS `font-size` fits the
-- *em*. IBM Plex's `hhea` is 1025 up and 275 down on a 1000 em, so every
-- size here is **1.30 times the CSS size it matches**:
--
--   mockup (CSS)          role       here        as CSS
--   13.5  window text     text       18          13.85
--   12.5  controls, lists ui         18          13.85
--   12.5  group labels    heading    18 semi     13.85
--   14    titles          title      18 semi     13.85
--
-- **Controls and lists are a size above their drawing, at Diego's
-- asking.** 24 September, on 0.10.151 in QEMU, with a menu open: "i thing
-- we still need to push the regular font up a point or two as toy see
-- items in menus look small compared to the height of the selection". The
-- row had grown to the drawings' 32 in 0.10.149 and its words had stayed
-- at 12.3, so a highlight was more than twice the letters it lit. The
-- drawings are a guide to proportion, and this is the proportion on the
-- machine (`roadmap.md` 5zz).
--
-- The machine's "16" was a 12.3 px em all along, where the page drew the
-- words a person reads most at 13.5 - about a tenth smaller, on every
-- label in the system. `docs/looks.html` drew the bar at 16 *CSS* pixels
-- and the number was carried across as though it meant the same here,
-- which is how the gap arrived on the first day.
--
-- **Two sizes for words, because the mockups draw two.** Window text and
-- labels at 13.5, controls and lists at 12.5. The kit drew both in `ui`,
-- which is why `ui.label` draws in `text` now.
--
theme.fonts = {
  -- Controls: the words on a button, in a dropdown, a list of files, a
  -- menu, the Open window. 16 from 22 September - Diego on the ThinkPad,
  -- "fonts look smaller than on qemu", which landed on the mockups' 12.5 -
  -- and 18 from 24 September, when the rows it sits in grew to 32 (above).
  ui      = { font = "ibmplexsans", px = 18 },

  -- A window's title, on its tab. The mockups' 14 semibold - the same face
  -- and weight as the title inside a Preferences or Tracker header, so a
  -- window names itself once in one voice.
  --
  -- It was Plex Sans Condensed at 14 until 0.10.146, which as CSS was
  -- 10.8: two sizes and a narrower face below everything around it.
  -- Condensed because a tab used to be only as wide as its title, which it
  -- has not been since 0.10.141.
  title   = { font = "ibmplexsans-semibold", px = 18 },

  -- Words a person reads rather than presses: labels, a row's name, the
  -- sidebar, a header's sentence, running text. The mockups' 13.5.
  text    = { font = "ibmplexsans", px = 18 },

  -- The terminal and Log View, whose columns have to line up. **16, and
  -- no mockup draws it at real scale** - `docs/desktop.html` is a
  -- thumbnail of the whole desktop and cannot say how large anything is.
  -- Diego, on the ThinkPad, 22 September: "the monospace font in terminal
  -- and log view needs to be 16px at least"; and each of those windows
  -- has a size of its own in its `...` menu.
  mono    = { font = "ibmplexmono", px = 16 },

  -- A heading inside a window - "Look", "Size", a group's name above its
  -- card. The same size as a control, set apart by weight rather than by
  -- size, as the mockups draw it - so it went to 18 with `ui`.
  heading = { font = "ibmplexsans-semibold", px = 18 },

  -- The name of a thing: a settings row's name, the chosen place in a
  -- sidebar. The mockups' 13.5 at weight 500 - the reading size, set apart
  -- from a note under it by weight rather than by size.
  label   = { font = "ibmplexsans-medium", px = 18 },
}

--
-- **These are the looks' faces** (`roadmap.md` 5y): every look names the
-- same six, so the kit's own defaults are that set rather than one of
-- their own - a machine nobody has set up and a machine in Plex draw the
-- same words.
--

-- The same, kept as they ship and never changed: `theme.fonts` is what is
-- in force and follows every choice, so a theme that inherited from *it*
-- would inherit whatever somebody last picked - which is a hidden rule of
-- exactly the kind a theme naming its faces exists to remove.
theme.default_fonts = {}

for role, f in pairs(theme.fonts) do
  theme.default_fonts[role] = { font = f.font, px = f.px }
end

-- And the two palettes compiled in here name them too, so every theme the
-- Appearance panel lists says how its words look.
for _, name in ipairs({ "dark", "light" }) do
  local fonts = {}

  for role, f in pairs(theme.default_fonts) do
    fonts[role] = { font = f.font, px = f.px }
  end

  theme.palettes[name].fonts = fonts
end

theme.apply("dark")

return theme
