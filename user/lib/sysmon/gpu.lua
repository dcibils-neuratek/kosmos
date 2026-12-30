-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Graphics page: how busy the graphics chip is over the
-- last minute, what it is doing, the programs using it most, and four rows
-- that open: who holds its memory, its speed, power and memory over the
-- minute, the screen, and what the chip is.
--
--   local page = use("/Kosmos/Libraries/sysmon/gpu.lua").new{
--     S = S, w = 800, pace = function() return pace end, open = settings,
--     changed = function(key) end, show_program = function(id) end }
--
-- `open` keeps what is open: `gpu_memory`, `gpu_graphs`, `gpu_screen` and
-- `gpu_about`. The page draws what the window's sample heard and asks
-- nothing. Where there is no such chip it says so; the sidebar and the
-- Overview then have no row for it.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local rendering = use("/Kosmos/Libraries/rendering.lua")
local cpu_page = use("/Kosmos/Libraries/sysmon/cpu.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

local UNMEASURED = cpu_page.UNMEASURED
local NO_GPU = "No supported GPU"
local MEMORY_MB = 256                   -- the memory graph's scale
local SHOWN = 5                         -- the programs listed
local HELD = 6                          -- the holders `rows` names
local ENGINES = { "Render", "Blitter", "Video", "Video enhance" }

local function mb(bytes) return ("%.1f MB"):format(bytes / 1048576) end
local function whole_mb(bytes) return ("%.0f MB"):format(bytes / 1048576) end
local function percent(v) return ("%d%%"):format(math.floor((v or 0) * 100 + 0.5)) end
local function busy_words(v) return ("%d%% busy"):format(math.floor((v[1] or 0) + 0.5)) end

local function clock_words(s)
  return s.mhz > 0 and parts.thousands(s.mhz) .. " MHz" or "Asleep"
end

local function buffer_bytes(s)
  local bytes = 0

  for _, b in ipairs(s.buffers) do bytes = bytes + b.bytes end

  return bytes
end

function M.new(spec)
  local S = spec.S
  local pace = spec.pace
  local open = spec.open
  local prefix = spec.prefix or "sysmon: gpu"
  local page = { name = "gpu", title = "Graphics", w = spec.w, hits = {} }

  parts.opens(page, open, spec.changed)

  -- The chip's snapshot, its rates and its power, as the sample last heard.
  local function now() return S.gpu_lib and S.gpu.now or nil end
  local function rate() return S.gpu_lib and S.gpu.rate or nil end
  local function vendor(device) return S.gpu_lib.vendor(device) end
  local function watts() return S.gpu_lib and S.gpu.watts or nil end

  -- An Intel chip on the processor's die has no sensor of its own.
  local function temperature_words()
    local heat = S.hot.heat

    return heat and heat.temp_c and ("%d °C, the package's"):format(heat.temp_c) or UNMEASURED
  end

  local function figures(s)
    local out = { { percent(S.gpu.busy), "Busy" }, { clock_words(s), "Speed" } }

    if watts() then out[#out + 1] = { ("%.1f W"):format(watts()), "Power" } end
    out[#out + 1] = { whole_mb(buffer_bytes(s)), "Memory" }

    return out
  end

  local CELLS = { of = 2, bars = 30, tall = 38, columns = S.columns, most = 100 }

  local function doing()
    local r = rate() or {}

    return { { name = "Drawing", value = percent(r.render), history = S.gpu_render_h, tell = busy_words },
             { name = "Copying", value = percent(r.blitter), history = S.gpu_blitter_h, tell = busy_words } }
  end

  -- The programs that kept it busy in the last minute, the most first.
  local function using()
    local out = {}

    for i, p in ipairs(S.gpu_programs or {}) do
      if i > SHOWN then break end
      out[i] = p
    end

    return out
  end

  -- What each program holds of its memory, the most first.
  local function holders(s)
    local by, out = {}, {}

    for _, b in ipairs(s.buffers) do
      local name = S:holder(b.holder)

      if not by[name] then
        by[name] = { name = name, bytes = 0 }
        out[#out + 1] = by[name]
      end

      by[name].bytes = by[name].bytes + b.bytes
    end

    table.sort(out, function(a, b) return a.bytes == b.bytes and a.name < b.name or a.bytes > b.bytes end)

    for i, h in ipairs(out) do out[i] = { h.name:gsub("^the ", "The "), files.size(h.bytes) } end
    if #out == 0 then out[1] = { "Nobody", "Nothing now" } end

    return out
  end

  -- The graphs that open: each a name, its samples, its most and its words.
  local function graphs(s)
    local out = { { "Speed, up to " .. parts.thousands(s.max_mhz) .. " MHz", S.gpu_clock_h, 100,
                    function(v) return parts.thousands(math.floor((v[1] or 0) * s.max_mhz / 100 + 0.5)) .. " MHz" end } }

    if watts() then
      local top = math.max(5, math.ceil(ui.history.most(S.gpu_watts_h) / 5) * 5)

      out[2] = { ("Power, up to %d W"):format(top), S.gpu_watts_h, top,
                 function(v) return ("%.1f W"):format(v[1] or 0) end }
    end

    out[#out + 1] = { ("Memory, up to %d MB"):format(MEMORY_MB), S.gpu_mem_h, 100,
                      function(v) return ("%.0f MB"):format((v[1] or 0) * MEMORY_MB / 100) end }
    return out
  end

  local function screen_facts(s)
    local r, mode = rate(), S.render_mode

    return {
      { "Size", s.width > 0 and ("%d \u{d7} %d"):format(s.width, s.height) or "None" },
      { "Refreshes", r and ("%.0f a second"):format(r.frames) or "-" },
      { "New pictures shown", r and ("%.0f a second"):format(r.flips) or "-" },
      { "Missed", s.underrun and "Some" or "None" },
      { "Drawn by", mode and rendering.name(mode) or "-", span = 2 },
      { "Needs", mode and rendering.MODES[mode] and rendering.MODES[mode].needs:gsub("^%l", string.upper) or "-", span = 2 },
    }
  end

  local function about_facts(s)
    local r = rate()

    return {
      { "Model", ("%s %s"):format(vendor(s.device) == 0x8086 and "Intel" or "AMD", s.model), span = 2 },
      { "Speed range", ("%d to %s MHz"):format(s.min_mhz, parts.thousands(s.max_mhz)) },
      { "Asleep", r and percent(r.asleep) .. " of the time" or "-" },
      { "Vulkan", "1.4, Mesa anv" },
      { "Device", ("%04x:%04x"):format(vendor(s.device), s.device) },
      { "Temperature", temperature_words(), span = 2 },
    }
  end

  -- The rows that open: a key, a name, the note while closed, how tall what
  -- is under it is, and what draws it.
  local function folds(s, w)
    local function facts(key, name, list, note)
      return { key, name, note, parts.facts_height(w, list),
               function(g, x, y) parts.facts(g, page, x, y, w, list) end }
    end

    local shown = graphs(s)
    local lines = (#shown + 1) // 2

    return {
      facts("gpu_memory", "Using its memory", holders(s), whole_mb(buffer_bytes(s))),
      { "gpu_graphs", "Speed, power and memory", nil, lines * (19 + parts.GRAPH) + (lines - 1) * 12,
        function(g, x, y)
          for i, one in ipairs(shown) do
            local cx, cw = ui.grid_column(w, (i - 1) % 2 + 1, nil, 2)

            parts.graph(g, x + cx, y + (i - 1) // 2 * (19 + parts.GRAPH + 12), cw, one[1], function(gx, gy, gw, gh)
              ui.history.draw(g, gx, gy, gw, gh, one[2],
                              { mode = "area", columns = S.columns, most = one[3], tell = one[4] })
            end)
          end
        end },
      facts("gpu_screen", "The screen", screen_facts(s),
            s.width > 0 and ("%d \u{d7} %d"):format(s.width, s.height) or "None"),
      facts("gpu_about", "About this graphics chip", about_facts(s)),
    }
  end

  function page:measure()
    local m = { list = {} }
    local s = now()
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.top = y

    if s then
      y = y + parts.top_height() + parts.HEAD_GAP
      m.heading = y
      y = y + parts.HEAD
      m.doing = y
      m.doing_h = 1 + 11 + ui.levels.height(2, CELLS) + 6 + parts.WHEN + 11 + 1
      y = y + m.doing_h + parts.HEAD_GAP
      m.using = y
      y = y + parts.HEAD
      m.programs, m.programs_n = y, #using()
      y = y + parts.programs_height(m.programs_n) + parts.HEAD_GAP
      m.folds, m.folds_h, m.list = y, 2, folds(s, m.w)

      for _, f in ipairs(m.list) do
        f.h = open[f[1]] and parts.FOLD_IN + f[4] + parts.FOLD_FOOT or 0
        m.folds_h = m.folds_h + parts.FOLD + f.h
      end

      y = y + m.folds_h
    else
      y = y + 2 + 2 * parts.ROW
    end

    self.h = y + L.page_foot
    self.m = m
    return m
  end

  -- Where the graph of the last minute is, or nil.
  function page:graph_box()
    if now() then return parts.top_graph(self.m, true) end
  end

  -- A program's row: its name, its last minute and its share now.
  local function draw_programs(g, m, list)
    local body = ui.type("body")
    local cx, cw = ui.grid_column(m.w, 3)
    local vx, vw = ui.grid_column(m.w, 4)

    parts.heading(g, m.x, m.using, m.w, "Using it most")
    parts.line(g, m.x + cx, m.using, 20, "The last " .. pace().span, theme.text_dim, ui.type("small"), false,
               theme.window)
    parts.line(g, m.x + vx + vw - 26, m.using, 20, "Busy", theme.text_dim, ui.type("small"), true, theme.window)
    ui.card_ground(g, m.x, m.programs, m.w, parts.programs_height(#list))

    if #list == 0 then
      parts.line(g, m.x + 15, m.programs + 1, parts.ROW, "Nothing in the last " .. pace().span, theme.text_dim, body)
    end

    for i, p in ipairs(list) do
      local y = m.programs + 1 + (i - 1) * parts.ROW
      local key = "program:" .. p.process
      local name = S:holder(p.process)

      ui.fold(g, m.x, y, m.w, { h = parts.ROW, name = name, goes = true, hot = page.hot == key,
                                first = i == 1, last = i == #list })
      ui.histogram(g, m.x + cx, y + 5, cw, parts.ROW - 10, p.history,
                   { columns = S.columns, bars = 30, most = 100, tell = busy_words })
      parts.line(g, m.x + vx + vw - 26, y, parts.ROW, parts.share{ tenths = math.floor(p.share * 1000 + 0.5) },
                 theme.text, body, true)
      parts.hit(page, m.x, y, m.w, parts.ROW, key, name, function() spec.show_program(p.process) end)
    end
  end

  function page:draw(g)
    local m, s = self.m, now()

    self.hits = {}

    if not s then
      local body = ui.type("body")

      ui.card_ground(g, m.x, m.top, m.w, 2 + 2 * parts.ROW)
      parts.line(g, m.x + 15, m.top + 1, parts.ROW, NO_GPU, theme.text, ui.type("heading"))
      parts.line(g, m.x + 15, m.top + 1 + parts.ROW, parts.ROW - 8, "The processor draws everything on this computer.",
                 theme.text_dim, body)
      return
    end

    parts.top(g, m.x, m.top, m.w, figures(s), "100%", pace(), function(x, y, w, h)
      ui.history.draw(g, x, y, w, h, S.gpu_h, { mode = "area", columns = S.columns, most = 100, tell = busy_words })
    end)

    parts.heading(g, m.x, m.heading, m.w, "What it is doing")
    ui.card_ground(g, m.x, m.doing, m.w, m.doing_h)
    ui.levels.draw(g, m.x, m.doing + 12, m.w, doing(), CELLS)
    parts.when(g, m.x + 15, m.doing + m.doing_h - 12 - parts.WHEN, m.w - 30, pace())

    draw_programs(g, m, using())

    ui.card_ground(g, m.x, m.folds, m.w, m.folds_h)

    local y = m.folds + 1

    for i, f in ipairs(folds(s, m.w)) do
      y = parts.fold(g, self, m.x, y, m.w, f[1], { name = f[2], note = f[3], first = i == 1, last = i == #m.list })
      if open[f[1]] then f[5](g, m.x, y + parts.FOLD_IN) end
      y = y + m.list[i].h
    end
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- Each engine's share, for `rows`: nothing sends the video engines work.
  local function engine_words(name)
    local r = rate()

    if r and name == "Blitter" then return ("Blitter  %.1f%%"):format(r.blitter * 100) end
    if r and name == "Render" then return ("Render  %.1f%%"):format((r.render or 0) * 100) end

    return name .. "  -"
  end

  --------------------------------------------------------------------------
  -- What it says.
  --------------------------------------------------------------------------

  -- The page's first line, when it is shown: the GPU, or why there is none.
  function page:heading()
    local s = now()

    return s and s.model or ("no GPU: " .. tostring(S.gpu_why))
  end

  -- A line a sample, for a suite (row 60): GPU Monitor's, as it was.
  function page:tell_line()
    local s, r = now(), rate()

    if not (s and r) then return nil end

    local users = {}

    for i, p in ipairs(using()) do users[i] = ("%s %.1f%%"):format(S:holder(p.process), p.share * 100) end

    return ("%s, %d MHz, asleep %.0f%%, %.1f frames a second, %.1f flips a second, %d buffers; used by %s")
           :format(s.model, s.mhz, r.asleep * 100, r.frames, r.flips, #s.buffers,
                   #users > 0 and table.concat(users, ", ") or "nobody")
  end

  --
  -- **What this page shows, a row of the inventory each** (rows 42-60), for
  -- `--tell`: under QEMU each says there is no GPU in its own place, so a
  -- row taken off the page is still missed.
  --
  function page:rows()
    local s, r = now(), rate()
    local why = tostring(S.gpu_why or "asking the GPU's driver")
    local none = "no GPU: " .. why
    local holders_ = {}

    for i, b in ipairs(s and s.buffers or {}) do
      if i > HELD then break end
      holders_[#holders_ + 1] = ("%s %dx%d %s %s"):format(S:holder(b.holder), b.width, b.height, mb(b.bytes), b.kind)
    end

    local function pct(v) return v and ("%.1f%%"):format(v * 100) or "-" end

    return {
      { 42, "The card", s and ("Intel | %s | %04x:%04x | %d to %d MHz"):format(s.model, vendor(s.device), s.device,
                                                                           s.min_mhz, s.max_mhz)
                          or (NO_GPU .. " | " .. why) },
      { 43, "The card's rates", s and ("clock %s, asleep %s"):format(clock_words(s), r and pct(r.asleep) or "-") or none },
      { 44, "Each engine", s and table.concat({ engine_words("Render"), engine_words("Blitter"),
                                                engine_words("Video"), engine_words("Video enhance") }, " | ")
                           or none },
      { 45, "Busy over the minute", s and ("%d columns, now %d%%"):format(#S.gpu_h,
                                       math.floor((S.gpu.busy or 0) * 100 + 0.5)) or none },
      { 46, "The clock over the minute", s and ("%d columns, of %d MHz"):format(#S.gpu_clock_h, s.max_mhz) or none },
      { 47, "Asleep (RC6), in the clock's heading", s and (r and pct(r.asleep) or "-") or none },
      { 48, "Memory over the minute", s and ("%d columns, against 256 MB"):format(#S.gpu_mem_h) or none },
      { 49, "The display", s and (r and ("%.0f flips of %.0f frames%s"):format(r.flips, r.frames,
                                         s.underrun and ", an underrun seen" or "") or "-") or none },
      { 50, "Who holds its memory", s and (#holders_ > 0 and table.concat(holders_, ", ") or "no buffers") or none },
      { 51, "Side: Utilisation", s and ("render %s, blitter %s"):format(r and pct(r.render or 0) or "-",
                                                                        r and pct(r.blitter) or "-") or none },
      { 52, "Side: Clock", s and (clock_words(s) .. " / " .. s.max_mhz .. " MHz") or none },
      { 53, "Side: Asleep (RC6)", s and (r and pct(r.asleep) or "-") or none },
      { 54, "Side: Power", (watts() and ("%.2f W"):format(watts()) or UNMEASURED) .. (S.gpu_lib and S.gpu.watts
                                               and (", %d columns"):format(#S.gpu_watts_h) or "") },
      { 55, "Side: Memory", s and (mb(buffer_bytes(s)) .. " in " .. #s.buffers .. " buffers") or none },
      { 56, "Side: Display", s and (s.width > 0 and ("%d x %d, %.0f Hz"):format(s.width, s.height,
                                                                              r and r.frames or 0) or "-") or none },
      { 57, "Side: the rendering mode", S.render_mode and rendering.name(S.render_mode) or "-" },
      { 58, "Side: Vulkan, OpenGL ES, the device", s and ("1.4, Mesa anv | not yet | %04x:%04x"):format(
                                                       vendor(s.device), s.device) or "- | not yet | -" },
      { 59, "No GPU", s and "a GPU is here" or (NO_GPU .. "; " .. why) },
      { 60, "--tell", "a line a sample while the page shows: " .. prefix .. " ..." },
    }
  end

  -- The GPU's temperature as the page says it, for `--tell` beside the rows.
  function page:temperature()
    return temperature_words()
  end

  page:measure()
  return page
end

return M
