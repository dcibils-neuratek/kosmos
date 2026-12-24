-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- signalpath: what happens to a song between its file and the speaker, a
-- stage at a time, and the panel that shows it.
--
--   local stages, verdict, exact = signalpath.of{ path =, source =, stream =, device = }
--   root:add(signalpath.panel{ x =, bottom =, read = function() return stages, verdict, exact end,
--                              outputs = function() return rows end })
--
-- The audio server says what reached the output (`audio.streams`): this only
-- puts it in order and in words.

local signalpath = { W = 500 }

local ROW = 44
local TOP = 58                  -- the panel's title and the line under it
local FOOT = 62                 -- the verdict and the Output button

function signalpath.khz(rate)
  if not rate or rate == 0 then return "?" end
  if rate % 1000 == 0 then return tostring(rate // 1000) end

  return ("%.1f"):format(rate / 1000)
end

local function format_words(rate, bits)
  local words = signalpath.khz(rate) .. " kHz"

  return bits and bits ~= 0 and ("%s / %d-bit"):format(words, bits) or words
end

local function listed(words)
  if #words < 2 then return words[1] or "" end

  return table.concat(words, ", ", 1, #words - 1) .. " and " .. words[#words]
end

--
-- The stages of a song: `{ title, detail, format, changed }`, then the
-- verdict and whether the file's samples reached the speaker unchanged.
--
-- `o.path` is the file and `o.source` what the queue knows of it; `o.stream`
-- is its entry from `audio.streams`, `o.others` the names of the programs
-- heard with it, `o.master` the system's volume (256 is full) and
-- `o.master_muted`; `o.device` is the entry playing from `audio.devices`;
-- `o.equaliser` names the preset when it is on, and `o.fading` says a
-- crossfade is under way.
--
function signalpath.of(o)
  local src, st, dev = o.source, o.stream, o.device

  if not src or not st or not dev then return {}, "Play a song to see its path.", false end

  local out, by, advice = {}, {}, nil
  local why = {}

  for word in (st.why or ""):gmatch("%a+") do why[word] = true end

  local function stage(title, detail, format, changed, blame, help)
    out[#out + 1] = { title = title, detail = detail, format = format, changed = changed or false }

    if changed then
      by[#by + 1] = blame
      advice = advice or help
    end
  end

  local folder, file = (o.path or ""):match("^(.*)/([^/]*)$")
  local kind = src.format or "PCM"

  stage("The file", (file or o.path or "") .. (folder and " in " .. folder or ""),
        src.lossless and kind .. " " .. format_words(src.rate, src.bits)
        or (src.bitrate or 0) > 0 and ("%s %d kbps"):format(kind, src.bitrate // 1000)
        or kind .. " " .. format_words(src.rate))
  stage("Decoded", src.lossless and "every sample as it was recorded" or "back into samples",
        format_words(src.rate, src.lossless and src.bits or nil))

  if src.gain then
    stage("Even Volume", "played as loud as the other songs", ("%+.1f dB"):format(src.gain), true,
          "Even Volume", "Turn Even Volume off to keep the samples as they are.")
  end

  if o.fading then
    stage("Crossfade", "over the end of the song before it", "fading in", true, "the crossfade")
  end

  if why.effects then
    stage("Equaliser", o.equaliser or "an effect on this sound", "changed", true, "the equaliser",
          "Turn the equaliser off to keep the samples as they are.")
  end

  if why.volume then
    local parts = {}

    if st.muted or o.master_muted then parts[#parts + 1] = "muted" end
    if st.gain ~= 256 then parts[#parts + 1] = ("Music at %d%%"):format((st.gain * 100 + 128) // 256) end

    if (o.master or 256) ~= 256 then
      parts[#parts + 1] = ("the system at %d%%"):format((o.master * 100 + 128) // 256)
    end

    if st.balance ~= 0 then parts[#parts + 1] = "balanced to one side" end

    stage("Volume", #parts > 0 and table.concat(parts, ", ") or "not full", "changed", true,
          "the volume", "Set the volume to full to keep the samples as they are.")
  else
    stage("Volume", "full", "unchanged")
  end

  if why.mixed then
    stage("Mixed", o.others and #o.others > 0 and "with " .. listed(o.others) or "with another sound",
          "changed", true, "another sound")
  end

  if why.rate then
    local rates = {}

    for i, r in ipairs(dev.offers and dev.offers.rates or {}) do rates[i] = signalpath.khz(r) end

    stage("Converted", #rates > 0 and "the speaker takes " .. listed(rates) .. " kHz"
          or "to what the speaker takes", "to " .. signalpath.khz(dev.rate) .. " kHz", true,
          "the speaker's rate")
  end

  if why.narrowed then
    stage("Shortened", ("from %d bits a sample"):format(st.bits), ("to %d-bit"):format(dev.bits), true,
          "the speaker's bits")
  end

  stage("The speaker", dev.name .. (dev.kind == "usb" and " over USB" or ""),
        format_words(dev.rate, dev.bits))

  if #by > 0 then
    -- Advice only where following it is enough.
    return out, "Changed by " .. listed(by) .. "." .. (#by == 1 and advice and " " .. advice or ""), false
  end

  -- Something the stages above have no name for.
  if not st.exact then return out, "Changed on the way to the speaker.", false end

  if src.lossless then
    return out, "Bit-perfect. Every sample in the file reaches the speaker as it is.", true
  end

  return out, ("Nothing is changed after decoding. %s leaves out some of the sound when a file is made.")
              :format(kind), true
end

--
-- The panel: its foot at `spec.bottom`, as tall as the stages need. `read`
-- gives what `of` returned, and `outputs` the rows of the output's menu.
--
function signalpath.panel(spec)
  local ui = use("/Kosmos/Libraries/ui.lua")
  local W = signalpath.W
  local v = ui.view{ x = spec.x, y = 0, w = W, h = TOP + FOOT, hidden = true, follow = spec.follow,
                     name = "Signal path" }
  local stages, verdict, exact = {}, "", false
  local choose = ui.button{ x = W - 18 - 84, y = 0, w = 84, h = 31, text = "Output" }

  function choose.on_click()
    local rows = spec.outputs()

    if #rows > 0 then
      v.window:open_menu(v.window.origin_x + v.x + choose.x, v.window.origin_y + v.y + choose.y,
                         rows, true)
    end
  end

  v:add(choose)

  -- What is shown read again, the foot of the panel kept where it is.
  function v:refresh()
    stages, verdict, exact = spec.read()

    local bottom = spec.bottom()

    self.h = TOP + #stages * ROW + FOOT
    self.y = bottom - self.h
    choose.y = self.h - 15 - choose.h
    self.dirty = true
  end

  -- The stages as lines, for a reader and a log.
  function v:said()
    local lines = {}

    for i, s in ipairs(stages) do
      lines[i] = ("%s: %s, %s%s"):format(s.title, s.detail, s.format, s.changed and " *" or "")
    end

    lines[#lines + 1] = verdict
    return lines
  end

  v.read = function(self) return table.concat(self:said(), "\n") end

  function v:draw(g)
    local theme = ui.theme
    local tall = gfx.height("ui")
    local warning = ui.warning_colours()

    g:fill_round(0, 0, W, self.h, theme.raised, theme.radius.card)
    g:frame_round(0, 0, W, self.h, theme.line, theme.radius.card)
    g:text(18, 14, "Signal path", theme.text, nil, "label")
    g:text(18, 34, "From the file to the speaker", theme.text_dim, nil, "ui")

    for i, s in ipairs(stages) do
      local y = TOP + (i - 1) * ROW
      local colour = s.changed and warning or theme.good
      local wide = gfx.measure(s.format, "ui")

      if i < #stages then
        g:fill(23, y + 12, 2, ROW, stages[i + 1].changed and warning or theme.good)
      end

      g:fill_round(18, y + 4, 12, 12, colour, 6)
      if not s.changed then g:fill_round(20, y + 6, 8, 8, theme.raised, 4) end

      g:text(42, y, s.title, theme.text, nil, "ui")
      g:text(42, y + tall + 2, ui.fitted(s.detail, W - 42 - 18, "ui"), theme.text_dim, nil, "ui")
      g:text(W - 18 - wide, y, s.format, s.changed and theme.text or theme.text_dim, nil, "ui")
    end

    for i, line in ipairs(ui.wrapped(verdict, choose.x - 18 - 12, "ui", 2)) do
      g:text(18, self.h - FOOT + 12 + (i - 1) * (tall + 2), line,
             exact and theme.good or theme.text, nil, "ui")
    end
  end

  -- A press on the panel's own ground stays in it.
  function v:mouse() return true end

  return v
end

return signalpath
