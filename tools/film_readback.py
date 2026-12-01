#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A film recorded by Kosmos, read back inside Kosmos: two programs typed at
the guest's prompt, shared by the camera's suite (`run_record.py`) and the
Screen Recorder's (`run_record_screen.py`).

READ_BACK writes `/Temporary/readback.lua`, which prints
`MP4 <size> <streams> <kind> <codec> <width> <height> <samples> <first key>`
and then `MP4-READ`. DECODE writes `/Temporary/decode.lua`, which prints
`DECODE <codec> <pictures> <ms each> <eight colours>` and `DECODE-DONE`.
Each is run as `/Temporary/<name>.lua <path>`.
"""

# The file read back through the Media Kit's door (`/Kosmos/Kits/media`),
# which is how Video opens one since 0.12.96 (`docs/media.md` M6c): its
# streams, and every packet of the first counted, the first a key frame. A
# program in /Temporary naming `media.elf`, as DECODE below, since the kit
# is in no other image. It read the file with `/Kosmos/Libraries/mp4.lua`
# until M6d removed that reader: a writer and a reader that agree only
# with themselves would not be a file format, so the reader held here is
# the one that plays it.
READ_BACK = (
    'fs.write("/Temporary/readback.lua", "-- kosmos: image media\\n" .. '
    '[=[local media = use("/Kosmos/Kits/media") local path = args '
    'local a = fs.getattr(path) or {} '
    'local src, why = media.open(path) '
    'local list = src and src:streams() or {} local t = list[1] or {} '
    'local n, key = 0, nil '
    'while src do local p = src:read() if not p then break end '
    'if p.stream == 0 then n = n + 1 if key == nil then key = p.key end end '
    'p:free() end '
    'print("MP4", a.size, #list, t.kind, t.codec, t.width, t.height, n, key) '
    'print("MP4" .. "-READ")]=])')

# And the recording played: every frame decoded through `/Kosmos/Libraries/video.lua`, as
# the Video app decodes it - the Media Kit's demuxer and FFmpeg's H.264
# decoder in `media.elf` (`docs/media.md` M6c), and the picture onto a
# surface - with the film's time walked from its start to past its end a
# quarter of a frame at a time, every distinct picture shown counted, and
# the eight bars' colours read off the last, a quarter of the way down and in
# the middle of each bar. A program in /Temporary naming the image, in a
# `[=[` string, its header line put in front with a `\n` the prompt does not
# see as a line's end.
DECODE = (
    'fs.write("/Temporary/decode.lua", "-- kosmos: image media\\n" .. '
    '[=[local video = use("/Kosmos/Libraries/video.lua") '
    'local f, why = video.open(args) '
    'if not f then print("DECODE-ERR " .. tostring(why)) '
    'print("DECODE" .. "-DONE") return end '
    'local step = 1 / (4 * math.max(1, f.fps)) '
    'local t, seen, last, began = 0, 0, nil, sys.ticks() '
    'while t <= f.duration + 1 do '
    'for _ = 1, 20 do f:picture_at(t) '
    'if f.pending_pts or (f.shown_pts and f.shown_pts >= t * 1e6) then break end end '
    'if f.shown_pts and f.shown_pts ~= last then seen = seen + 1 last = f.shown_pts end '
    't = t + step end '
    'local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1 '
    'local bars = {} for b = 0, 7 do bars[#bars + 1] = ("%06x"):format('
    'f.picture:get(((2 * b + 1) * f.width) // 16, f.height // 4) & 0xffffff) '
    'end print(("DECODE %s %d %.1f %s"):format(f.codec:gsub(" ", ""), '
    'seen, (sys.ticks() - began) * 1000 / hz / '
    'math.max(1, seen), table.concat(bars, ","))) '
    'print("DECODE" .. "-DONE") f:close()]=])')

